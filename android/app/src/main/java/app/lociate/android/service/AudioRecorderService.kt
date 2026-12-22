package app.lociate.android.service

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaRecorder
import android.os.Build
import app.lociate.android.util.AppConstants
import java.io.File
import java.util.UUID
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.asStateFlow
import timber.log.Timber

/** Owns the one microphone session the app may have. Call from the main thread. */
class AudioRecorderService(private val context: Context) {

    private val audioManager = context.getSystemService(AudioManager::class.java)
    private var recorder: MediaRecorder? = null
    private var currentFile: File? = null
    private var focusRequest: AudioFocusRequest? = null

    /** MediaRecorder stopped itself; the file is complete even if stop() then complains. */
    private var stoppedItself = false

    private val _isRecording = MutableStateFlow(false)
    val isRecording: StateFlow<Boolean> = _isRecording.asStateFlow()

    private val _amplitude = MutableStateFlow(0f)
    val amplitude: StateFlow<Float> = _amplitude.asStateFlow()

    private val _stopRequests = MutableSharedFlow<Unit>(extraBufferCapacity = 1)

    /** Stop was tapped outside the recording screen. Whoever started the recording ends it. */
    val stopRequests: SharedFlow<Unit> = _stopRequests.asSharedFlow()

    fun requestStop() {
        _stopRequests.tryEmit(Unit)
    }

    /** A phone or internet call has taken the microphone, so the rest would be silence. */
    val isInterruptedByCall: Boolean
        get() = audioManager?.mode in CALL_MODES

    /**
     * Android gave the microphone to another client. It lets only one ordinary app capture
     * at a time, and the speech recognizer can be that other app.
     */
    val isSilenced: Boolean
        get() = Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q &&
            recorder?.activeRecordingConfiguration?.isClientSilenced == true

    /**
     * Starts recording and returns the file path.
     *
     * US-314: MediaRecorder throws from almost every call here (no permission, microphone
     * in use, no storage), so the whole setup is guarded. On failure nothing is left
     * behind: the recorder is released and the empty file removed.
     *
     * US-318: refused while a recording is running. A second recorder would replace the
     * reference to the first and leave it capturing with nothing able to stop it.
     */
    fun startRecording(): Result<String> {
        if (recorder != null) return Result.failure(IllegalStateException("Already recording"))

        val file = File(audioDirectory(context), "${UUID.randomUUID()}.m4a")
        var newRecorder: MediaRecorder? = null

        return try {
            newRecorder = createMediaRecorder()
            newRecorder.apply {
                setAudioSource(MediaRecorder.AudioSource.MIC)
                setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
                setAudioEncoder(MediaRecorder.AudioEncoder.AAC)
                setAudioSamplingRate(AppConstants.AUDIO_SAMPLE_RATE)
                setAudioEncodingBitRate(AppConstants.AUDIO_BIT_RATE)
                setAudioChannels(AppConstants.AUDIO_CHANNELS)
                setOutputFile(file.absolutePath)
                // The screen stops at the limit. This is for when it is too busy to.
                setMaxDuration(AppConstants.MAX_RECORDING_MS + LIMIT_MARGIN_MS)
                setOnInfoListener { _, what, _ ->
                    if (what == MediaRecorder.MEDIA_RECORDER_INFO_MAX_DURATION_REACHED) {
                        stoppedItself = true
                        requestStop()
                    }
                }
                setOnErrorListener { _, what, extra ->
                    Timber.w("Recorder error $what/$extra")
                    requestStop()
                }
                prepare()
                start()
            }
            stoppedItself = false
            recorder = newRecorder
            currentFile = file
            _isRecording.value = true
            pauseOtherAudio()
            Result.success(file.absolutePath)
        } catch (e: Exception) {
            Timber.e(e, "Failed to start recording")
            newRecorder?.release()
            file.delete()
            Result.failure(e)
        }
    }

    /**
     * Ends the recording and returns its path, or null when there is nothing worth keeping.
     *
     * MediaRecorder.stop() throws when no audio was captured, which is what a tap that is
     * too short does. The file it leaves cannot be played, so it is deleted.
     */
    fun stopRecording(): String? {
        val active = recorder ?: return null
        val file = currentFile
        val stopped = try {
            active.stop()
            true
        } catch (e: RuntimeException) {
            Timber.w(e, "Recording did not finish cleanly")
            stoppedItself && file != null && file.length() > 0
        }
        active.release()
        recorder = null
        currentFile = null
        _amplitude.value = 0f
        _isRecording.value = false
        resumeOtherAudio()

        if (!stopped) file?.delete()
        return file?.absolutePath?.takeIf { stopped }
    }

    /** Reads the level since the last call into [amplitude]. */
    fun updateAmplitude() {
        _amplitude.value = try {
            (recorder?.maxAmplitude ?: 0) / 32767f
        } catch (e: RuntimeException) {
            0f
        }
    }

    fun deleteRecording(filePath: String) {
        if (!File(filePath).delete()) Timber.w("Recording was already gone")
    }

    /** Music would otherwise play into the note. Refusal is no reason not to record. */
    private fun pauseOtherAudio() {
        val request = AudioFocusRequest
            .Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_EXCLUSIVE)
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_ASSISTANT)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                    .build()
            )
            // Losing focus is not acted on: the speech recognizer takes it too. A call is
            // what matters, and isInterruptedByCall detects that.
            .setOnAudioFocusChangeListener { }
            .build()
        audioManager?.requestAudioFocus(request)
        focusRequest = request
    }

    private fun resumeOtherAudio() {
        focusRequest?.let { audioManager?.abandonAudioFocusRequest(it) }
        focusRequest = null
    }

    private fun createMediaRecorder(): MediaRecorder {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            MediaRecorder(context)
        } else {
            @Suppress("DEPRECATION")
            MediaRecorder()
        }
    }

    companion object {
        private const val LIMIT_MARGIN_MS = 1_000
        private val CALL_MODES =
            setOf(AudioManager.MODE_IN_CALL, AudioManager.MODE_IN_COMMUNICATION)

        fun audioDirectory(context: Context): File =
            File(context.filesDir, "audio").also { it.mkdirs() }
    }
}
