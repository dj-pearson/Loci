package app.lociate.android.service

import android.content.Context
import android.content.Intent
import android.os.Build
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import java.util.Locale

/** The recognizer behind [SpeechRecognitionService], separate so it can be faked. */
interface SpeechEngine {
    val isAvailable: Boolean

    /** Listens for one utterance. Results and errors go to [listener]. */
    fun start(listener: RecognitionListener)

    /** Asks for the final result of the current utterance. */
    fun stop()
    fun destroy()
}

/**
 * Speech recognition that cannot leave the phone (US-319).
 *
 * The ordinary recognizer may send audio to a server, and EXTRA_PREFER_OFFLINE is only a
 * request. The on-device recognizer exists from Android 12 on, so older versions, and
 * phones without it, get no live transcript; the user can type one instead.
 */
class OnDeviceSpeechEngine(private val context: Context) : SpeechEngine {

    private var recognizer: SpeechRecognizer? = null

    override val isAvailable: Boolean
        get() = Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
            SpeechRecognizer.isOnDeviceRecognitionAvailable(context)

    override fun start(listener: RecognitionListener) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return
        val active = recognizer
            ?: SpeechRecognizer.createOnDeviceSpeechRecognizer(context).also { recognizer = it }
        active.setRecognitionListener(listener)
        active.startListening(recognitionIntent())
    }

    override fun stop() {
        recognizer?.stopListening()
    }

    override fun destroy() {
        recognizer?.destroy()
        recognizer = null
    }

    companion object {
        internal fun recognitionIntent(locale: Locale = Locale.getDefault()): Intent =
            Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
                putExtra(
                    RecognizerIntent.EXTRA_LANGUAGE_MODEL,
                    RecognizerIntent.LANGUAGE_MODEL_FREE_FORM
                )
                // A string: recognizers ignore a Locale object and use their own default.
                putExtra(RecognizerIntent.EXTRA_LANGUAGE, locale.toLanguageTag())
                putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, true)
                putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
                putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)
            }
    }
}
