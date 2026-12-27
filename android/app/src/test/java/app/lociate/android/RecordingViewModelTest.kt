package app.lociate.android

import android.app.Application
import android.content.Context
import android.location.Location
import androidx.lifecycle.ViewModelStore
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.lociate.android.data.local.LociateDatabase
import app.lociate.android.data.local.entity.HouseholdEntity
import app.lociate.android.data.local.entity.UserProfileEntity
import app.lociate.android.data.remote.api.HouseholdRepository
import app.lociate.android.data.remote.api.ProfileRepository
import app.lociate.android.domain.model.Locus
import app.lociate.android.domain.model.LocusCategory
import app.lociate.android.domain.model.SubscriptionTier
import app.lociate.android.domain.repository.LocusRepository
import app.lociate.android.service.AudioPlayerService
import app.lociate.android.service.AudioRecorderService
import app.lociate.android.service.LocationService
import app.lociate.android.service.RecordingDraft
import app.lociate.android.service.RecordingDraftStore
import app.lociate.android.service.SpeechRecognitionService
import app.lociate.android.ui.screen.record.PinState
import app.lociate.android.ui.screen.record.RecordingNotice
import app.lociate.android.ui.screen.record.RecordingViewModel
import app.lociate.android.util.AppConstants
import app.lociate.android.util.AppPermissions
import app.lociate.android.util.HapticManager
import app.lociate.android.widget.WidgetUpdater
import com.google.common.truth.Truth.assertThat
import io.mockk.coEvery
import io.mockk.coVerify
import io.mockk.coVerifyOrder
import io.mockk.every
import io.mockk.mockk
import io.mockk.slot
import io.mockk.verify
import io.mockk.verifyOrder
import java.io.File
import java.io.IOException
import java.util.UUID
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.currentTime
import kotlinx.coroutines.test.runTest
import org.junit.After
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.annotation.Config

/** US-317, US-318, US-319 and US-321: from tapping Record to a saved note. */
@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(AndroidJUnit4::class)
@Config(application = Application::class)
class RecordingViewModelTest {

    private val dispatcher = UnconfinedTestDispatcher()

    @get:Rule
    val mainDispatcher = MainDispatcherRule(dispatcher)

    private val context = ApplicationProvider.getApplicationContext<Context>()
    private val database = Room.inMemoryDatabaseBuilder(context, LociateDatabase::class.java)
        .allowMainThreadQueries()
        .setQueryExecutor { it.run() }
        .setTransactionExecutor { it.run() }
        .build()
    private val preferences = inMemoryPreferences()

    private val audioFile = File(AudioRecorderService.audioDirectory(context), "note.m4a")
    private val recording = MutableStateFlow(false)
    private val stopRequests = MutableSharedFlow<Unit>(extraBufferCapacity = 1)
    private val recorder = mockk<AudioRecorderService>(relaxed = true) {
        every { isRecording } returns recording
        every { amplitude } returns MutableStateFlow(0f)
        every { stopRequests } returns this@RecordingViewModelTest.stopRequests
        every { isInterruptedByCall } returns false
        every { isSilenced } returns false
        every { startRecording() } answers {
            audioFile.writeText("audio")
            recording.value = true
            Result.success(audioFile.path)
        }
        every { stopRecording() } answers {
            recording.value = false
            audioFile.path
        }
        every { deleteRecording(any()) } answers { File(firstArg<String>()).delete() }
    }
    private val player = mockk<AudioPlayerService>(relaxed = true)
    private val engine = FakeSpeechEngine()
    private val location = mockk<LocationService>(relaxed = true) {
        coEvery { currentLocation(any()) } returns fix(accuracy = 10f)
        coEvery { reverseGeocode(any(), any()) } returns "Main Street, Springfield"
    }
    private val activeNotes = MutableStateFlow(0)
    private val loci = mockk<LocusRepository>(relaxed = true) {
        every { observeOwnActiveCount() } returns activeNotes
    }
    private val profile = MutableStateFlow<UserProfileEntity?>(null)
    private val tier = MutableStateFlow(SubscriptionTier.FREE)
    private val drafts = RecordingDraftStore(context, preferences, database.locusDao())
    private val haptics = mockk<HapticManager>(relaxed = true)
    private val store = ViewModelStore()

