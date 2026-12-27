package app.lociate.android

import android.app.Application
import android.os.Bundle
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.lociate.android.service.OnDeviceSpeechEngine
import app.lociate.android.service.SpeechEngine
import app.lociate.android.service.SpeechRecognitionService
import com.google.common.truth.Truth.assertThat
import java.util.Locale
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.async
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runTest
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.annotation.Config

/** A recognizer the test speaks for. */
class FakeSpeechEngine : SpeechEngine {
    override var isAvailable = true
    var listener: RecognitionListener? = null
    var starts = 0
    var isStopped = false
    var isDestroyed = false

    override fun start(listener: RecognitionListener) {
        starts++
        isDestroyed = false
        isStopped = false
        this.listener = listener
    }

    override fun stop() {
        isStopped = true
    }

    override fun destroy() {
        isDestroyed = true
    }

    fun partial(text: String) = listener?.onPartialResults(results(text))
    fun hear(text: String) = listener?.onResults(results(text))
    fun fail(error: Int) = listener?.onError(error)

    private fun results(text: String) = Bundle().apply {
        putStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION, arrayListOf(text))
    }
}

@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(AndroidJUnit4::class)
@Config(application = Application::class)
class SpeechRecognitionServiceTest {

    private val dispatcher = UnconfinedTestDispatcher()

    @get:Rule
    val mainDispatcher = MainDispatcherRule(dispatcher)

    private val engine = FakeSpeechEngine()
    private val service = SpeechRecognitionService(engine)

    @Test
    fun wordsBeforeAndAfterAPauseAreBothKept() = runTest(dispatcher) {
        service.startListening()
        engine.hear("the spare key")
        advanceTimeBy(100)
        engine.fail(SpeechRecognizer.ERROR_NO_MATCH)
        advanceTimeBy(100)
        engine.hear("is under the mat")

        assertThat(engine.starts).isAtLeast(3)
        assertThat(service.finish()).isEqualTo("the spare key is under the mat")
    }

    @Test
    fun wordsThatNeverBecameFinalAreKept() = runTest(dispatcher) {
        service.startListening()
        engine.partial("turn left at")
        assertThat(service.finish()).isEqualTo("turn left at")
        assertThat(engine.isDestroyed).isTrue()
    }

    @Test
    fun finishingWaitsForTheFinalWording() = runTest(dispatcher) {
        service.startListening()
        engine.partial("turn left at the")
        val transcript = async { service.finish() }
        assertThat(engine.isStopped).isTrue()
        engine.hear("Turn left at the mill")
        assertThat(transcript.await()).isEqualTo("Turn left at the mill")
    }

    @Test
    fun aMissingRecognizerIsReported() {
        engine.isAvailable = false
        service.startListening()
        assertThat(service.status.value).isEqualTo(SpeechRecognitionService.Status.UNAVAILABLE)
        assertThat(engine.starts).isEqualTo(0)
    }

    @Test
    fun aMissingLanguageModelStopsWithoutLosingWords() = runTest(dispatcher) {
        service.startListening()
        engine.partial("hello")
        engine.fail(SpeechRecognizer.ERROR_LANGUAGE_UNAVAILABLE)
        assertThat(service.status.value).isEqualTo(SpeechRecognitionService.Status.UNAVAILABLE)
        assertThat(service.finish()).isEqualTo("hello")
    }

    @Test
    fun repeatedFailuresEndInsteadOfLooping() = runTest(dispatcher) {
        service.startListening()
        repeat(10) {
            engine.fail(SpeechRecognizer.ERROR_CLIENT)
            advanceTimeBy(5_000)
        }
        assertThat(engine.starts).isEqualTo(3)
        assertThat(service.status.value).isEqualTo(SpeechRecognitionService.Status.UNAVAILABLE)
    }

    @Test
    fun theRequestNamesTheLanguageAsATagAndStaysOffline() {
        val intent = OnDeviceSpeechEngine.recognitionIntent(Locale.CANADA_FRENCH)
        assertThat(intent.getStringExtra(RecognizerIntent.EXTRA_LANGUAGE)).isEqualTo("fr-CA")
        assertThat(intent.getBooleanExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, false)).isTrue()
    }
}
