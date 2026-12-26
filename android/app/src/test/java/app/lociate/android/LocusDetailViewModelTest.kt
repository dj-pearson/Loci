package app.lociate.android

import android.app.Application
import androidx.lifecycle.SavedStateHandle
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.lociate.android.data.remote.api.ApiException
import app.lociate.android.data.remote.api.ApiFailure
import app.lociate.android.data.remote.api.HouseholdRepository
import app.lociate.android.data.remote.api.SyncRepository
import app.lociate.android.data.remote.api.SyncUploadResult
import app.lociate.android.domain.model.LocusCategory
import app.lociate.android.service.AudioPlayerService
import app.lociate.android.service.AudioRecorderService
import app.lociate.android.ui.screen.detail.LocusDetailViewModel
import app.lociate.android.ui.screen.detail.NoteLookup
import app.lociate.android.ui.screen.detail.PlaybackProblem
import com.google.common.truth.Truth.assertThat
import io.mockk.coEvery
import io.mockk.every
import io.mockk.mockk
import java.io.File
import java.util.UUID
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.runTest
import org.junit.After
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowLooper
import org.robolectric.shadows.ShadowMediaPlayer
import org.robolectric.shadows.util.DataSource

/** US-334: playback on a (shadow) MediaPlayer and changes on the real database. */
@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(AndroidJUnit4::class)
@Config(application = Application::class)
class LocusDetailViewModelTest {

    private val dispatcher = UnconfinedTestDispatcher()

    @get:Rule
    val mainDispatcher = MainDispatcherRule(dispatcher)

    private val f = NoteFixture()
    private val player = AudioPlayerService()
    private val recording = File(AudioRecorderService.audioDirectory(f.context), "a.m4a")
    private val other = File(f.context.filesDir, "b.m4a")
    private val players = mutableListOf<ShadowMediaPlayer>()

    @Before
    fun setUp() {
        for (file in listOf(recording, other)) {
            file.writeText("audio")
            ShadowMediaPlayer.addMediaInfo(
                DataSource.toDataSource(file.path),
                ShadowMediaPlayer.MediaInfo(LENGTH_MS, 0)
            )
        }
        ShadowMediaPlayer.setCreateListener { _, shadow -> players += shadow }
    }

    @After
    fun tearDown() {
        player.stop()
        ShadowMediaPlayer.resetStaticState()
        f.close()
    }

    /** A recording left playing would keep the clock of the test running forever. */
    private fun test(block: suspend TestScope.() -> Unit) = runTest(dispatcher) {
        try {
            block()
        } finally {
            player.stop()
        }
    }

    /** What a pass over the server does for a note that is not here. */
    private var onSync: suspend () -> Unit = {}
    private var syncs = 0
    private val sync = mockk<SyncRepository> {
        coEvery { sync() } coAnswers {
            syncs++
            onSync()
            SyncUploadResult(0, 0, retryable = false)
        }
    }

    private fun TestScope.open(id: String): LocusDetailViewModel {
        val viewModel = LocusDetailViewModel(
            SavedStateHandle(mapOf("locusId" to id)),
            f.repository,
            f.archivedNotes,
            player,
            sync,
            mockk<HouseholdRepository> { every { household } returns flowOf(null) },
            TestScope(dispatcher)
        )
        for (flow in listOf(viewModel.locus, viewModel.playback, viewModel.lookup)) {
            backgroundScope.launch { flow.collect {} }
        }
        return viewModel
    }

    // --- Playback ---

    @Test
    fun theLengthIsKnownBeforeTheFirstPlay() = test {
        val viewModel = open(f.add(audio = recording.path))
        assertThat(viewModel.playback.value.durationMs).isEqualTo(LENGTH_MS)
        assertThat(viewModel.playback.value.isPlaying).isFalse()
    }

    @Test
    fun playAfterPauseGoesOnFromTheSamePlace() = test {
        val viewModel = open(f.add(audio = recording.path))
        viewModel.playPause()
        ShadowLooper.idleMainLooper(4, TimeUnit.SECONDS)
        viewModel.playPause()
        val pausedAt = players.last().currentPositionRaw
        assertThat(pausedAt).isGreaterThan(0)
        assertThat(viewModel.playback.value.isPlaying).isFalse()

        viewModel.playPause()
        assertThat(viewModel.playback.value.isPlaying).isTrue()
        assertThat(players).hasSize(1)
        assertThat(players.single().currentPositionRaw).isEqualTo(pausedAt)
    }

    @Test
    fun seekingMovesThePlaceAlsoBeforePlaying() = test {
        val viewModel = open(f.add(audio = recording.path))
        viewModel.seekTo(6_000)
        ShadowLooper.idleMainLooper()
        assertThat(viewModel.playback.value.positionMs).isEqualTo(6_000)
        viewModel.playPause()
        ShadowLooper.idleMainLooper()
        assertThat(players.single().currentPositionRaw).isAtLeast(6_000)
        viewModel.seekTo(LENGTH_MS * 2)
        assertThat(viewModel.playback.value.positionMs).isEqualTo(LENGTH_MS)
    }

    @Test
    fun atTheEndItStartsOver() = test {
        val viewModel = open(f.add(audio = recording.path))
        viewModel.playPause()
        players.single().invokeCompletionListener()
        assertThat(viewModel.playback.value.isPlaying).isFalse()
        assertThat(viewModel.playback.value.positionMs).isEqualTo(0)
        viewModel.playPause()
        assertThat(viewModel.playback.value.isPlaying).isTrue()
    }