    @After
    fun tearDown() {
        store.clear()
        database.close()
        audioFile.delete()
    }

    private fun fix(accuracy: Float) = Location("test").apply {
        latitude = LATITUDE
        longitude = LONGITUDE
        this.accuracy = accuracy
    }

    private fun viewModel() = RecordingViewModel(
        audioRecorder = recorder,
        audioPlayer = player,
        speechRecognition = SpeechRecognitionService(engine),
        locationService = location,
        drafts = drafts,
        widgetUpdater = WidgetUpdater(context, preferences),
        profileRepository = mockk<ProfileRepository> { every { profile } returns this@RecordingViewModelTest.profile },
        householdRepository = HouseholdRepository(
            mockk(), database.householdDao(), mockk(), mockk()
        ),
        appContext = context,
        applicationScope = TestScope(dispatcher),
        appPermissions = AppPermissions(context),
        locusRepository = loci,
        entitlements = mockk { every { tier } returns this@RecordingViewModelTest.tier },
        haptics = haptics
    ).also {
        it.clock = { dispatcher.scheduler.currentTime }
        store.put("recording", it)
    }

    private fun signIn(tier: String) {
        this.tier.value = SubscriptionTier.valueOf(tier)
        profile.value = UserProfileEntity(
            id = USER_ID,
            displayName = "Ana",
            subscriptionTier = tier
        )
    }

    private fun savedNote(viewModel: RecordingViewModel): Locus {
        val saved = slot<Locus>()
        coEvery { loci.save(capture(saved)) } returns Unit
        var done = false
        viewModel.saveLocus { done = true }
        assertThat(done).isTrue()
        return saved.captured
    }

    private fun RecordingViewModel.record(vararg heard: String) {
        startRecording()
        heard.forEach {
            engine.hear(it)
            dispatcher.scheduler.advanceTimeBy(1_000)
        }
        stopRecording()
        dispatcher.scheduler.advanceTimeBy(5_000)
    }

    // --- US-328 ---

    @Test
    fun aFullFreePlanIsToldBeforeRecordingStarts() = runTest(dispatcher) {
        activeNotes.value = 10
        val viewModel = viewModel()

        viewModel.startRecording()

        assertThat(viewModel.notice.value).isEqualTo(RecordingNotice.LIMIT_REACHED)
        verify(exactly = 0) { recorder.startRecording() }

        activeNotes.value = 9
        viewModel.startRecording()
        assertThat(recording.value).isTrue()
    }

    @Test
    fun theOtherPlansHaveNoLimit() = runTest(dispatcher) {
        activeNotes.value = 500
        for (plan in listOf("PREMIUM", "FAMILY")) {
            signIn(plan)
            val viewModel = viewModel()
            viewModel.record("hello")
            assertThat(savedNote(viewModel).transcription).isEqualTo("hello")
        }
    }

    @Test
    fun aPlanThatFillsUpWhileRecordingKeepsTheRecordingUntilThereIsRoom() = runTest(dispatcher) {
        val viewModel = viewModel()
        viewModel.record("hello")
        activeNotes.value = 10

        viewModel.saveLocus { error("must not count as saved") }

        assertThat(viewModel.notice.value).isEqualTo(RecordingNotice.LIMIT_REACHED)
        assertThat(audioFile.exists()).isTrue()

        signIn("PREMIUM")
        assertThat(savedNote(viewModel).transcription).isEqualTo("hello")
    }

    // --- US-317 ---

