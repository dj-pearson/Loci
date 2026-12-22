package app.lociate.android.ui.screen.map

import androidx.lifecycle.SavedStateHandle
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import app.lociate.android.domain.model.LocusCategory
import app.lociate.android.domain.repository.LocusRepository
import app.lociate.android.service.LocationService
import app.lociate.android.util.NetworkMonitor
import app.lociate.android.widget.WidgetUpdater
import dagger.hilt.android.lifecycle.HiltViewModel
import javax.inject.Inject
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch

/** Loading and Empty are separate, so that "no notes yet" is never shown before it is known. */
sealed interface MapState {
    data object Loading : MapState

    data object Empty : MapState

    /** @param notes those in [category]; may be none. */
    data class Content(val notes: List<ListedNote>, val category: LocusCategory?) : MapState
}

/** Where the map should go next. */
sealed interface MapMove {
    data class To(val latitude: Double, val longitude: Double) : MapMove

    /** The phone cannot tell where it is. */
    data object Unknown : MapMove
}

@HiltViewModel
class MapViewModel @Inject constructor(
    private val savedState: SavedStateHandle,
    locusRepository: LocusRepository,
    private val locationService: LocationService,
    private val widgetUpdater: WidgetUpdater,
    networkMonitor: NetworkMonitor
) : ViewModel() {

    val isOnline: StateFlow<Boolean> = networkMonitor.isConnected

    val state: StateFlow<MapState> = combine(
        locusRepository.observeAllActive(),
        locusRepository.observeIdsSharedByOthers(),
        savedState.getStateFlow<LocusCategory?>(KEY_CATEGORY, null)
    ) { notes, byOthers, category ->
        if (notes.isEmpty()) {
            MapState.Empty
        } else {
            MapState.Content(
                notes = notes
                    .filter { category == null || it.category == category }
                    .map { ListedNote(it, isMine = it.id.toString() !in byOthers) },
                category = category
            )
        }
    }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), MapState.Loading)

    fun selectCategory(category: LocusCategory?) {
        savedState[KEY_CATEGORY] = category
    }

    private val _hasLocationPermission = MutableStateFlow(locationService.hasLocationPermission)

    /** Showing the user's position without the permission makes the map throw. */
    val hasLocationPermission: StateFlow<Boolean> = _hasLocationPermission.asStateFlow()

    /** Call on resume and after asking: it may have been changed in system settings. */
    fun refreshPermission() {
        _hasLocationPermission.value = locationService.hasLocationPermission
    }

    /** Where the user was last seen, to open the map there. Never waits for a new fix. */
    suspend fun startPosition(): Pair<Double, Double>? =
        locationService.lastKnownLocation()?.let { it.latitude to it.longitude }
            ?: widgetUpdater.lastRecordedLocation()

    private val _move = MutableStateFlow<MapMove?>(null)
    val move: StateFlow<MapMove?> = _move.asStateFlow()

    private val _isLocating = MutableStateFlow(false)
    val isLocating: StateFlow<Boolean> = _isLocating.asStateFlow()

    /** Finds the user for the recentre button. */
    fun recentre() {
        if (_isLocating.value) return
        _isLocating.value = true
        viewModelScope.launch {
            val fix = locationService.currentLocation(LOCATION_WAIT_MS)
            _isLocating.value = false
            _move.value = fix?.let { MapMove.To(it.latitude, it.longitude) } ?: MapMove.Unknown
        }
    }

    fun onMoved() {
        _move.value = null
    }

    private companion object {
        const val KEY_CATEGORY = "category"
        const val LOCATION_WAIT_MS = 10_000L
    }
}
