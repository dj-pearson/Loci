package app.lociate.android

import android.app.Application
import android.content.Context
import android.media.MediaRecorder
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.lociate.android.service.AudioRecorderService
import app.lociate.android.service.SpeechRecognitionService
import app.lociate.android.ui.screen.record.RecordingViewModel
import app.lociate.android.util.AppPermissions
import com.google.common.truth.Truth.assertThat
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkConstructor
import io.mockk.unmockkConstructor
import io.mockk.verify
import org.junit.After
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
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
        val speech = mockk<SpeechRecognitionService>(relaxed = true)
        val viewModel = RecordingViewModel(
            audioRecorder = AudioRecorderService(context),
            speechRecognition = speech,
            locationService = mockk(relaxed = true),
            widgetUpdater = mockk(relaxed = true),
            householdDao = mockk(relaxed = true),
            appContext = context,
            appPermissions = AppPermissions(context),
            locusRepository = mockk(relaxed = true)
        )

        viewModel.startRecording()

        assertThat(viewModel.startFailed.value).isTrue()
        assertThat(viewModel.isRecording.value).isFalse()
        assertThat(viewModel.currentFilePath.value).isNull()
        assertThat(viewModel.showPostRecording.value).isFalse()
        verify(exactly = 0) { speech.startListening() }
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