    @Test
    fun withoutALocationTheRecordingWaitsForARetry() = runTest(dispatcher) {
        coEvery { location.currentLocation(any()) } returns null
        val viewModel = viewModel()
        viewModel.record("hello")

        viewModel.saveLocus { error("must not count as saved") }

        assertThat(viewModel.pin.value).isEqualTo(PinState.Unavailable)
        assertThat(viewModel.isSaving.value).isFalse()
        assertThat(audioFile.exists()).isTrue()
        coVerify(exactly = 0) { loci.save(any()) }

        coEvery { location.currentLocation(any()) } returns fix(accuracy = 10f)
        viewModel.findLocation()
        assertThat(savedNote(viewModel).latitude).isEqualTo(LATITUDE)
    }

    @Test
    fun aPlacePickedOnTheMapIsEnoughToSave() = runTest(dispatcher) {
        coEvery { location.currentLocation(any()) } returns null
        val viewModel = viewModel()
        viewModel.record()
        viewModel.pinTo(1.5, 2.5)

        val note = savedNote(viewModel)
        assertThat(note.latitude to note.longitude).isEqualTo(1.5 to 2.5)
    }

    @Test
    fun anApproximateLocationSavesAndSaysSo() = runTest(dispatcher) {
        coEvery { location.currentLocation(any()) } returns fix(accuracy = 1_800f)
        val viewModel = viewModel()
        viewModel.record()

        assertThat((viewModel.pin.value as PinState.Ready).isApproximate).isTrue()
        assertThat(savedNote(viewModel).longitude).isEqualTo(LONGITUDE)
    }

    /** US-340: the phone answers in the hand, for whoever is not looking at it. */
    @Test
    fun startStopAndSaveAreFelt() = runTest(dispatcher) {
        val viewModel = viewModel()
        viewModel.record("hello")
        savedNote(viewModel)
        verifyOrder {
            haptics.recordingStarted()
            haptics.recordingStopped()
            haptics.saved()
        }
        verify(exactly = 0) { haptics.failed() }
    }

    @Test
    fun aFailedSaveKeepsTheRecordingAndCanBeRepeated() = runTest(dispatcher) {
        val viewModel = viewModel()
        viewModel.record("hello")
        coEvery { loci.save(any()) } throws IOException("disk full")

        viewModel.saveLocus { error("must not count as saved") }

        assertThat(viewModel.notice.value).isEqualTo(RecordingNotice.SAVE_FAILED)
        assertThat(viewModel.isSaving.value).isFalse()
        assertThat(viewModel.draft.value).isNotNull()
        assertThat(audioFile.exists()).isTrue()
        assertThat(savedNote(viewModel).transcription).isEqualTo("hello")
    }

    @Test
    fun theNoteIsSavedBeforeItsAddressIsKnown() = runTest(dispatcher) {
        val address = CompletableDeferred<String?>()
        coEvery { location.reverseGeocode(any(), any()) } coAnswers { address.await() }
        val viewModel = viewModel()
        viewModel.record()

        val note = savedNote(viewModel)
        assertThat(note.locationName).isNull()

        store.clear()
        address.complete("Main Street, Springfield")
        coVerifyOrder {
            loci.save(any())
            loci.fillLocationName(note.id.toString(), "Main Street, Springfield")
        }
    }

    @Test
    fun discardingDeletesTheAudioAndTheDraft() = runTest(dispatcher) {
        val viewModel = viewModel()
        viewModel.record("hello")
        assertThat(drafts.load()).isNotNull()

        viewModel.discardRecording()

        assertThat(audioFile.exists()).isFalse()
        assertThat(drafts.load()).isNull()
        assertThat(viewModel.draft.value).isNull()
    }

    // --- US-318 ---

    @Test
    fun closingTheScreenWhileRecordingStopsAndKeepsWhatWasSaid() = runTest(dispatcher) {
        val first = viewModel()
        first.startRecording()
        engine.hear("half a thought")

        store.clear()

        verify(exactly = 1) { recorder.stopRecording() }
        assertThat(engine.isDestroyed).isTrue()

        val second = viewModel()
        assertThat(second.notice.value).isEqualTo(RecordingNotice.RECOVERED)
        assertThat(second.transcript.value).isEqualTo("half a thought")
        assertThat(savedNote(second).audioFilePath).isEqualTo(audioFile.path)
    }

