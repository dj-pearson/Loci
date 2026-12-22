package app.lociate.android

import android.app.Application
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.lociate.android.data.local.entity.LocusEntity
import app.lociate.android.data.remote.api.ApiException
import app.lociate.android.data.remote.api.ApiFailure
import app.lociate.android.data.remote.api.SyncRepository
import app.lociate.android.data.remote.dto.LocusRow
import app.lociate.android.domain.model.LocusCategory
import app.lociate.android.domain.model.SubscriptionTier
import app.lociate.android.service.AudioRecorderService
import app.lociate.android.service.SyncProblem
import com.google.common.truth.Truth.assertThat
import java.io.File
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertThrows
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.annotation.Config

/** US-324, US-325, US-237: whole passes against a server that keeps the contract's rules. */
@RunWith(AndroidJUnit4::class)
@Config(application = Application::class)
class SyncRepositoryTest {

    private val f = ServerFixture()

    @After
    fun tearDown() = f.close()

    private fun id(n: Int) = "8a5c4a0e-0000-4000-8000-" + n.toString().padStart(12, '0')

    private fun audioFile(id: String) =
        File(AudioRecorderService.audioDirectory(f.context), "$id.m4a")

    private fun record(
        n: Int = 1,
        change: LocusEntity.() -> LocusEntity = { this }
    ): String = runBlocking {
        val file = audioFile(id(n)).apply { writeText("sound $n") }
        f.loci.insert(
            LocusEntity(
                id = id(n),
                latitude = 40.0,
                longitude = -111.0,
                audioFilePath = file.path,
                transcription = "note $n",
                createdAt = 1_000L,
                updatedAt = 1_000L
            ).change()
        )
        id(n)
    }

    private fun onServer(
        n: Int,
        owner: String = ME,
        householdId: String? = null,
        text: String = "from elsewhere"
    ): String {
        f.remote.put(
            LocusRow(
                id = id(n), userId = owner, householdId = householdId, latitude = 1.5,
                longitude = 2.5, locationName = null, audioUrl = "$owner/${id(n)}.m4a",
                transcription = text, category = "food", isShared = householdId != null,
                createdByName = "Ann", isArchived = false, createdAt = "2026-01-01T00:00:00+00:00",
                updatedAt = "", clientUpdatedAt = "2026-01-01T00:00:00+00:00", deletedAt = null
            )
        )
        f.remote.audio["$owner/${id(n)}.m4a"] = "remote sound $n".toByteArray()
        return id(n)
    }

    private fun sync() = runBlocking { f.sync.sync() }
    private fun local(id: String) = runBlocking { f.loci.getByIdIncludingDeleted(id) }

    @Test
    fun aNewNoteAndItsRecordingReachTheServer() {
        val id = record()
        assertThat(sync().uploaded).isEqualTo(1)

        // The folder is public.users.id: storage refuses the auth id.
        assertThat(f.remote.audio.keys).containsExactly("$ME/$id.m4a")
        assertThat(f.remote.rows.getValue(id).userId).isEqualTo(ME)
        assertThat(f.remote.rows.getValue(id).audioUrl).isEqualTo("$ME/$id.m4a")
        with(local(id)!!) {
            assertThat(needsSync).isFalse()
            assertThat(ownerUserId).isEqualTo(ME)
            assertThat(serverUpdatedAt).isNotNull()
            assertThat(audioFilePath).isEqualTo(audioFile(id).path)
        }
        assertThat(f.sync.progress.value.lastSyncedAt).isNotNull()

        // Nothing changed, so nothing is sent.
        sync()
        assertThat(f.remote.pushes).hasSize(1)
    }

    @Test
    fun aCategoryChangeIsSentWithANewerVersion() {
        val id = record()
        sync()
        val before = local(id)!!.updatedAt
        runBlocking {
            f.notes.update(f.notes.getById(id)!!.copy(category = LocusCategory.PARKING))
            assertThat(f.notes.getUnsynced().map { it.id.toString() }).containsExactly(id)
        }
        assertThat(local(id)!!.updatedAt).isGreaterThan(before)
        sync()
        assertThat(f.remote.rows.getValue(id).category).isEqualTo("parking")
    }

    @Test
    fun aDeletedNoteIsDeletedOnTheServerAndStaysDeleted() {
        val id = record()
        sync()
        runBlocking { f.notes.delete(id) }
        assertThat(audioFile(id).exists()).isFalse()
        assertThat(runBlocking { f.loci.getUnsynced() }.map { it.id }).containsExactly(id)

        sync()
        with(f.remote.rows.getValue(id)) {
            assertThat(isDeleted).isTrue()
            assertThat(transcription).isEmpty()
        }
        assertThat(f.remote.audio).isEmpty()
        assertThat(local(id)).isNull()

        sync()
        assertThat(local(id)).isNull()
    }

