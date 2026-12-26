package app.lociate.android.ui.screen.paywall

import android.app.Activity
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import app.lociate.android.data.repository.EntitlementRepository
import app.lociate.android.domain.model.PeriodUnit
import app.lociate.android.domain.model.PlanOffer
import app.lociate.android.domain.model.SubscriptionPlan
import app.lociate.android.domain.model.SubscriptionTier
import app.lociate.android.service.PurchaseOutcome
import app.lociate.android.service.Store
import app.lociate.android.service.StoreException
import dagger.hilt.android.lifecycle.HiltViewModel
import javax.inject.Inject
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

/** How the user would rather pay. */
enum class PaywallTerm { MONTHLY, YEARLY, LIFETIME }

sealed interface OffersState {
    data object Loading : OffersState

    /** No prices, so nothing is offered for sale. The user can try again. */
    data class Unavailable(val isNetwork: Boolean) : OffersState
    data class Loaded(val offers: List<PlanOffer>) : OffersState {
        val terms: List<PaywallTerm> =
            PaywallTerm.entries.filter { term -> offers.any { it.term == term } }

        fun offerFor(tier: SubscriptionTier, term: PaywallTerm): PlanOffer? =
            offers.find { it.plan.tier == tier && it.term == term }
    }
}

enum class PaywallMessage {
    PURCHASED,

    /** Google has not received the payment yet. */
    PENDING,

    /** Paid, but the plan is not active yet. */
    NOT_ACTIVE_YET,
    PURCHASE_FAILED,
    RESTORED,
    NOTHING_TO_RESTORE,
    RESTORE_FAILED,
    NO_CONNECTION
}

data class PaywallUiState(
    val offers: OffersState = OffersState.Loading,
    val term: PaywallTerm = PaywallTerm.YEARLY,
    val isBusy: Boolean = false,
    val message: PaywallMessage? = null
)

@HiltViewModel
class PaywallViewModel @Inject constructor(
    private val store: Store,
    private val entitlements: EntitlementRepository
) : ViewModel() {

    val currentTier: StateFlow<SubscriptionTier> = entitlements.tier

    private val _uiState = MutableStateFlow(PaywallUiState())
    val uiState: StateFlow<PaywallUiState> = _uiState.asStateFlow()

    init {
        loadOffers()
    }

    fun loadOffers() {
        _uiState.update { it.copy(offers = OffersState.Loading) }
        viewModelScope.launch {
            val loaded = try {
                store.offers()
                    .takeIf { it.isNotEmpty() }
                    ?.let(OffersState::Loaded)
                    ?: OffersState.Unavailable(isNetwork = false)
            } catch (e: StoreException) {
                OffersState.Unavailable(e.isNetwork)
            }
            _uiState.update {
                val terms = (loaded as? OffersState.Loaded)?.terms.orEmpty()
                it.copy(
                    offers = loaded,
                    term = if (it.term in terms) it.term else terms.firstOrNull() ?: it.term
                )
            }
        }
    }

    fun selectTerm(term: PaywallTerm) = _uiState.update { it.copy(term = term) }

    fun purchase(activity: Activity, plan: SubscriptionPlan) = whileBusy {
        val outcome = store.purchase(activity, plan)
        entitlements.accept(outcome)
        when (outcome) {
            is PurchaseOutcome.Completed -> if (outcome.tier >= plan.tier) {
                PaywallMessage.PURCHASED
            } else {
                PaywallMessage.NOT_ACTIVE_YET
            }
            PurchaseOutcome.Pending -> PaywallMessage.PENDING
            PurchaseOutcome.Cancelled -> null
            is PurchaseOutcome.Failed -> if (outcome.isNetwork) {
                PaywallMessage.NO_CONNECTION
            } else {
                PaywallMessage.PURCHASE_FAILED
            }
        }
    }

    fun restorePurchases() = whileBusy {
        try {
            if (entitlements.restore() == SubscriptionTier.FREE) {
                PaywallMessage.NOTHING_TO_RESTORE
            } else {
                PaywallMessage.RESTORED
            }
        } catch (e: StoreException) {
            if (e.isNetwork) PaywallMessage.NO_CONNECTION else PaywallMessage.RESTORE_FAILED
        }
    }

    fun onMessageShown() = _uiState.update { it.copy(message = null) }

    private fun whileBusy(action: suspend () -> PaywallMessage?) {
        if (_uiState.value.isBusy) return
        _uiState.update { it.copy(isBusy = true, message = null) }
        viewModelScope.launch {
            val message = try {
                action()
            } finally {
                _uiState.update { it.copy(isBusy = false) }
            }
            _uiState.update { it.copy(message = message) }
        }
    }
}

/** From what the store says, not from the product id, so the label cannot be wrong. */
internal val PlanOffer.term: PaywallTerm
    get() = when (period?.unit) {
        null -> PaywallTerm.LIFETIME
        PeriodUnit.YEAR -> PaywallTerm.YEARLY
        PeriodUnit.MONTH -> if (period.count >= 12) PaywallTerm.YEARLY else PaywallTerm.MONTHLY
        PeriodUnit.DAY, PeriodUnit.WEEK -> PaywallTerm.MONTHLY
    }
