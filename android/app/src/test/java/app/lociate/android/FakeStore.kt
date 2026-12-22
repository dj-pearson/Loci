package app.lociate.android

import android.app.Activity
import app.lociate.android.domain.model.PlanOffer
import app.lociate.android.domain.model.SubscriptionPlan
import app.lociate.android.domain.model.SubscriptionTier
import app.lociate.android.service.PurchaseOutcome
import app.lociate.android.service.Store
import app.lociate.android.service.StoreException
import kotlinx.coroutines.flow.MutableSharedFlow

/** A scriptable RevenueCat. Each customer has a tier; null is the anonymous customer. */
class FakeStore : Store {
    override var isConfigured = true
    override var customerId: String? = null
    override val tierUpdates = MutableSharedFlow<SubscriptionTier>()

    val tiers = mutableMapOf<String?, SubscriptionTier>()
    var offline = false
    var offers = emptyList<PlanOffer>()
    var outcome: PurchaseOutcome = PurchaseOutcome.Cancelled

    private fun <T> answer(value: () -> T): T {
        if (offline) throw StoreException(isNetwork = true)
        return value()
    }

    private fun tier() = tiers[customerId] ?: SubscriptionTier.FREE

    override suspend fun logIn(customerId: String) = answer {
        this.customerId = customerId
        tier()
    }

    override suspend fun logOut() = answer {
        customerId = null
        tier()
    }

    override suspend fun currentTier() = answer { tier() }
    override suspend fun offers() = answer { offers }
    override suspend fun purchase(activity: Activity, plan: SubscriptionPlan) = outcome
    override suspend fun restore() = answer { tier() }
}
