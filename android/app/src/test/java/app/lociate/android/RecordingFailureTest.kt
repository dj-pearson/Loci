package app.lociate.android

import android.app.Application
import android.content.Context
import android.media.MediaRecorder
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.lociate.android.domain.model.SubscriptionTier
import app.lociate.android.service.AudioRecorderService
import app.lociate.android.service.SpeechRecognitionService
import app.lociate.android.ui.screen.record.RecordingNotice
import app.lociate.android.ui.screen.record.RecordingViewModel
import app.lociate.android.util.AppPermissions
import app.lociate.android.util.HapticManager
import com.google.common.truth.Truth.assertThat
import io.mockk.coEvery
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkConstructor
import io.mockk.unmockkConstructor
import io.mockk.verify
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import org.junit.After
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

/** US-314: tapping Record used to crash when the recorder refused to start. */
@RunWith(AndroidJUnit4::class)
@Config(application = Application::class)
class RecordingFailureTest {

    @get:Rule
    val mainDispatcher = MainDispatcherRule()

    private val context = ApplicationProvider.getApplicationContext<Context>()

    @Before
    fun failTheRecorder() {
        mockkConstructor(MediaRecorder::class)
        // What Android throws when RECORD_AUDIO is missing.
        every { anyConstructed<MediaRecorder>().setAudioSource(any()) } throws
            RuntimeException("setAudioSource failed.")
        every { anyConstructed<MediaRecorder>().release() } returns Unit
    }

    @After
    fun restoreTheRecorder() = unmockkConstructor(MediaRecorder::class)

    @Test
    fun aFailingRecorderLeavesAnErrorStateAndNothingRunning() {
        val engine = FakeSpeechEngine()
        val haptics = mockk<HapticManager>(relaxed = true)
        val viewModel = RecordingViewModel(
            audioRecorder = AudioRecorderService(context),
            audioPlayer = mockk(relaxed = true),
            speechRecognition = SpeechRecognitionService(engine),
            locationService = mockk(relaxed = true),
            drafts = mockk(relaxed = true) { coEvery { load() } returns null },
            widgetUpdater = mockk(relaxed = true),
            profileRepository = mockk(relaxed = true),
            householdRepository = mockk(relaxed = true),
            appContext = context,
            applicationScope = CoroutineScope(Dispatchers.Unconfined),
            appPermissions = AppPermissions(context),
            locusRepository = mockk(relaxed = true),
            entitlements = mockk { every { tier } returns MutableStateFlow(SubscriptionTier.FREE) },
            haptics = haptics
        )

        viewModel.startRecording()

        assertThat(viewModel.notice.value).isEqualTo(RecordingNotice.START_FAILED)
        verify { haptics.failed() }
        verify(exactly = 0) { haptics.recordingStarted() }
        assertThat(viewModel.isRecording.value).isFalse()
        assertThat(viewModel.draft.value).isNull()
        assertThat(engine.starts).isEqualTo(0)
        assertThat(shadowOf(context as Application).nextStartedService).isNull()
    }

    @Test
    fun theRecorderCleansUpWhenMediaRecorderThrows() {
        val service = AudioRecorderService(context)

        assertThat(service.startRecording().isFailure).isTrue()

        assertThat(service.isRecording.value).isFalse()
        verify { anyConstructed<MediaRecorder>().release() }
        val leftovers = context.filesDir.walkTopDown().filter { it.extension == "m4a" }.toList()
        assertThat(leftovers).isEmpty()
    }
}
