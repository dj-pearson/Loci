package app.lociate.android.ui.screen.search

import androidx.lifecycle.SavedStateHandle
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import app.lociate.android.data.repository.EntitlementRepository
import app.lociate.android.domain.repository.LocusRepository
import app.lociate.android.ui.screen.map.ListedNote
import dagger.hilt.android.lifecycle.HiltViewModel
import javax.inject.Inject
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.FlowPreview
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.debounce
import kotlinx.coroutines.flow.flatMapLatest
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn

sealed interface SearchState {
    /** Nothing has been typed. */
    data object Idle : SearchState

    data class NoResults(val query: String) : SearchState

    data class Results(val notes: List<ListedNote>) : SearchState
}

@OptIn(FlowPreview::class, ExperimentalCoroutinesApi::class)
@HiltViewModel
class SearchViewModel @Inject constructor(
    private val savedState: SavedStateHandle,
    private val locusRepository: LocusRepository,
    entitlements: EntitlementRepository
) : ViewModel() {

    /** What is in the search field. The one copy of it, and it survives process death. */
    val query: StateFlow<String> = savedState.getStateFlow(KEY_QUERY, "")

    /** US-328: false on the free plan, where the screen offers the plans instead. */
    val canSearch: StateFlow<Boolean> = entitlements.tier.map { it.hasSearch }
        .stateIn(viewModelScope, SharingStarted.Eagerly, entitlements.tier.value.hasSearch)

    val state: StateFlow<SearchState> = combine(
        query.map { it.trim() }.debounce { if (it.isEmpty()) 0L else TYPING_PAUSE_MS },
        canSearch,
        ::Pair
    )
        .flatMapLatest { (query, allowed) ->
            if (!allowed || query.isEmpty()) {
                flowOf(SearchState.Idle)
            } else {
                combine(
                    locusRepository.search(query),
                    locusRepository.observeIdsSharedByOthers()
                ) { notes, byOthers ->
                    if (notes.isEmpty()) {
                        SearchState.NoResults(query)
                    } else {
                        SearchState.Results(
                            notes.map { ListedNote(it, isMine = it.id.toString() !in byOthers) }
                        )
                    }
                }
            }
        }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), SearchState.Idle)

    fun search(query: String) {
        savedState[KEY_QUERY] = query
    }

    private companion object {
        const val KEY_QUERY = "query"
        const val TYPING_PAUSE_MS = 300L
    }
}