    @Test
    fun aNoteTheServerNeverHadIsSimplyRemoved() {
        val id = record()
        runBlocking { f.notes.delete(id) }
        assertThat(local(id)).isNull()
        sync()
        assertThat(f.remote.pushes).isEmpty()
    }

    @Test
    fun aNoteFromAnotherPhoneArrivesWithItsRecording() {
        val id = onServer(2)
        sync()
        val note = local(id)!!
        assertThat(note.latitude).isEqualTo(1.5)
        assertThat(note.category).isEqualTo("FOOD")
        assertThat(File(note.audioFilePath).readText()).isEqualTo("remote sound 2")
    }

    @Test
    fun aRecordingStoredWithACapitalNameIsFound() {
        val id = onServer(2)
        f.remote.audio["$ME/${id.uppercase()}.m4a"] = f.remote.audio.remove("$ME/$id.m4a")!!
        sync()
        assertThat(audioFile(id).exists()).isTrue()
    }

    @Test
    fun aDeletionFromAnotherPhoneRemovesNoteAndRecording() {
        val id = record()
        sync()
        f.remote.put(f.remote.rows.getValue(id).copy(deletedAt = "2026-02-01T00:00:00+00:00"))
        sync()
        assertThat(local(id)).isNull()
        assertThat(audioFile(id).exists()).isFalse()
    }

    /** The edit stays queued, and the same pass sends it. */
    @Test
    fun anEditMadeWhileUploadingIsNotLost() {
        val id = record()
        var during: LocusEntity? = null
        f.remote.whilePushing = {
            f.remote.whilePushing = { during = local(id) }
            f.notes.update(f.notes.getById(id)!!.copy(transcription = "edited"))
        }
        sync()
        assertThat(during!!.syncStatus).isEqualTo("MODIFIED")
        assertThat(during!!.needsSync).isTrue()
        assertThat(f.remote.rows.getValue(id).transcription).isEqualTo("edited")
        assertThat(local(id)!!.needsSync).isFalse()
    }

    @Test
    fun aNoteDeletedWhileUploadingIsTakenBack() {
        val id = record()
        f.remote.whilePushing = {
            f.remote.whilePushing = {}
            f.notes.delete(id)
        }
        sync()
        assertThat(f.remote.rows.getValue(id).isDeleted).isTrue()
        assertThat(local(id)).isNull()
        assertThat(f.remote.audio).isEmpty()
    }

    @Test
    fun aLocalEditWinsOverAnOlderDownload() {
        val id = record()
        sync()
        f.remote.put(f.remote.rows.getValue(id).copy(transcription = "server"))
        f.remote.refuse = { ApiFailure.SERVER }
        runBlocking { f.notes.update(f.notes.getById(id)!!.copy(transcription = "mine")) }
        assertThat(sync().retryable).isTrue()
        assertThat(local(id)!!.transcription).isEqualTo("mine")
        assertThat(local(id)!!.needsSync).isTrue()
    }

    @Test
    fun beingOfflineStopsThePassAndKeepsTheQueue() {
        val id = record()
        f.remote.refuse = { ApiFailure.OFFLINE }
        assertThrows(ApiException::class.java) { sync() }
        assertThat(local(id)!!.needsSync).isTrue()
        assertThat(f.sync.progress.value.problem).isEqualTo(SyncProblem.OFFLINE)
        assertThat(f.sync.progress.value.isRunning).isFalse()
    }

    @Test
    fun signedOutNothingIsSentOrLost() {
        val id = record()
        f.remote.auth = null
        assertThat(sync().attempted).isEqualTo(0)
        assertThat(local(id)!!.needsSync).isTrue()
    }

    @Test
    fun oneBadNoteDoesNotHoldUpTheOthers() {
        record(1)
        record(2)
        f.remote.refuse = { note -> ApiFailure.INVALID.takeIf { note.id == id(1) } }
        val result = sync()
        assertThat(result.uploaded).isEqualTo(1)
        assertThat(result.failed).isEqualTo(1)
        assertThat(result.retryable).isFalse()
    }

    @Test
    fun morePagesThanOneAreRead() {
        f.remote.pageSize = 2
        (1..5).forEach { onServer(it) }
        sync()
        assertThat(runBlocking { f.loci.getAllIds() }).hasSize(5)
    }

    @Test
    fun theFreePlanSendsNothing() {
        f.tier.value = SubscriptionTier.FREE
        val id = record()
        onServer(2)
        sync()
        assertThat(f.remote.pushes).isEmpty()
        assertThat(local(id)!!.needsSync).isTrue()
        assertThat(local(id(2))).isNull()
    }

