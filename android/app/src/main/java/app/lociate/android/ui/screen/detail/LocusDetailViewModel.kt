package app.lociate.android.ui.screen.detail

import androidx.lifecycle.SavedStateHandle
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import app.lociate.android.domain.model.Locus
import app.lociate.android.domain.model.LocusCategory
import app.lociate.android.domain.repository.LocusRepository
import app.lociate.android.service.AudioPlayerService
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch
import java.time.Instant
import javax.inject.Inject

@HiltViewModel
class LocusDetailViewModel @Inject constructor(
    savedStateHandle: SavedStateHandle,
    private val locusRepository: LocusRepository,
    val audioPlayer: AudioPlayerService
) : ViewModel() {

    private val locusId: String = savedStateHandle.get<String>("locusId").orEmpty().lowercase()

    val locus: StateFlow<Locus?> = locusRepository.observeById(locusId)
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), null)

    /** Deleting this note empties [locus] too, on the way out, and that is no surprise. */
    private var isDeleting = false

    /** US-322: there is no such note. False until the database has answered. */
    val isMissing: StateFlow<Boolean> = locusRepository.observeById(locusId)
        .map { it == null && !isDeleting }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), false)

    val isPlaying = audioPlayer.isPlaying
    val playbackProgress = audioPlayer.progress
    val playbackDuration = audioPlayer.duration
    val playbackPosition = audioPlayer.currentPosition

    private val _showEditSheet = MutableStateFlow(false)
    val showEditSheet: StateFlow<Boolean> = _showEditSheet.asStateFlow()

    fun playPause() {
        val currentLocus = locus.value ?: return

        if (audioPlayer.isPlaying.value) {
            audioPlayer.pause()
        } else {
            audioPlayer.play(currentLocus.audioFilePath)
        }
    }

    fun seekTo(positionMs: Int) {
        audioPlayer.seekTo(positionMs)
    }

    fun showEdit() {
        _showEditSheet.value = true
    }

    fun hideEdit() {
        _showEditSheet.value = false
    }

    fun updateCategory(category: LocusCategory) {
        val current = locus.value ?: return
        viewModelScope.launch {
            locusRepository.update(
                current.copy(category = category, updatedAt = Instant.now())
            )
        }
    }

    fun archive() {
        viewModelScope.launch {
            locusRepository.archive(locusId)
        }
    }

    fun delete() {
        isDeleting = true
        viewModelScope.launch {
            locusRepository.delete(locusId)
        }
    }

    override fun onCleared() {
        super.onCleared()
        audioPlayer.stop()
    }
}
