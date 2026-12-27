package app.lociate.android.ui.screen.archive

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import app.lociate.android.data.repository.ArchivedNotes
import app.lociate.android.di.ApplicationScope
import app.lociate.android.domain.model.Locus
import app.lociate.android.domain.repository.LocusRepository
import dagger.hilt.android.lifecycle.HiltViewModel
import javax.inject.Inject
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch

/** Every archived note, with the way back and the way out (US-333, US-335). */
@HiltViewModel
class ArchivedViewModel @Inject constructor(
    private val archivedNotes: ArchivedNotes,
    private val locusRepository: LocusRepository,
    @ApplicationScope private val applicationScope: CoroutineScope
) : ViewModel() {

    /** Null until the database has answered. */
    val notes: StateFlow<List<Locus>?> = archivedNotes.notes
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), null)

    private val _isAtNoteLimit = MutableStateFlow(false)

    /** The free plan has no room for another active note. */
    val isAtNoteLimit: StateFlow<Boolean> = _isAtNoteLimit.asStateFlow()

    fun onNoteLimitShown() {
        _isAtNoteLimit.value = false
    }

    fun restore(id: String) {
        applicationScope.launch { _isAtNoteLimit.value = !archivedNotes.restore(id) }
    }

    fun delete(id: String) {
        applicationScope.launch { locusRepository.delete(id) }
    }
}
