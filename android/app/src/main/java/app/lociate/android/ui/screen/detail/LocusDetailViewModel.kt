package app.lociate.android.ui.screen.detail

import androidx.lifecycle.SavedStateHandle
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import app.lociate.android.data.local.entity.HouseholdEntity
import app.lociate.android.data.remote.api.HouseholdRepository
import app.lociate.android.domain.model.Locus
import app.lociate.android.domain.model.LocusCategory
import app.lociate.android.domain.repository.LocusRepository
import app.lociate.android.service.AudioPlayerService
import dagger.hilt.android.lifecycle.HiltViewModel
import javax.inject.Inject
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch

@HiltViewModel
class LocusDetailViewModel @Inject constructor(
    savedStateHandle: SavedStateHandle,
    private val locusRepository: LocusRepository,
    val audioPlayer: AudioPlayerService,
    householdRepository: HouseholdRepository
) : ViewModel() {

    private val locusId: String = savedStateHandle.get<String>("locusId").orEmpty().lowercase()

    val locus: StateFlow<Locus?> = locusRepository.observeById(locusId)
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), null)

    /** Another member's note can be read and heard, but only its author can change it. */
    val canEdit: StateFlow<Boolean> = locusRepository.observeIsSharedByOther(locusId)
        .map { !it }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), false)

    /** The household this note could be shared with, or null when there is none. */
    val household: StateFlow<HouseholdEntity?> = householdRepository.household
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), null)

    private val _isFinished = MutableStateFlow(false)

    /** The note has been archived or deleted, so there is nothing left to show here. */
    val isFinished: StateFlow<Boolean> = _isFinished.asStateFlow()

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
            locusRepository.update(current.copy(category = category))
        }
    }

    fun setShared(isShared: Boolean) {
        val householdId = household.value?.id ?: return
        viewModelScope.launch {
            locusRepository.setShared(locusId, householdId.takeIf { isShared })
        }
    }

    fun archive() {
        viewModelScope.launch {
            locusRepository.archive(locusId)
            _isFinished.value = true
        }
    }

    fun delete() {
        isDeleting = true
        viewModelScope.launch {
            locusRepository.delete(locusId)
            _isFinished.value = true
        }
    }

    override fun onCleared() {
        super.onCleared()
        audioPlayer.stop()
    }
}
