package app.lociate.android.ui.screen.search

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import app.lociate.android.data.repository.EntitlementRepository
import app.lociate.android.domain.model.Locus
import app.lociate.android.domain.repository.LocusRepository
import dagger.hilt.android.lifecycle.HiltViewModel
import kotlinx.coroutines.FlowPreview
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.debounce
import kotlinx.coroutines.flow.flatMapLatest
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn
import javax.inject.Inject

@OptIn(FlowPreview::class)
@HiltViewModel
class SearchViewModel @Inject constructor(
    private val locusRepository: LocusRepository,
    entitlements: EntitlementRepository
) : ViewModel() {

    private val _query = MutableStateFlow("")

    /** US-328: false on the free plan, where the screen offers the plans instead. */
    val canSearch: StateFlow<Boolean> = entitlements.tier.map { it.hasSearch }
        .stateIn(viewModelScope, SharingStarted.Eagerly, entitlements.tier.value.hasSearch)

    val results: StateFlow<List<Locus>> = combine(_query.debounce(300), canSearch, ::Pair)
        .flatMapLatest { (query, allowed) ->
            if (allowed && query.length >= 2) {
                locusRepository.search(query)
            } else {
                flowOf(emptyList())
            }
        }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5000), emptyList())

    fun search(query: String) {
        _query.value = query
    }
}
