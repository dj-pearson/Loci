package app.lociate.android.ui.screen.map

import androidx.lifecycle.SavedStateHandle
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import app.lociate.android.data.remote.api.AuthRepository
import app.lociate.android.data.remote.api.AuthState
import app.lociate.android.data.remote.api.SyncRepository
import app.lociate.android.data.repository.EntitlementRepository
import app.lociate.android.di.ApplicationScope
import app.lociate.android.domain.model.LocusCategory
import app.lociate.android.domain.repository.LocusRepository
import app.lociate.android.service.LocationService
import app.lociate.android.service.SyncProblem
import app.lociate.android.service.SyncScheduler
import app.lociate.android.util.HapticManager
import app.lociate.android.util.NetworkMonitor
import app.lociate.android.widget.WidgetUpdater
import dagger.hilt.android.lifecycle.HiltViewModel
import java.time.Instant
import java.time.ZoneId
import javax.inject.Inject
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

data class NoteListState(
    val isLoading: Boolean = true,
    /** True when there are no notes at all, not when a filter hides them. */
    val isEmpty: Boolean = false,
    val sections: List<NoteSection> = emptyList(),
    val sort: NoteSort = NoteSort.NEWEST,
    val category: LocusCategory? = null,
    val isSelecting: Boolean = false,
    val selected: Set<String> = emptySet()
)

