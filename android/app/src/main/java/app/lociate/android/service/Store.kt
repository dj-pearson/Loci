package app.lociate.android.service

import android.app.Activity
import android.content.Context
import app.lociate.android.BuildConfig
import app.lociate.android.domain.model.BillingPeriod
import app.lociate.android.domain.model.IntroPrice
import app.lociate.android.domain.model.PeriodUnit
import app.lociate.android.domain.model.PlanOffer
import app.lociate.android.domain.model.SubscriptionPlan
import app.lociate.android.domain.model.SubscriptionTier
import com.revenuecat.purchases.CustomerInfo
import com.revenuecat.purchases.Package
import com.revenuecat.purchases.PurchaseParams
import com.revenuecat.purchases.Purchases
import com.revenuecat.purchases.PurchasesConfiguration
import com.revenuecat.purchases.PurchasesErrorCode
import com.revenuecat.purchases.PurchasesException
import com.revenuecat.purchases.PurchasesTransactionException
import com.revenuecat.purchases.awaitCustomerInfo
import com.revenuecat.purchases.awaitLogIn
import com.revenuecat.purchases.awaitLogOut
import com.revenuecat.purchases.awaitOfferings
import com.revenuecat.purchases.awaitPurchase
import com.revenuecat.purchases.awaitRestore
import com.revenuecat.purchases.interfaces.UpdatedCustomerInfoListener
import com.revenuecat.purchases.models.Period
import com.revenuecat.purchases.models.StoreProduct
import dagger.hilt.android.qualifiers.ApplicationContext
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.channels.awaitClose
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.callbackFlow
import kotlinx.coroutines.flow.emptyFlow
import timber.log.Timber

/** The store could not answer. Carries no message: the SDK's text is not for users. */
class StoreException(val isNetwork: Boolean) : Exception()

sealed interface PurchaseOutcome {
    data class Completed(val tier: SubscriptionTier) : PurchaseOutcome

    /** Google is waiting for the payment, a cash code for example. Nothing is unlocked yet. */
    data object Pending : PurchaseOutcome
    data object Cancelled : PurchaseOutcome
    data class Failed(val isNetwork: Boolean) : PurchaseOutcome
}

/** What the app needs from RevenueCat, so the rules around it run without the SDK. */
interface Store {
    /** False in a build without a RevenueCat key. Nothing can be bought or looked up then. */
    val isConfigured: Boolean

    /** The customer RevenueCat currently acts for, or null while that is an anonymous one. */
    val customerId: String?

    /** Renewals, expiries and purchases that finish later. */
    val tierUpdates: Flow<SubscriptionTier>

    suspend fun logIn(customerId: String): SubscriptionTier
    suspend fun logOut(): SubscriptionTier
    suspend fun currentTier(): SubscriptionTier
    suspend fun offers(): List<PlanOffer>
    suspend fun purchase(activity: Activity, plan: SubscriptionPlan): PurchaseOutcome
    suspend fun restore(): SubscriptionTier
}

/**
 * RevenueCat, which the server's webhook also listens to (US-328).
 *
 * It acknowledges purchases itself and reports a pending payment as such, both of which
 * the hand-written Play Billing code got wrong.
 */