    @Test
    fun aRecoveredNoteWithoutAPlaceIsNotPinnedToWhereTheUserIsNow() = runTest(dispatcher) {
        audioFile.writeText("audio")
        drafts.save(RecordingDraft(audioPath = audioFile.path))

        assertThat(viewModel().pin.value).isEqualTo(PinState.Unavailable)
        coVerify(exactly = 0) { location.currentLocation(any()) }
    }

    @Test
    fun theLimitEndsTheRecordingAndKeepsTheNote() = runTest(dispatcher) {
        val viewModel = viewModel()
        viewModel.startRecording()

        advanceTimeBy(65_000)
        assertThat(viewModel.elapsedSeconds.value).isIn(64..65)
        assertThat(recording.value).isTrue()

        advanceTimeBy(AppConstants.MAX_RECORDING_MS.toLong())
        assertThat(recording.value).isFalse()
        assertThat(viewModel.notice.value).isEqualTo(RecordingNotice.TIME_LIMIT)
        assertThat(viewModel.draft.value?.audioPath).isEqualTo(audioFile.path)
    }

    @Test
    fun aCallEndsTheRecordingAndKeepsTheNote() = runTest(dispatcher) {
        val viewModel = viewModel()
        viewModel.startRecording()
        every { recorder.isInterruptedByCall } returns true
        advanceTimeBy(500)

        assertThat(viewModel.notice.value).isEqualTo(RecordingNotice.ENDED_BY_CALL)
        assertThat(viewModel.draft.value).isNotNull()
    }

    @Test
    fun stoppingFromTheNotificationShowsTheReview() = runTest(dispatcher) {
        val viewModel = viewModel()
        viewModel.startRecording()
        stopRequests.emit(Unit)
        assertThat(viewModel.draft.value).isNotNull()
        assertThat(viewModel.notice.value).isNull()
    }

    @Test
    fun aRecordingThatFailedToFinishNeverReachesTheReview() = runTest(dispatcher) {
        every { recorder.stopRecording() } answers {
            recording.value = false
            null
        }
        val viewModel = viewModel()
        viewModel.startRecording()
        viewModel.stopRecording()

        assertThat(viewModel.notice.value).isEqualTo(RecordingNotice.TOO_SHORT)
        verify { haptics.failed() }
        assertThat(viewModel.draft.value).isNull()
        assertThat(drafts.load()).isNull()
    }

    @Test
    fun aSecondStartIsRefusedWhileOneIsRunningOrWaiting() = runTest(dispatcher) {
        val viewModel = viewModel()
        viewModel.startRecording()
        viewModel.startRecording()
        viewModel.stopRecording()
        viewModel.startRecording()
        verify(exactly = 1) { recorder.startRecording() }
    }

    // --- US-319 ---

    @Test
    fun aNoteSavesWithoutTranscription() = runTest(dispatcher) {
        engine.isAvailable = false
        val viewModel = viewModel()
        viewModel.startRecording()
        assertThat(viewModel.transcriptionStatus.value)
            .isEqualTo(SpeechRecognitionService.Status.UNAVAILABLE)
        viewModel.stopRecording()

        assertThat(savedNote(viewModel).transcription).isEmpty()
    }

    @Test
    fun theTranscriptIsDroppedWhenBothCannotHaveTheMicrophone() = runTest(dispatcher) {
        val viewModel = viewModel()
        viewModel.startRecording()
        every { recorder.isSilenced } returns true
        advanceTimeBy(500)

        assertThat(engine.isDestroyed).isTrue()
        assertThat(recording.value).isTrue()
    }

    @Test
    fun anEditedTranscriptIsWhatGetsSaved() = runTest(dispatcher) {
        val viewModel = viewModel()
        viewModel.record("the quay is here")
        viewModel.editTranscript("the key is here")
        assertThat(savedNote(viewModel).transcription).isEqualTo("the key is here")
    }

    // --- US-321 ---

