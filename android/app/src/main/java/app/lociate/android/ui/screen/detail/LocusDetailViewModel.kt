package app.lociate.android.ui.screen.detail

import androidx.lifecycle.SavedStateHandle
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import app.lociate.android.data.local.entity.HouseholdEntity
import app.lociate.android.data.remote.api.HouseholdRepository
import app.lociate.android.data.repository.ArchivedNotes
import app.lociate.android.di.ApplicationScope
import app.lociate.android.domain.model.Locus
import app.lociate.android.domain.model.LocusCategory
import app.lociate.android.domain.repository.LocusRepository
import app.lociate.android.service.AudioPlayerService
import dagger.hilt.android.lifecycle.HiltViewModel
import java.io.File
import javax.inject.Inject
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.filterNotNull
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch

data class Playback(
    val isPlaying: Boolean = false,
    val positionMs: Int = 0,
    /** 0 until the recording is open. */
    val durationMs: Int = 0,
    val problem: PlaybackProblem? = null
)

enum class PlaybackProblem {
    /** On the server, but not on this phone yet. */
    NOT_DOWNLOADED,
    MISSING,
    UNPLAYABLE
}

@HiltViewModel
class LocusDetailViewModel @Inject constructor(
    savedStateHandle: SavedStateHandle,
    private val locusRepository: LocusRepository,
    private val archivedNotes: ArchivedNotes,
    private val audioPlayer: AudioPlayerService,
    householdRepository: HouseholdRepository,
    @ApplicationScope private val applicationScope: CoroutineScope
) : ViewModel() {

    private val locusId: String = savedStateHandle.get<String>("locusId").orEmpty().lowercase()

    /** Null while loading, and when [isMissing]. */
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

    private val _isAtNoteLimit = MutableStateFlow(false)

    /** Restoring was refused: the free plan has no room for another active note. */
    val isAtNoteLimit: StateFlow<Boolean> = _isAtNoteLimit.asStateFlow()

    val playback: StateFlow<Playback> = combine(
        audioPlayer.isPlaying,
        audioPlayer.currentPosition,
        audioPlayer.duration,
        audioPlayer.hasFailed,
        locus
    ) { isPlaying, position, duration, hasFailed, note ->
        val problem = when {
            !hasFailed || note == null -> null
            File(note.audioFilePath).isFile -> PlaybackProblem.UNPLAYABLE
            note.remoteAudioPath != null -> PlaybackProblem.NOT_DOWNLOADED
            else -> PlaybackProblem.MISSING
        }
        Playback(isPlaying, position, duration, problem)
    }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), Playback())

    init {
        // Opened at once, so the length is shown and the slider works before the first play.
        // A recording that sync brings in later is a change too.
        viewModelScope.launch {
            locusRepository.observeById(locusId)
                .filterNotNull()
                .map { it.audioFilePath to File(it.audioFilePath).isFile }
                .distinctUntilChanged()
                .collect { (path, _) -> audioPlayer.load(path) }
        }
    }

    fun playPause() {
        locus.value?.let { audioPlayer.playPause(it.audioFilePath) }
    }

    fun seekTo(positionMs: Int) {
        locus.value?.let { audioPlayer.seekTo(it.audioFilePath, positionMs) }
    }

    // The writes below finish even when the user leaves the screen at once.

    fun saveEdit(category: LocusCategory, transcription: String, locationName: String) {
        applicationScope.launch {
            locusRepository.edit(locusId, category, transcription, locationName)
        }
    }

    fun setShared(isShared: Boolean) {
        val householdId = household.value?.id ?: return
        applicationScope.launch {
            locusRepository.setShared(locusId, householdId.takeIf { isShared })
        }
    }

    fun archive() {
        applicationScope.launch {
            locusRepository.archive(locusId)
            _isFinished.value = true
        }
    }

    /** Back to the list. The screen stays, because the note does. */
    fun restore() {
        applicationScope.launch {
            _isAtNoteLimit.value = !archivedNotes.restore(locusId)
        }
    }

    fun onNoteLimitShown() {
        _isAtNoteLimit.value = false
    }

    fun delete() {
        isDeleting = true
        audioPlayer.stop()
        applicationScope.launch {
            locusRepository.delete(locusId)
            _isFinished.value = true
        }
    }

    override fun onCleared() {
        super.onCleared()
        audioPlayer.stop()
    }
}
