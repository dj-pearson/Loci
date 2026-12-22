package app.lociate.android.ui.screen.paywall

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Check
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.hilt.navigation.compose.hiltViewModel
import app.lociate.android.R
import app.lociate.android.domain.model.PlanOffer
import app.lociate.android.domain.model.SubscriptionTier
import app.lociate.android.ui.component.BackTopBar
import app.lociate.android.ui.component.findActivity
import app.lociate.android.ui.component.openLink
import app.lociate.android.util.AppConstants

/** The plans, at the prices Google Play gives for this user (US-329). */
@Composable
fun PaywallScreen(
    onBack: () -> Unit,
    viewModel: PaywallViewModel = hiltViewModel()
) {
    val state by viewModel.uiState.collectAsState()
    val currentTier by viewModel.currentTier.collectAsState()
    val snackbar = remember { SnackbarHostState() }
    val activity = LocalContext.current.findActivity()

    val message = state.message?.let { stringResource(it.text) }
    LaunchedEffect(message) {
        if (message != null) {
            snackbar.showSnackbar(message)
            viewModel.onMessageShown()
        }
    }

    Box(modifier = Modifier.fillMaxSize()) {
        Column(modifier = Modifier.fillMaxSize()) {
            BackTopBar(stringResource(R.string.paywall_title), onBack)
            Column(
                modifier = Modifier
                    .fillMaxSize()
                    .verticalScroll(rememberScrollState())
                    .padding(horizontal = 16.dp)
                    .padding(bottom = 32.dp),
                verticalArrangement = Arrangement.spacedBy(16.dp)
            ) {
                Text(
                    text = stringResource(R.string.paywall_intro, SubscriptionTier.FREE.maxLoci),
                    style = MaterialTheme.typography.bodyLarge,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )

                val offers = state.offers
                if (offers is OffersState.Loaded) {
                    TermChips(offers.terms, state.term, viewModel::selectTerm)
                }

                for (tier in listOf(SubscriptionTier.PREMIUM, SubscriptionTier.FAMILY)) {
                    PlanCard(
                        tier = tier,
                        currentTier = currentTier,
                        offer = (offers as? OffersState.Loaded)?.offerFor(tier, state.term),
                        isBusy = state.isBusy,
                        onBuy = { offer -> activity?.let { viewModel.purchase(it, offer.plan) } }
                    )
                }

                when (offers) {
                    OffersState.Loading -> CircularProgressIndicator(
                        modifier = Modifier.align(Alignment.CenterHorizontally)
                    )
                    is OffersState.Unavailable -> OffersUnavailable(offers, viewModel::loadOffers)
                    is OffersState.Loaded -> Text(
                        text = stringResource(
                            if (state.term == PaywallTerm.LIFETIME) {
                                R.string.paywall_once_terms
                            } else {
                                R.string.paywall_renewal_terms
                            }
                        ),
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }

                PaywallLinks(isBusy = state.isBusy, onRestore = viewModel::restorePurchases)
            }
        }
        SnackbarHost(snackbar, modifier = Modifier.align(Alignment.BottomCenter))
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun TermChips(
    terms: List<PaywallTerm>,
    selected: PaywallTerm,
    onSelect: (PaywallTerm) -> Unit
) {
    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        terms.forEach { term ->
            FilterChip(
                selected = term == selected,
                onClick = { onSelect(term) },
                label = {
                    Text(
                        stringResource(
                            when (term) {
                                PaywallTerm.MONTHLY -> R.string.paywall_term_monthly
                                PaywallTerm.YEARLY -> R.string.paywall_term_yearly
                                PaywallTerm.LIFETIME -> R.string.paywall_term_lifetime
                            }
                        )
                    )
                }
            )
        }
    }
}

@Composable
private fun PlanCard(
    tier: SubscriptionTier,
    currentTier: SubscriptionTier,
    offer: PlanOffer?,
    isBusy: Boolean,
    onBuy: (PlanOffer) -> Unit
) {
    val resources = LocalContext.current.resources
    val isFamily = tier == SubscriptionTier.FAMILY
    Surface(
        shape = RoundedCornerShape(16.dp),
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
        modifier = Modifier.fillMaxWidth()
    ) {
        Column(
            modifier = Modifier.padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Text(
                text = stringResource(if (isFamily) R.string.family_tier else R.string.premium_tier),
                style = MaterialTheme.typography.titleLarge,
                modifier = Modifier.semantics { heading() }
            )
            if (offer != null) {
                Text(
                    text = offer.priceText(resources),
                    style = MaterialTheme.typography.titleMedium
                )
                offer.termsText(resources)?.let {
                    Text(
                        text = it,
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
            }
            featuresOf(tier).forEach { Feature(it) }

            when {
                currentTier == tier -> PlanNote(R.string.paywall_current_plan)
                currentTier > tier -> PlanNote(R.string.paywall_included)
                offer != null -> Button(
                    onClick = { onBuy(offer) },
                    enabled = !isBusy,
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Text(stringResource(offer.buttonLabel))
                }
            }
        }
    }
}

@Composable
private fun PlanNote(text: Int) = Text(
    text = stringResource(text),
    style = MaterialTheme.typography.labelLarge,
    color = MaterialTheme.colorScheme.primary
)

@Composable
private fun featuresOf(tier: SubscriptionTier): List<String> =
    if (tier == SubscriptionTier.FAMILY) {
        listOf(
            stringResource(R.string.paywall_feature_all_premium),
            stringResource(R.string.paywall_feature_household, tier.maxHouseholdMembers)
        )
    } else {
        listOf(
            stringResource(R.string.paywall_feature_unlimited),
            stringResource(R.string.paywall_feature_backup),
            stringResource(R.string.paywall_feature_search),
            stringResource(R.string.paywall_feature_categories),
            stringResource(R.string.paywall_feature_widget)
        )
    }

@Composable
private fun Feature(text: String) {
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Icon(
            Icons.Default.Check,
            contentDescription = null,
            tint = MaterialTheme.colorScheme.primary,
            modifier = Modifier.size(20.dp)
        )
        Text(text, style = MaterialTheme.typography.bodyMedium)
    }
}

@Composable
private fun OffersUnavailable(state: OffersState.Unavailable, onRetry: () -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(
            text = stringResource(
                if (state.isNetwork) {
                    R.string.paywall_unavailable_network
                } else {
                    R.string.paywall_unavailable
                }
            ),
            style = MaterialTheme.typography.bodyMedium,
            modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite }
        )
        OutlinedButton(onClick = onRetry) { Text(stringResource(R.string.try_again)) }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun PaywallLinks(isBusy: Boolean, onRestore: () -> Unit) {
    val links = LocalUriHandler.current
    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        TextButton(onClick = onRestore, enabled = !isBusy) {
            Text(stringResource(R.string.paywall_restore))
        }
        TextButton(onClick = { links.openLink(AppConstants.MANAGE_SUBSCRIPTION_URL) }) {
            Text(stringResource(R.string.paywall_manage))
        }
        TextButton(onClick = { links.openLink(AppConstants.TERMS_URL) }) {
            Text(stringResource(R.string.terms_of_service))
        }
        TextButton(onClick = { links.openLink(AppConstants.PRIVACY_URL) }) {
            Text(stringResource(R.string.privacy_policy))
        }
    }
}

private val PaywallMessage.text: Int
    get() = when (this) {
        PaywallMessage.PURCHASED -> R.string.paywall_purchased
        PaywallMessage.PENDING -> R.string.paywall_pending
        PaywallMessage.NOT_ACTIVE_YET -> R.string.paywall_not_active_yet
        PaywallMessage.PURCHASE_FAILED -> R.string.paywall_purchase_failed
        PaywallMessage.RESTORED -> R.string.paywall_restored
        PaywallMessage.NOTHING_TO_RESTORE -> R.string.paywall_nothing_to_restore
        PaywallMessage.RESTORE_FAILED -> R.string.paywall_restore_failed
        PaywallMessage.NO_CONNECTION -> R.string.paywall_no_connection
    }
