package app.lociate.android

import android.app.Application
import android.content.Context
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.lociate.android.domain.model.SubscriptionPlan
import app.lociate.android.domain.model.SubscriptionTier
import app.lociate.android.service.PurchaseOutcome
import app.lociate.android.service.RevenueCatStore
import app.lociate.android.ui.screen.paywall.PaywallTerm
import app.lociate.android.ui.screen.paywall.buttonLabel
import app.lociate.android.ui.screen.paywall.priceText
import app.lociate.android.ui.screen.paywall.term
import app.lociate.android.ui.screen.paywall.termsText
import com.google.common.truth.Truth.assertThat
import com.revenuecat.purchases.PurchasesErrorCode
import com.revenuecat.purchases.models.Period
import com.revenuecat.purchases.models.Price
import com.revenuecat.purchases.models.PricingPhase
import com.revenuecat.purchases.models.RecurrenceMode
import com.revenuecat.purchases.models.StoreProduct
import com.revenuecat.purchases.models.SubscriptionOption
import io.mockk.every
import io.mockk.mockk
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.annotation.Config

/** US-328 and US-329: what RevenueCat says, in the app's own terms and words. */
@RunWith(AndroidJUnit4::class)
@Config(application = Application::class)
class RevenueCatStoreTest {

    private val resources = ApplicationProvider.getApplicationContext<Context>().resources

    private fun phase(price: String, iso: String, cycles: Int? = null) = PricingPhase(
        billingPeriod = Period.create(iso),
        recurrenceMode = RecurrenceMode.UNKNOWN,
        billingCycleCount = cycles,
        price = Price(price, 0, "EUR")
    )

    private fun subscription(
        full: PricingPhase,
        free: PricingPhase? = null,
        intro: PricingPhase? = null
    ): StoreProduct {
        val option = mockk<SubscriptionOption> {
            every { fullPricePhase } returns full
            every { freePhase } returns free
            every { introPhase } returns intro
        }
        return mockk { every { defaultOption } returns option }
    }

    private fun offer(plan: SubscriptionPlan, product: StoreProduct) =
        requireNotNull(RevenueCatStore.offerFor(plan, product))

    @Test
    fun entitlementsMapToTiers() {
        assertThat(RevenueCatStore.tierOf(emptySet())).isEqualTo(SubscriptionTier.FREE)
        assertThat(RevenueCatStore.tierOf(setOf("something"))).isEqualTo(SubscriptionTier.FREE)
        assertThat(RevenueCatStore.tierOf(setOf("premium"))).isEqualTo(SubscriptionTier.PREMIUM)
        assertThat(RevenueCatStore.tierOf(setOf("family"))).isEqualTo(SubscriptionTier.FAMILY)
        assertThat(RevenueCatStore.tierOf(setOf("premium", "family")))
            .isEqualTo(SubscriptionTier.FAMILY)
    }

    @Test
    fun everyProductMapsToItsPlanWithOrWithoutABasePlan() {
        for (plan in SubscriptionPlan.entries) {
            assertThat(SubscriptionPlan.fromProductId(plan.productId)).isEqualTo(plan)
            assertThat(SubscriptionPlan.fromProductId("${plan.productId}:base")).isEqualTo(plan)
        }
        assertThat(SubscriptionPlan.fromProductId("premium_weekly")).isNull()
    }

    @Test
    fun aPendingPaymentIsNotAPurchase() {
        assertThat(RevenueCatStore.outcomeOf(PurchasesErrorCode.PaymentPendingError, false))
            .isEqualTo(PurchaseOutcome.Pending)
        assertThat(RevenueCatStore.outcomeOf(PurchasesErrorCode.PurchaseCancelledError, true))
            .isEqualTo(PurchaseOutcome.Cancelled)
        assertThat(RevenueCatStore.outcomeOf(PurchasesErrorCode.NetworkError, false))
            .isEqualTo(PurchaseOutcome.Failed(isNetwork = true))
        assertThat(RevenueCatStore.outcomeOf(PurchasesErrorCode.StoreProblemError, false))
            .isEqualTo(PurchaseOutcome.Failed(isNetwork = false))
    }

    @Test
    fun aPlainSubscriptionShowsItsPriceAndPeriod() {
        val offer = offer(SubscriptionPlan.PREMIUM_YEARLY, subscription(phase("30,00 EUR", "P1Y")))
        assertThat(offer.priceText(resources)).isEqualTo("30,00 EUR per year")
        assertThat(offer.termsText(resources)).isNull()
        assertThat(offer.buttonLabel).isEqualTo(R.string.paywall_subscribe)
        assertThat(offer.term).isEqualTo(PaywallTerm.YEARLY)
    }

    @Test
    fun aTrialShowsItsLengthAndWhatFollows() {
        val offer = offer(
            SubscriptionPlan.PREMIUM_MONTHLY,
            subscription(phase("4,00 EUR", "P1M"), free = phase("Free", "P7D", cycles = 1))
        )
        assertThat(offer.priceText(resources)).isEqualTo("4,00 EUR per month")
        assertThat(offer.termsText(resources)).isEqualTo("7 days free, then 4,00 EUR per month")
        assertThat(offer.buttonLabel).isEqualTo(R.string.paywall_start_trial)
        assertThat(offer.term).isEqualTo(PaywallTerm.MONTHLY)
    }

    @Test
    fun anIntroductoryPriceIsNotShownAsThePrice() {
        val offer = offer(
            SubscriptionPlan.FAMILY_MONTHLY,
            subscription(phase("6,00 EUR", "P1M"), intro = phase("1,00 EUR", "P1M", cycles = 3))
        )
        assertThat(offer.priceText(resources)).isEqualTo("6,00 EUR per month")
        assertThat(offer.termsText(resources))
            .isEqualTo("1,00 EUR per month for 3 months, then 6,00 EUR per month")
    }

    @Test
    fun aLifetimePlanIsPaidOnce() {
        val product = mockk<StoreProduct> { every { price } returns Price("60,00 EUR", 0, "EUR") }
        val offer = offer(SubscriptionPlan.LIFETIME_FAMILY, product)
        assertThat(offer.priceText(resources)).isEqualTo("60,00 EUR")
        assertThat(offer.termsText(resources))
            .isEqualTo(resources.getString(R.string.paywall_terms_once))
        assertThat(offer.buttonLabel).isEqualTo(R.string.paywall_buy)
        assertThat(offer.term).isEqualTo(PaywallTerm.LIFETIME)
    }
}