    @Test
    fun aPaidTierSavesTheSuggestionItWasShown() = runTest(dispatcher) {
        signIn("PREMIUM")
        val viewModel = viewModel()
        viewModel.record("park the car in the garage and check the engine")

        val shown = viewModel.selectedCategory.value
        assertThat(shown).isNotEqualTo(LocusCategory.GENERAL)
        assertThat(viewModel.suggestedCategory.value).isEqualTo(shown)
        val note = savedNote(viewModel)
        assertThat(note.category).isEqualTo(shown)
        assertThat(note.ownerUserId).isEqualTo(UUID.fromString(USER_ID))
    }

    @Test
    fun theUsersOwnCategoryWins() = runTest(dispatcher) {
        signIn("PREMIUM")
        val viewModel = viewModel()
        viewModel.startRecording()
        engine.hear("park the car in the garage and check the engine")
        viewModel.selectCategory(LocusCategory.GENERAL)
        viewModel.stopRecording()
        advanceTimeBy(5_000)

        assertThat(viewModel.suggestedCategory.value).isNull()
        assertThat(savedNote(viewModel).category).isEqualTo(LocusCategory.GENERAL)
    }

    @Test
    fun theFreeTierGetsNoSuggestion() = runTest(dispatcher) {
        signIn("FREE")
        val viewModel = viewModel()
        viewModel.record("park the car in the garage and check the engine")

        assertThat(viewModel.suggestedCategory.value).isNull()
        assertThat(savedNote(viewModel).category).isEqualTo(LocusCategory.GENERAL)
    }

    @Test
    fun aHouseholdMemberCanShare() = runTest(dispatcher) {
        signIn("FREE")
        database.householdDao().replaceHousehold(
            HouseholdEntity(
                id = HOUSEHOLD_ID,
                name = "The Riveras",
                ownerId = UUID.randomUUID().toString(),
                inviteCode = "",
                inviteExpiresAt = 0,
                createdAt = 0
            )
        )
        val viewModel = viewModel()
        assertThat(viewModel.householdName.value).isEqualTo("The Riveras")
        viewModel.record()
        viewModel.setShared(true)

        val note = savedNote(viewModel)
        assertThat(note.isShared).isTrue()
        assertThat(note.householdId).isEqualTo(UUID.fromString(HOUSEHOLD_ID))
        assertThat(note.createdByName).isEqualTo("Ana")
    }

    @Test
    fun withoutAHouseholdNothingIsShared() = runTest(dispatcher) {
        signIn("FAMILY")
        val viewModel = viewModel()
        viewModel.record()
        viewModel.setShared(true)

        assertThat(viewModel.householdName.value).isNull()
        val note = savedNote(viewModel)
        assertThat(note.isShared).isFalse()
        assertThat(note.householdId).isNull()
    }

    @Test
    fun theRecordingCanBePlayedBeforeSaving() = runTest(dispatcher) {
        every { player.isPlaying } returns MutableStateFlow(false)
        every { player.currentPosition } returns MutableStateFlow(0)
        val viewModel = viewModel()
        viewModel.record()
        viewModel.playPause()
        verify { player.play(audioFile.path) }
    }

    @Test
    fun onlyRecordingsNothingRefersToAreCleanedUp() = runBlocking {
        val directory = AudioRecorderService.audioDirectory(context)
        val orphan = File(directory, "orphan.m4a").apply { writeText("x") }
        audioFile.writeText("audio")
        drafts.save(RecordingDraft(audioPath = audioFile.absolutePath))

        drafts.deleteOrphans()
        assertThat(orphan.exists()).isTrue()

        drafts.deleteOrphans(now = System.currentTimeMillis() + 2 * 60 * 60 * 1000)
        assertThat(orphan.exists()).isFalse()
        assertThat(audioFile.exists()).isTrue()
    }

    private companion object {
        const val LATITUDE = 40.7128
        const val LONGITUDE = -74.006
        const val USER_ID = "3f2c1a90-6f0e-4b43-9f43-2b8a5f2f4c11"
        const val HOUSEHOLD_ID = "9a7d5b1e-0c39-4d8a-8d0e-6a1f3c2b7e55"
    }
}
