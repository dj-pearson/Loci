package app.lociate.android.service

import android.os.Bundle
import android.speech.RecognitionListener
import android.speech.SpeechRecognizer
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import timber.log.Timber

/**
 * Turns speech into text while a note is recorded (US-319).
 *
 * A recognizer session ends at the first pause, so sessions are chained until [finish] and
 * their results joined. Nothing here can fail a recording: when recognition is missing or
 * gives up, [status] says so and the note is saved without a transcript.
 *
 * Call from the main thread, as SpeechRecognizer requires.
 */
class SpeechRecognitionService(private val engine: SpeechEngine) {

    enum class Status { IDLE, LISTENING, UNAVAILABLE }

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)

    private val segments = mutableListOf<String>()
    private var partial = ""

    /** Bumped for each session, so a late callback from an old one is ignored. */
    private var session = 0
    private var isSessionActive = false
    private var wantsMore = false
    private var failures = 0
    private var restart: Job? = null
    private var lastResult: CompletableDeferred<Unit>? = null

    private val _text = MutableStateFlow("")

    /** Everything heard so far, including the utterance still being worked out. */
    val text: StateFlow<String> = _text.asStateFlow()

    private val _status = MutableStateFlow(Status.IDLE)
    val status: StateFlow<Status> = _status.asStateFlow()

    fun startListening() {
        reset()
        if (!engine.isAvailable) {
            _status.value = Status.UNAVAILABLE
            return
        }
        wantsMore = true
        _status.value = Status.LISTENING
        listen()
    }

    /**
     * Stops listening and returns the transcript. Waits briefly for the last utterance's
     * final wording and otherwise keeps its partial one, so the end of a note is not lost.
     */
    suspend fun finish(): String {
        wantsMore = false
        restart?.cancel()
        if (isSessionActive) {
            val result = CompletableDeferred<Unit>().also { lastResult = it }
            engine.stop()
            withTimeoutOrNull(FINAL_RESULT_TIMEOUT_MS) { result.await() }
        }
        val transcript = _text.value
        close()
        return transcript
    }

    /** Stops for good without waiting, for example because the recorder needs the microphone. */
    fun giveUp() {
        if (_status.value != Status.LISTENING) return
        close()
        _status.value = Status.UNAVAILABLE
    }

    /** Ends the session and releases the recognizer. The text stays readable. */
    fun close() {
        wantsMore = false
        session++
        isSessionActive = false
        restart?.cancel()
        lastResult?.complete(Unit)
        lastResult = null
        engine.destroy()
        if (_status.value == Status.LISTENING) _status.value = Status.IDLE
    }

    private fun reset() {
        close()
        segments.clear()
        partial = ""
        failures = 0
        _text.value = ""
        _status.value = Status.IDLE
    }

    private fun listen() {
        isSessionActive = true
        session++
        try {
            engine.start(Listener(session))
        } catch (e: RuntimeException) {
            Timber.w(e, "Speech recognizer could not start")
            giveUp()
        }
    }

    private fun publish() {
        _text.value = (segments + partial).filter { it.isNotBlank() }.joinToString(" ")
    }

    private fun endSession(finalText: String?) {
        isSessionActive = false
        // An error, or an empty result, must not throw away words already on screen.
        segments += finalText?.takeIf { it.isNotBlank() } ?: partial
        partial = ""
        publish()
        lastResult?.complete(Unit)
    }

    private fun listenAgain(delayMs: Long) {
        if (!wantsMore) return
        restart = scope.launch {
            delay(delayMs)
            if (wantsMore) listen()
        }
    }

    private inner class Listener(private val id: Int) : RecognitionListener {

        override fun onPartialResults(partialResults: Bundle?) {
            if (id != session) return
            val heard = partialResults.firstMatch() ?: return
            failures = 0
            partial = heard
            publish()
        }

        override fun onResults(results: Bundle?) {
            if (id != session) return
            failures = 0
            endSession(results.firstMatch())
            listenAgain(RESTART_DELAY_MS)
        }

        override fun onError(error: Int) {
            if (id != session) return
            endSession(finalText = null)
            when {
                !wantsMore -> Unit
                error in SILENCE -> listenAgain(RESTART_DELAY_MS)
                error in PERMANENT || ++failures >= MAX_FAILURES -> {
                    Timber.w("Transcription stopped after recognizer error $error")
                    giveUp()
                }
                else -> listenAgain(RETRY_DELAY_MS * failures)
            }
        }

        override fun onReadyForSpeech(params: Bundle?) = Unit
        override fun onBeginningOfSpeech() = Unit
        override fun onRmsChanged(rmsdB: Float) = Unit
        override fun onBufferReceived(buffer: ByteArray?) = Unit
        override fun onEndOfSpeech() = Unit
        override fun onEvent(eventType: Int, params: Bundle?) = Unit
    }

    private fun Bundle?.firstMatch(): String? =
        this?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
            ?.firstOrNull()?.takeIf { it.isNotBlank() }

    companion object {
        const val FINAL_RESULT_TIMEOUT_MS = 1_500L
        private const val RESTART_DELAY_MS = 50L
        private const val RETRY_DELAY_MS = 300L
        private const val MAX_FAILURES = 3

        /** Nobody spoke. Normal while someone gathers their thoughts. */
        private val SILENCE = setOf(
            SpeechRecognizer.ERROR_NO_MATCH,
            SpeechRecognizer.ERROR_SPEECH_TIMEOUT
        )

        /** Trying again cannot help: no permission, or no model for this language. */
        private val PERMANENT = setOf(
            SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS,
            SpeechRecognizer.ERROR_LANGUAGE_NOT_SUPPORTED,
            SpeechRecognizer.ERROR_LANGUAGE_UNAVAILABLE
        )
    }
}