    /** The owner's Family plan covers what a free member shares, and nothing else. */
    @Test
    fun aFreeMemberSyncsSharedNotesOnly() {
        f.tier.value = SubscriptionTier.FREE
        f.householdRemote.snapshot = household(ownerId = OTHER)
        record(1)
        val shared = record(2) { copy(isShared = true, householdId = HOME) }
        val fromAnn = onServer(3, owner = OTHER, householdId = HOME)
        sync()
        assertThat(f.remote.pushes.map { it.id }).containsExactly(shared)
        assertThat(local(fromAnn)!!.createdByName).isEqualTo("Ann")
        assertThat(audioFile(fromAnn).exists()).isTrue()
        sync()
        // Only the first time, not at every later edit.
        assertThat(f.remote.announced).containsExactly(shared)
    }

    @Test
    fun aNoteOverTheFreeLimitWaitsWithoutRepeating() {
        f.tier.value = SubscriptionTier.FREE
        f.householdRemote.snapshot = household(ownerId = OTHER)
        val id = record { copy(isShared = true, householdId = HOME) }
        var attempts = 0
        f.remote.refuse = {
            attempts++
            ApiFailure.TIER_LIMIT
        }
        assertThat(sync().retryable).isFalse()
        assertThat(f.sync.progress.value.problem).isEqualTo(SyncProblem.TIER_LIMIT)
        sync()
        assertThat(attempts).isEqualTo(1)

        f.tier.value = SubscriptionTier.PREMIUM
        f.remote.refuse = { null }
        sync()
        assertThat(local(id)!!.needsSync).isFalse()
    }

    @Test
    fun aNoteSharedWithAHouseholdTheUserWasRemovedFromBecomesPrivate() {
        f.householdRemote.snapshot = household(ownerId = OTHER)
        val id = record { copy(isShared = true, householdId = HOME) }
        f.remote.refuse = { note ->
            f.householdRemote.snapshot = null
            ApiFailure.NOT_ALLOWED.takeIf { note.householdId != null }
        }
        sync()
        assertThat(f.remote.rows.getValue(id).isShared).isFalse()
        assertThat(local(id)!!.isShared).isFalse()
        assertThat(local(id)!!.needsSync).isFalse()
        assertThat(f.remote.announced).isEmpty()
    }

    @Test
    fun aNoteThatIsNoLongerSharedDisappears() {
        f.householdRemote.snapshot = household(ownerId = OTHER)
        val id = onServer(3, owner = OTHER, householdId = HOME)
        sync()
        assertThat(local(id)).isNotNull()
        f.remote.put(f.remote.rows.getValue(id).copy(isShared = false, householdId = null))
        sync()
        assertThat(local(id)).isNull()
        assertThat(audioFile(id).exists()).isFalse()
    }

    /** US-234 */
    @Test
    fun leavingRemovesWhatOthersSharedAndKeepsMyOwn() {
        f.householdRemote.snapshot = household(ownerId = OTHER)
        val theirs = onServer(3, owner = OTHER, householdId = HOME)
        val mine = record { copy(isShared = true, householdId = HOME) }
        sync()
        runBlocking { f.households.leave(HOME, ME) }
        assertThat(local(theirs)).isNull()
        assertThat(audioFile(theirs).exists()).isFalse()
        assertThat(local(mine)!!.isShared).isFalse()
        assertThat(local(mine)!!.householdId).isNull()
        assertThat(runBlocking { f.households.household.first() }).isNull()

        // Back in with a new invite before another pass has run.
        f.householdRemote.snapshot = household(ownerId = OTHER)
        sync()
        assertThat(local(theirs)).isNotNull()
    }

    @Test
    fun signingOutRemovesWhatOthersSharedUntilTheNextSignIn() {
        f.householdRemote.snapshot = household(ownerId = OTHER)
        val theirs = onServer(3, owner = OTHER, householdId = HOME)
        val mine = record()
        sync()
        runBlocking { f.profiles.clear() }
        assertThat(local(theirs)).isNull()
        assertThat(local(mine)).isNotNull()
        sync()
        assertThat(local(theirs)).isNotNull()
    }

    @Test
    fun anotherMembersNoteCannotBeChangedHere() {
        f.householdRemote.snapshot = household(ownerId = OTHER)
        val theirs = onServer(3, owner = OTHER, householdId = HOME)
        sync()
        val before = local(theirs)
        runBlocking {
            f.notes.archive(theirs)
            f.notes.update(f.notes.getById(theirs)!!.copy(transcription = "mine now"))
            f.notes.delete(theirs)
            assertThat(f.notes.observeIsSharedByOther(theirs).first()).isTrue()
        }
        assertThat(local(theirs)).isEqualTo(before)
    }

    @Test
    fun theCursorNeverMovesBack() {
        val cursor = SyncRepository.cursorBefore("2026-01-01T00:10:00+00:00", null)
        assertThat(cursor).isEqualTo("2026-01-01T00:09:00Z")
        assertThat(SyncRepository.cursorBefore("2026-01-01T00:09:30+00:00", cursor)).isNull()
    }
}