@Singleton
class RevenueCatStore @Inject constructor(
    @ApplicationContext context: Context
) : Store {

    /** Kept from the last [offers], because buying needs the SDK's own object. */
    private var packages: Map<SubscriptionPlan, Package> = emptyMap()

    override val isConfigured: Boolean = BuildConfig.REVENUECAT_API_KEY.isNotBlank()

    init {
        if (isConfigured) {
            Purchases.configure(
                PurchasesConfiguration.Builder(context, BuildConfig.REVENUECAT_API_KEY)
                    .automaticDeviceIdentifierCollectionEnabled(false)
                    .build()
            )
        } else {
            Timber.i("No RevenueCat key in this build, so purchases are off")
        }
    }

    private val purchases: Purchases
        get() = if (isConfigured) Purchases.sharedInstance else throw StoreException(isNetwork = false)

    override val customerId: String?
        get() = if (isConfigured && !purchases.isAnonymous) purchases.appUserID else null

    override val tierUpdates: Flow<SubscriptionTier>
        get() = if (!isConfigured) {
            emptyFlow()
        } else {
            callbackFlow {
                purchases.updatedCustomerInfoListener =
                    UpdatedCustomerInfoListener { trySend(tierOf(it)) }
                awaitClose { purchases.removeUpdatedCustomerInfoListener() }
            }
        }

    override suspend fun logIn(customerId: String) =
        ask { tierOf(purchases.awaitLogIn(customerId).customerInfo) }

    override suspend fun logOut() = ask { tierOf(purchases.awaitLogOut()) }

    override suspend fun currentTier() = ask { tierOf(purchases.awaitCustomerInfo()) }

    override suspend fun restore() = ask { tierOf(purchases.awaitRestore()) }

    override suspend fun offers(): List<PlanOffer> = ask {
        val available = purchases.awaitOfferings().current?.availablePackages.orEmpty()
            .mapNotNull { offered ->
                val plan = SubscriptionPlan.fromProductId(offered.product.id)
                    ?: SubscriptionPlan.fromProductId(offered.identifier)
                plan?.let { it to offered }
            }
            .toMap()
        packages = available
        available.mapNotNull { (plan, offered) -> offerFor(plan, offered.product) }
    }

    override suspend fun purchase(activity: Activity, plan: SubscriptionPlan): PurchaseOutcome {
        val offered = packages[plan] ?: return PurchaseOutcome.Failed(isNetwork = false)
        return try {
            val params = PurchaseParams.Builder(activity, offered)
            // Without the old product Google would run both subscriptions side by side.
            if (!plan.isLifetime) activeSubscription(except = plan)?.let(params::oldProductId)
            PurchaseOutcome.Completed(tierOf(purchases.awaitPurchase(params.build()).customerInfo))
        } catch (e: PurchasesTransactionException) {
            outcomeOf(e.code, e.userCancelled)
        } catch (e: PurchasesException) {
            outcomeOf(e.code, userCancelled = false)
        }
    }

    private suspend fun activeSubscription(except: SubscriptionPlan): String? =
        purchases.awaitCustomerInfo().activeSubscriptions
            .mapNotNull(SubscriptionPlan::fromProductId)
            .firstOrNull { it != except }
            ?.productId

    private suspend fun <T> ask(block: suspend () -> T): T = try {
        block()
    } catch (e: PurchasesException) {
        Timber.w("Store request failed: ${e.code}")
        throw StoreException(isNetwork = e.code.isNetwork)
    }

    companion object {
        const val ENTITLEMENT_PREMIUM = "premium"
        const val ENTITLEMENT_FAMILY = "family"

        private fun tierOf(info: CustomerInfo) = tierOf(info.entitlements.active.keys)

        /** Family includes everything in Premium, so it wins when both are active. */
        internal fun tierOf(activeEntitlements: Set<String>): SubscriptionTier = when {
            ENTITLEMENT_FAMILY in activeEntitlements -> SubscriptionTier.FAMILY
            ENTITLEMENT_PREMIUM in activeEntitlements -> SubscriptionTier.PREMIUM
            else -> SubscriptionTier.FREE
        }

        internal fun outcomeOf(code: PurchasesErrorCode, userCancelled: Boolean): PurchaseOutcome = when {
            code == PurchasesErrorCode.PaymentPendingError -> PurchaseOutcome.Pending
            userCancelled || code == PurchasesErrorCode.PurchaseCancelledError ->
                PurchaseOutcome.Cancelled
            else -> PurchaseOutcome.Failed(isNetwork = code.isNetwork)
        }

        private val PurchasesErrorCode.isNetwork: Boolean
            get() = this == PurchasesErrorCode.NetworkError

        /**
         * Splits what will be charged from what is free first. The first pricing phase of a
         * trial is "Free", which used to be shown as the price.
         */
        internal fun offerFor(plan: SubscriptionPlan, product: StoreProduct): PlanOffer? {
            if (plan.isLifetime) return PlanOffer(plan, product.price.formatted, period = null)
            // The same option RevenueCat buys when it is given the package.
            val option = product.defaultOption ?: return null
            val full = option.fullPricePhase ?: return null
            return PlanOffer(
                plan = plan,
                price = full.price.formatted,
                period = full.billingPeriod.toBillingPeriod() ?: return null,
                freeTrial = option.freePhase?.let { phase ->
                    phase.billingPeriod.toBillingPeriod()?.times(phase.billingCycleCount ?: 1)
                },
                intro = option.introPhase?.let { phase ->
                    phase.billingPeriod.toBillingPeriod()?.let {
                        IntroPrice(phase.price.formatted, it, phase.billingCycleCount ?: 1)
                    }
                }
            )
        }

        private fun BillingPeriod.times(cycles: Int) = copy(count = count * cycles.coerceAtLeast(1))

        private fun Period.toBillingPeriod(): BillingPeriod? {
            val unit = when (this.unit) {
                Period.Unit.DAY -> PeriodUnit.DAY
                Period.Unit.WEEK -> PeriodUnit.WEEK
                Period.Unit.MONTH -> PeriodUnit.MONTH
                Period.Unit.YEAR -> PeriodUnit.YEAR
                Period.Unit.UNKNOWN -> return null
            }
            return BillingPeriod(value, unit)
        }
    }
}
