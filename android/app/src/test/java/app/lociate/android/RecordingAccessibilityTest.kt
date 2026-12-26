package app.lociate.android

import android.app.Application
import android.content.Context
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assert
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.hasScrollAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.unit.Density
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.lociate.android.service.SpeechRecognitionService
import app.lociate.android.ui.screen.record.RecordingScreen
import app.lociate.android.ui.screen.record.RecordingViewModel
import app.lociate.android.ui.theme.LociateTheme
import com.google.common.truth.Truth.assertThat
import io.mockk.every
import io.mockk.mockk
import io.mockk.verify
import kotlinx.coroutines.flow.MutableStateFlow
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** US-340: recording works without seeing the screen, and with very large text. */
@RunWith(AndroidJUnit4::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(application = Application::class, qualifiers = "w360dp-h720dp")
class RecordingAccessibilityTest {

    @get:Rule
    val compose = createComposeRule()

    private val recording = MutableStateFlow(false)
    private val spoken = MutableStateFlow("")
    private val viewModel = mockk<RecordingViewModel>(relaxed = true) {
        every { isRecording } returns recording
        every { amplitude } returns MutableStateFlow(0.6f)
        every { liveTranscript } returns spoken
        every { transcriptionStatus } returns MutableStateFlow(SpeechRecognitionService.Status.LISTENING)
        every { elapsedSeconds } returns MutableStateFlow(12)
        every { notice } returns MutableStateFlow(null)
        every { draft } returns MutableStateFlow(null)
        every { hasMicrophonePermission } returns true
        every { hasLocationPermission } returns true
        every { startRecording() } answers { recording.value = true }
        every { stopRecording(any()) } answers { recording.value = false }
    }
    private var fontScale by mutableStateOf(1f)

    private fun show() = compose.setContent {
        val density = LocalDensity.current
        CompositionLocalProvider(LocalDensity provides Density(density.density, fontScale)) {
            LociateTheme {
                RecordingScreen(onDismiss = {}, onSaved = {}, onUpgradeClick = {}, viewModel = viewModel)
            }
        }
    }

    private fun text(id: Int) = ApplicationProvider.getApplicationContext<Context>().getString(id)

    private fun buttons(label: Int) =
        compose.onAllNodes(hasContentDescription(text(label)) and hasClickAction())

    @Test
    fun oneButtonStartsAndStopsTheRecording() {
        show()
        buttons(R.string.record_button_label).assertCountEquals(1)
        buttons(R.string.stop_recording).assertCountEquals(0)

        buttons(R.string.record_button_label)[0].performClick()
        buttons(R.string.record_button_label).assertCountEquals(0)
        buttons(R.string.stop_recording).assertCountEquals(1)

        buttons(R.string.stop_recording)[0].performClick()
        verify { viewModel.stopRecording(any()) }
        buttons(R.string.record_button_label).assertCountEquals(1)
    }

    @Test
    fun talkBackHearsTheTranscriptWithoutBeingInterrupted() {
        recording.value = true
        spoken.value = "the spare key"
        show()
        compose.onNode(hasText("the spare key")).assert(
            SemanticsMatcher("is a polite live region") {
                it.config.getOrNull(SemanticsProperties.LiveRegion) == LiveRegionMode.Polite
            }
        )
    }

    @Test
    fun aLongTranscriptScrollsAndTheButtonStaysInReachWithTextTwiceAsLarge() {
        recording.value = true
        spoken.value = "Behind the third pot, the blue one by the back door. ".repeat(30)
        fontScale = 2f
        show()

        val range = compose.onNode(hasScrollAction()).fetchSemanticsNode()
            .config[SemanticsProperties.VerticalScrollAxisRange]
        assertThat(range.maxValue()).isGreaterThan(0f)

        buttons(R.string.stop_recording)[0].performScrollTo().assertIsDisplayed()
        buttons(R.string.stop_recording)[0].performClick()
        verify { viewModel.stopRecording(any()) }
    }

    @Test
    fun theButtonIsOnScreenHoweverMuchHasBeenSaid() {
        recording.value = true
        spoken.value = "Behind the third pot, the blue one by the back door. ".repeat(30)
        show()
        buttons(R.string.stop_recording)[0].assertIsDisplayed()
    }
}
