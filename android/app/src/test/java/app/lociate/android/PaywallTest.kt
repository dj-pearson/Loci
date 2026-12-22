package app.lociate.android

import android.app.Application
import androidx.activity.ComponentActivity
import androidx.compose.ui.test.SemanticsNodeInteraction
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.lociate.android.data.repository.EntitlementRepository
import app.lociate.android.domain.model.BillingPeriod
import app.lociate.android.domain.model.PeriodUnit
import app.lociate.android.domain.model.PlanOffer
import app.lociate.android.domain.model.SubscriptionPlan
import app.lociate.android.domain.model.SubscriptionTier
import app.lociate.android.service.PurchaseOutcome
import app.lociate.android.ui.screen.paywall.PaywallMessage
import app.lociate.android.ui.screen.paywall.PaywallScreen
import app.lociate.android.ui.screen.paywall.PaywallTerm
import app.lociate.android.ui.screen.paywall.PaywallViewModel
import app.lociate.android.ui.theme.LociateTheme
import com.google.common.truth.Truth.assertThat
import io.mockk.coEvery
import io.mockk.mockk
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** US-329: nothing is priced or sold without the store, and the terms are next to the button. */
@RunWith(AndroidJUnit4::class)
@Config(application = Application::class)
class PaywallTest {

    @get:Rule
    val compose = createAndroidComposeRule<ComponentActivity>()

    private val store = FakeStore()
    private val entitlements = EntitlementRepository(
        store,
        mockk(relaxed = true) { coEvery { getUserProfile() } returns null },
        inMemoryPreferences(),
        mockk(relaxed = true),
        mockk()
    )
    private val month = BillingPeriod(1, PeriodUnit.MONTH)
    private val offers = listOf(
        PlanOffer(
            SubscriptionPlan.PREMIUM_MONTHLY,
            "4,00 EUR",
            month,
            freeTrial = BillingPeriod(7, PeriodUnit.DAY)
        ),
        PlanOffer(SubscriptionPlan.FAMILY_MONTHLY, "6,00 EUR", month),
        PlanOffer(SubscriptionPlan.LIFETIME_INDIVIDUAL, "60,00 EUR", period = null)
    )

    private fun text(res: Int, vararg args: Any) = compose.activity.getString(res, *args)
    private fun isShown(text: String) =
        compose.onAllNodesWithText(text, substring = true).fetchSemanticsNodes().isNotEmpty()

    private fun show() = PaywallViewModel(store, entitlements).also { viewModel ->
        compose.setContent { LociateTheme { PaywallScreen(onBack = {}, viewModel = viewModel) } }
    }

    private fun PaywallViewModel.buy(outcome: PurchaseOutcome): PaywallMessage? {
        store.outcome = outcome
        purchase(compose.activity, SubscriptionPlan.PREMIUM_MONTHLY)
        return uiState.value.message
    }

    @Test
    fun withoutProductsThereIsNoPriceAndARetry() {
        store.offline = true
        show()
        assertThat(isShown("EUR")).isFalse()
        assertThat(isShown("$")).isFalse()
        assertThat(isShown(text(R.string.paywall_subscribe))).isFalse()
        compose.onNodeWithText(text(R.string.paywall_unavailable_network)).assertExists()

        store.offline = false
        store.offers = offers
        compose.onNodeWithText(text(R.string.try_again)).performScrollTo().performClick()
        compose.onNodeWithText("4,00 EUR per month").assertExists()
    }

    @Test
    fun aTrialStatesItsLengthAndPriceAndCanBeStarted() {
        store.offers = offers
        show()
        compose.onNodeWithText("7 days free, then 4,00 EUR per month").assertExists()
        compose.onNodeWithText(text(R.string.paywall_start_trial)).assertIsEnabled()
        compose.onNodeWithText(text(R.string.paywall_renewal_terms)).assertExists()
        for (link in listOf(
            R.string.terms_of_service, R.string.privacy_policy, R.string.paywall_manage
        )) {
            compose.onNodeWithText(text(link)).assertExists()
        }
    }

    /** With real text sizes: a chip narrower than a fingertip is centred in its touch area. */
    @Test
    @GraphicsMode(GraphicsMode.Mode.NATIVE)
    fun theTermsStartAtTheSameEdgeAsThePlans() {
        store.offers = offers
        show()
        fun left(node: SemanticsNodeInteraction) = node.fetchSemanticsNode().boundsInRoot.left
        val chip = left(compose.onNodeWithText(text(R.string.paywall_term_monthly)))
        val intro = text(R.string.paywall_intro, SubscriptionTier.FREE.maxLoci)
        assertThat(chip).isEqualTo(left(compose.onNodeWithText(intro)))
    }

    @Test
    fun theLifetimePlanIsOnOffer() {
        store.offers = offers
        show()
        compose.onNodeWithText(text(R.string.paywall_term_lifetime)).performClick()
        compose.onNodeWithText("60,00 EUR").assertExists()
        compose.onNodeWithText(text(R.string.paywall_buy)).assertIsEnabled()
        compose.onNodeWithText(text(R.string.paywall_once_terms)).assertExists()
    }

    @Test
    fun aPendingPaymentUnlocksNothing() {
        val viewModel = PaywallViewModel(store, entitlements)
        assertThat(viewModel.buy(PurchaseOutcome.Pending)).isEqualTo(PaywallMessage.PENDING)
        assertThat(entitlements.tier.value).isEqualTo(SubscriptionTier.FREE)
        assertThat(viewModel.buy(PurchaseOutcome.Cancelled)).isNull()
        assertThat(viewModel.buy(PurchaseOutcome.Failed(isNetwork = false)))
            .isEqualTo(PaywallMessage.PURCHASE_FAILED)
        assertThat(viewModel.buy(PurchaseOutcome.Completed(SubscriptionTier.FREE)))
            .isEqualTo(PaywallMessage.NOT_ACTIVE_YET)

        assertThat(viewModel.buy(PurchaseOutcome.Completed(SubscriptionTier.PREMIUM)))
            .isEqualTo(PaywallMessage.PURCHASED)
        assertThat(entitlements.tier.value).isEqualTo(SubscriptionTier.PREMIUM)
    }

    @Test
    fun restoringSaysWhatItFound() {
        val viewModel = PaywallViewModel(store, entitlements)
        viewModel.restorePurchases()
        assertThat(viewModel.uiState.value.message).isEqualTo(PaywallMessage.NOTHING_TO_RESTORE)

        store.tiers[null] = SubscriptionTier.FAMILY
        viewModel.restorePurchases()
        assertThat(viewModel.uiState.value.message).isEqualTo(PaywallMessage.RESTORED)
        assertThat(entitlements.tier.value).isEqualTo(SubscriptionTier.FAMILY)

        store.offline = true
        viewModel.restorePurchases()
        assertThat(viewModel.uiState.value.message).isEqualTo(PaywallMessage.NO_CONNECTION)
    }

    @Test
    fun aRetryKeepsTheChosenTermWhenItStillExists() {
        store.offers = offers
        val viewModel = PaywallViewModel(store, entitlements)
        viewModel.selectTerm(PaywallTerm.LIFETIME)
        viewModel.loadOffers()
        assertThat(viewModel.uiState.value.term).isEqualTo(PaywallTerm.LIFETIME)
    }
}
