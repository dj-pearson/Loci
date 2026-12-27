package app.lociate.android.ui.screen.detail

import androidx.lifecycle.SavedStateHandle
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import app.lociate.android.data.local.entity.HouseholdEntity
import app.lociate.android.data.remote.api.ApiException
import app.lociate.android.data.remote.api.HouseholdRepository
import app.lociate.android.data.remote.api.SyncRepository
import app.lociate.android.data.repository.ArchivedNotes
import app.lociate.android.di.ApplicationScope
import app.lociate.android.domain.model.Locus
import app.lociate.android.domain.model.LocusCategory
import app.lociate.android.domain.repository.LocusRepository
import app.lociate.android.service.AudioPlayerService
import app.lociate.android.util.CrashReporting
import dagger.hilt.android.lifecycle.HiltViewModel
import java.io.File
import javax.inject.Inject
import kotlinx.coroutines.CancellationException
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
import timber.log.Timber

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

/** Whether there is a note to show, and if not, what is known about it. */
enum class NoteLookup {
    /** On this phone, or the database has not answered yet. */
    HERE,

    /** Not here. A sync is looking for it. */
    SEARCHING,

    /** Not on the server either, or not shared with the user any more. */
    MISSING,

    /** The server could not be asked. */
    FAILED
}

@HiltViewModel
class LocusDetailViewModel @Inject constructor(
    savedStateHandle: SavedStateHandle,
    private val locusRepository: LocusRepository,
    private val archivedNotes: ArchivedNotes,
    private val audioPlayer: AudioPlayerService,
    private val syncRepository: SyncRepository,
    householdRepository: HouseholdRepository,
    @ApplicationScope private val applicationScope: CoroutineScope
) : ViewModel() {

    private val locusId: String = savedStateHandle.get<String>("locusId").orEmpty().lowercase()

    /** Null while loading, and when [lookup] has not found it. */
    val locus: StateFlow<Locus?> = locusRepository.observeById(locusId)
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), null)

    /** Another member's note can be read and heard, but only its author can change it. */
    val canEdit: StateFlow<Boolean> = locusRepository.observeIsSharedByOther(locusId)
        .map { !it }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), false)

    /** Recorded here by an account that has signed out. Only that account can share it. */
    val isFromAnotherAccount: StateFlow<Boolean> =
        locusRepository.observeIsFromAnotherAccount(locusId)
            .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), false)

    /** The household this note could be shared with, or null when there is none. */
    val household: StateFlow<HouseholdEntity?> = householdRepository.household
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), null)

    private val _isFinished = MutableStateFlow(false)

    /** The note has been archived or deleted, so there is nothing left to show here. */
    val isFinished: StateFlow<Boolean> = _isFinished.asStateFlow()

    /** Deleting this note empties [locus] too, on the way out, and that is no surprise. */
    private var isDeleting = false

    /** The answer for a note that is not here. */
    private val searchResult = MutableStateFlow(NoteLookup.SEARCHING)

    /**
     * US-322: a notification can name a note that this phone has not downloaded yet, so the
     * server is asked before anyone is told that it does not exist.
     */
    val lookup: StateFlow<NoteLookup> =
        combine(locusRepository.observeById(locusId), searchResult) { note, result ->
            if (note != null || isDeleting) NoteLookup.HERE else result
        }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), NoteLookup.HERE)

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
                .map { File(it.audioFilePath) to File(it.audioFilePath).lastModified() }
                .distinctUntilChanged()
                .collect { (file, _) -> audioPlayer.reload(file.path) }
        }
        viewModelScope.launch {
            if (locusRepository.getById(locusId) == null) {
                search()
            } else {
                // If it goes while the screen is open, a sync has just taken it away.
                searchResult.value = NoteLookup.MISSING
            }
        }
    }

    /** Waits for a pass that is running and then runs a whole one, so the answer is certain. */
    private suspend fun search() {
        searchResult.value = NoteLookup.SEARCHING
        searchResult.value = try {
            syncRepository.sync()
            NoteLookup.MISSING
        } catch (e: CancellationException) {
            throw e
        } catch (e: ApiException) {
            Timber.w("Could not look for a note: ${e.message}")
            NoteLookup.FAILED
        } catch (e: Exception) {
            Timber.e(e, "Could not look for a note")
            CrashReporting.captureException(e, mapOf("operation" to "note_lookup"))
            NoteLookup.FAILED
        }
    }

    fun searchAgain() {
        viewModelScope.launch { search() }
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