    @Test
    fun anotherRecordingStartsFromItsOwnBeginning() = test {
        player.seekTo(recording.path, 5_000)
        player.playPause(other.path)
        assertThat(player.currentPosition.value).isEqualTo(0)
        assertThat(player.isPlaying.value).isTrue()
    }

    @Test
    fun aRecordingThatIsNotThereSaysWhy() = test {
        val lost = open(f.add(audio = "/nowhere.m4a"))
        assertThat(lost.playback.value.problem).isEqualTo(PlaybackProblem.MISSING)

        val later = File(f.context.filesDir, "later.m4a").apply { delete() }
        val id = f.add(audio = later.path, remoteAudio = "me/a.m4a")
        val waiting = open(id)
        assertThat(waiting.playback.value.problem).isEqualTo(PlaybackProblem.NOT_DOWNLOADED)

        // Sync brings it in.
        f.dao.setAudioFilePath(id, recording.path)
        assertThat(waiting.playback.value.problem).isNull()
        assertThat(waiting.playback.value.durationMs).isEqualTo(LENGTH_MS)
    }

    // --- Changes ---

    @Test
    fun anEditIsSavedAndQueuedForSync() = test {
        val id = f.add(audio = recording.path)
        val before = f.dao.getById(id)!!
        val viewModel = open(id)
        viewModel.saveEdit(LocusCategory.HOME, " new words ", "Attic")
        val after = f.dao.getById(id)!!
        assertThat(after.category).isEqualTo("HOME")
        assertThat(after.transcription).isEqualTo("new words")
        assertThat(after.locationName).isEqualTo("Attic")
        assertThat(after.syncStatus).isEqualTo("MODIFIED")
        assertThat(after.needsSync).isTrue()
        assertThat(after.updatedAt).isGreaterThan(before.updatedAt)
        assertThat(viewModel.locus.value!!.transcription).isEqualTo("new words")
    }

    @Test
    fun anotherMembersNoteCannotBeChanged() = test {
        f.signInAs(ME)
        val id = f.add(sharedBy = "Ben")
        val viewModel = open(id)
        backgroundScope.launch { viewModel.canEdit.collect {} }
        assertThat(viewModel.canEdit.value).isFalse()
        viewModel.saveEdit(LocusCategory.HOME, "changed", "")
        assertThat(f.dao.getById(id)!!.transcription).isEqualTo("text")
    }

    @Test
    fun deletingTakesTheRecordingAlongAndClosesTheScreen() = test {
        val id = f.add(audio = recording.path)
        val viewModel = open(id)
        viewModel.delete()
        assertThat(f.dao.getById(id)).isNull()
        assertThat(recording.exists()).isFalse()
        assertThat(viewModel.isFinished.value).isTrue()
        assertThat(viewModel.lookup.value).isEqualTo(NoteLookup.HERE)
        assertThat(syncs).isEqualTo(0)
    }

    @Test
    fun anArchivedNoteCanBeRestoredFromHere() = test {
        val id = f.add(audio = recording.path, isArchived = true)
        open(id).restore()
        assertThat(f.dao.getById(id)!!.isArchived).isFalse()
    }

    @Test
    fun anUnknownNoteIsMissing() = test {
        assertThat(open(UUID.randomUUID().toString()).lookup.value).isEqualTo(NoteLookup.MISSING)
        assertThat(syncs).isEqualTo(1)
    }

    /** The push for a shared note is quicker than the download. */
    @Test
    fun aNoteThatHasNotArrivedYetIsFetchedBeforeAnyoneSaysItIsMissing() = test {
        val downloaded = CompletableDeferred<Unit>()
        onSync = { downloaded.await() }
        val id = UUID.randomUUID().toString()
        val viewModel = open(id)
        assertThat(viewModel.lookup.value).isEqualTo(NoteLookup.SEARCHING)

        val sent = f.add("gate code 9920", sharedBy = "Ben")
        f.dao.insert(f.dao.getById(sent)!!.copy(id = id))
        assertThat(viewModel.lookup.value).isEqualTo(NoteLookup.HERE)
        assertThat(viewModel.locus.value!!.transcription).isEqualTo("gate code 9920")
        downloaded.complete(Unit)
        assertThat(viewModel.lookup.value).isEqualTo(NoteLookup.HERE)
    }

    @Test
    fun withoutAConnectionANoteIsNotCalledMissing() = test {
        onSync = { throw ApiException(ApiFailure.OFFLINE) }
        val viewModel = open(UUID.randomUUID().toString())
        assertThat(viewModel.lookup.value).isEqualTo(NoteLookup.FAILED)
        onSync = {}
        viewModel.searchAgain()
        assertThat(viewModel.lookup.value).isEqualTo(NoteLookup.MISSING)
    }

    @Test
    fun aReplacedRecordingIsOpenedAgain() = test {
        val id = f.add(audio = recording.path)
        open(id)
        assertThat(players).hasSize(1)
        recording.setLastModified(recording.lastModified() + 5_000)
        f.dao.setAudioFilePath(id, recording.path)
        assertThat(players).hasSize(2)
    }

    private companion object {
        const val LENGTH_MS = 10_000
    }
}