/** The list of active notes (US-333, US-337). */
@HiltViewModel
class LocusListViewModel @Inject constructor(
    private val savedState: SavedStateHandle,
    private val locusRepository: LocusRepository,
    private val locationService: LocationService,
    private val widgetUpdater: WidgetUpdater,
    private val syncRepository: SyncRepository,
    private val syncScheduler: SyncScheduler,
    private val networkMonitor: NetworkMonitor,
    authRepository: AuthRepository,
    entitlements: EntitlementRepository,
    private val haptics: HapticManager,
    @ApplicationScope private val applicationScope: CoroutineScope
) : ViewModel() {

    private data class Selection(val isActive: Boolean = false, val ids: Set<String> = emptySet())

    private val sort = savedState.getStateFlow(KEY_SORT, NoteSort.NEWEST)
    private val category = savedState.getStateFlow<LocusCategory?>(KEY_CATEGORY, null)
    private val position = MutableStateFlow<Pair<Double, Double>?>(null)
    private val selection = MutableStateFlow(Selection())

    private val notes = combine(
        locusRepository.observeAllActive(),
        locusRepository.observeIdsSharedByOthers()
    ) { notes, byOthers ->
        notes.map { ListedNote(it, isMine = it.id.toString() !in byOthers) }
    }

    val state: StateFlow<NoteListState> = combine(
        notes,
        sort,
        category,
        position,
        selection
    ) { notes, sort, category, position, selection ->
        val shown = notes.filter { category == null || it.note.category == category }
        // What cannot be seen must not be archived along with the rest.
        val selectable = shown.filter { it.isMine }.map { it.id }.toSet()
        NoteListState(
            isLoading = false,
            isEmpty = notes.isEmpty(),
            sections = NoteOrder.arrange(
                shown,
                sort,
                position,
                Instant.now(),
                ZoneId.systemDefault()
            ),
            sort = sort,
            category = category,
            isSelecting = selection.isActive && notes.isNotEmpty(),
            selected = selection.ids intersect selectable
        )
    }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), NoteListState())

    init {
        if (sort.value == NoteSort.NEAREST) refreshPosition()
    }

    // --- Order and filter ---

    private val _isLocationUnknown = MutableStateFlow(false)

    /** Sorting by distance was refused because there is no position to measure from. */
    val isLocationUnknown: StateFlow<Boolean> = _isLocationUnknown.asStateFlow()

    fun onLocationUnknownShown() {
        _isLocationUnknown.value = false
    }

    fun setSort(sort: NoteSort) {
        if (sort != NoteSort.NEAREST) {
            savedState[KEY_SORT] = sort
            return
        }
        viewModelScope.launch {
            position.value = findPosition()
            if (position.value == null) {
                _isLocationUnknown.value = true
            } else {
                savedState[KEY_SORT] = sort
            }
        }
    }

    /** Call when the list comes back into view: the user may have moved. */
    fun refreshPosition() {
        if (sort.value != NoteSort.NEAREST) return
        viewModelScope.launch { findPosition()?.let { position.value = it } }
    }

    private suspend fun findPosition(): Pair<Double, Double>? =
        (locationService.lastKnownLocation() ?: locationService.currentLocation(LOCATION_WAIT_MS))
            ?.let { it.latitude to it.longitude }
            ?: widgetUpdater.lastRecordedLocation()

    fun selectCategory(category: LocusCategory?) {
        savedState[KEY_CATEGORY] = category
    }

    // --- Selection ---

    fun startSelecting(id: String? = null) {
        selection.value = Selection(isActive = true, ids = setOfNotNull(id))
    }

    fun stopSelecting() {
        selection.value = Selection()
    }

    fun toggleSelected(id: String) = selection.update {
        it.copy(ids = if (id in it.ids) it.ids - id else it.ids + id)
    }

    // --- Archive and delete ---

    private val _archived = MutableStateFlow<List<String>?>(null)

    /** What was just archived and can still be undone. */
    val archived: StateFlow<List<String>?> = _archived.asStateFlow()

    /** At once, so leaving the screen cannot lose it. [undoArchive] takes it back. */
    fun archive(ids: Collection<String>) {
        if (ids.isEmpty()) return
        stopSelecting()
        haptics.archived()
        applicationScope.launch {
            ids.forEach { locusRepository.archive(it) }
            _archived.value = ids.toList()
        }
    }

    fun undoArchive() {
        val ids = _archived.value ?: return
        _archived.value = null
        applicationScope.launch { ids.forEach { locusRepository.unarchive(it) } }
    }

    fun onArchivedShown() {
        _archived.value = null
    }

    fun delete(ids: Collection<String>) {
        stopSelecting()
        applicationScope.launch { ids.forEach { locusRepository.delete(it) } }
    }

    // --- Sync ---

    val isOnline: StateFlow<Boolean> = networkMonitor.isConnected

    /** Whether pulling the list down can do anything: signed in, on a plan with sync. */
    val canRefresh: StateFlow<Boolean> = combine(
        authRepository.authState,
        entitlements.tier
    ) { auth, tier -> auth is AuthState.Authenticated && tier.hasCloudSync }
        .stateIn(viewModelScope, SharingStarted.Eagerly, false)

    /** Set when the last pass failed for a reason the user has not been told about otherwise. */
    val syncProblem: StateFlow<SyncProblem?> = syncRepository.progress
        .map { progress ->
            progress.problem.takeIf {
                it == SyncProblem.SERVER || it == SyncProblem.SESSION_ENDED
            }
        }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), null)

    private val _isRefreshing = MutableStateFlow(false)
    val isRefreshing: StateFlow<Boolean> = _isRefreshing.asStateFlow()

    fun refresh() {
        if (!canRefresh.value || _isRefreshing.value) return
        syncScheduler.syncNow()
        // Offline the pass waits for a connection, which the banner already says.
        if (!isOnline.value) return
        _isRefreshing.value = true
        viewModelScope.launch {
            val hasStarted = withTimeoutOrNull(START_WAIT_MS) {
                syncRepository.progress.first { it.isRunning }
            } != null
            if (hasStarted) {
                withTimeoutOrNull(REFRESH_WAIT_MS) {
                    syncRepository.progress.first { !it.isRunning }
                }
            }
            _isRefreshing.value = false
        }
    }

    private companion object {
        const val KEY_SORT = "sort"
        const val KEY_CATEGORY = "category"
        const val LOCATION_WAIT_MS = 5_000L
        const val START_WAIT_MS = 5_000L
        const val REFRESH_WAIT_MS = 30_000L
    }
}
