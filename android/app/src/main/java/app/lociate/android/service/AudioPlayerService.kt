package app.lociate.android.service

import android.media.MediaPlayer
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import timber.log.Timber

/** Plays one recording at a time. Call it from the main thread. */
class AudioPlayerService {

    private var mediaPlayer: MediaPlayer? = null

    /** The file [mediaPlayer] holds, playing or paused. */
    private var loadedPath: String? = null
    private var progressJob: Job? = null
    private val scope = CoroutineScope(Dispatchers.Main)

    private val _isPlaying = MutableStateFlow(false)
    val isPlaying: StateFlow<Boolean> = _isPlaying.asStateFlow()

    private val _duration = MutableStateFlow(0)

    /** Milliseconds; 0 until a recording is loaded. */
    val duration: StateFlow<Int> = _duration.asStateFlow()

    private val _currentPosition = MutableStateFlow(0)
    val currentPosition: StateFlow<Int> = _currentPosition.asStateFlow()

    private val _hasFailed = MutableStateFlow(false)

    /** The last recording asked for is missing or cannot be played. */
    val hasFailed: StateFlow<Boolean> = _hasFailed.asStateFlow()

    /**
     * Opens a recording without playing it, so its length is known and it can be scrubbed.
     * Does nothing when it is open already.
     *
     * @return false when it cannot be played.
     */
    fun load(filePath: String): Boolean {
        if (mediaPlayer != null && loadedPath == filePath) return true
        stop()

        val player = MediaPlayer()
        return try {
            player.setDataSource(filePath)
            player.prepare()
            player.setOnCompletionListener {
                it.seekTo(0)
                _isPlaying.value = false
                _currentPosition.value = 0
                progressJob?.cancel()
            }
            player.setOnErrorListener { _, what, extra ->
                Timber.w("Playback failed: $what, $extra")
                stop()
                _hasFailed.value = true
                true
            }
            mediaPlayer = player
            loadedPath = filePath
            _duration.value = player.duration
            true
        } catch (e: Exception) {
            Timber.w(e, "Could not open a recording")
            player.release()
            _hasFailed.value = true
            false
        }
    }

    /** Opens [filePath] again although it may be open: there is another recording in it now. */
    fun reload(filePath: String): Boolean {
        stop()
        return load(filePath)
    }

    /** Plays from the start. */
    fun play(filePath: String) {
        stop()
        if (load(filePath)) resume()
    }

    /** Pauses, or goes on from where this recording was paused or scrubbed to. */
    fun playPause(filePath: String) {
        when {
            _isPlaying.value && loadedPath == filePath -> pause()
            load(filePath) -> resume()
        }
    }

    fun pause() {
        mediaPlayer?.pause()
        _isPlaying.value = false
        progressJob?.cancel()
    }

    fun resume() {
        val player = mediaPlayer ?: return
        player.start()
        _isPlaying.value = true
        startProgressUpdates()
    }

    fun seekTo(filePath: String, positionMs: Int) {
        if (!load(filePath)) return
        val target = positionMs.coerceIn(0, _duration.value)
        mediaPlayer?.seekTo(target)
        _currentPosition.value = target
    }

    fun stop() {
        progressJob?.cancel()
        mediaPlayer?.release()
        mediaPlayer = null
        loadedPath = null
        _isPlaying.value = false
        _hasFailed.value = false
        _duration.value = 0
        _currentPosition.value = 0
    }

    private fun startProgressUpdates() {
        progressJob?.cancel()
        progressJob = scope.launch {
            while (isActive) {
                mediaPlayer?.let { if (it.isPlaying) _currentPosition.value = it.currentPosition }
                delay(100)
            }
        }
    }
}
