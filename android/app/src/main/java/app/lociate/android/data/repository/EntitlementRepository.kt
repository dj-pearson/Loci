package app.lociate.android.data.repository

import app.lociate.android.data.local.dao.HouseholdDao
import app.lociate.android.data.remote.api.AuthState
import app.lociate.android.domain.model.SubscriptionTier
import app.lociate.android.service.PurchaseOutcome
import app.lociate.android.service.Store
import app.lociate.android.service.StoreException
import app.lociate.android.util.SecurePreferences
import app.lociate.android.widget.WidgetUpdater
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import timber.log.Timber

/**
 * The one answer to "what has this user paid for" (US-328). Every gate reads [tier].
 *
 * RevenueCat decides. The last answer is stored, so a paying user who opens the app
 * offline keeps what they paid for. The server's own copy of the tier is only used until
 * RevenueCat has answered, or in a build that has no RevenueCat key.
 */
@Singleton
class EntitlementRepository @Inject constructor(
    private val store: Store,
    private val householdDao: HouseholdDao,
    private val securePreferences: SecurePreferences,
    private val widgetUpdater: WidgetUpdater
) {
    private val _tier = MutableStateFlow(stored())
    val tier: StateFlow<SubscriptionTier> = _tier.asStateFlow()

    private val mutex = Mutex()
    private var account: AuthState = AuthState.Loading

    /** The auth id [tier] belongs to; null for a purchase made before signing in. */
    private var tierOwner: String? = null
    private var storeHasAnswered = false

    /** Follows the account and the store. Never returns; run it in the application scope. */
    suspend fun follow(authState: Flow<AuthState>) = coroutineScope {
        launch { store.tierUpdates.collect { mutex.withLock { accept(it) } } }
        authState.distinctUntilChanged().collect { state ->
            mutex.withLock {
                account = state
                if (state !is AuthState.Loading) {
                    changeOwner((state as? AuthState.Authenticated)?.userId)
                }
            }
            refresh()
        }
    }

    /**
     * Asks RevenueCat again, first making sure it acts for the signed-in account. Call it
     * when the app comes to the foreground, which also retries a failed attempt.
     */
    suspend fun refresh() = mutex.withLock {
        if (!store.isConfigured) return@withLock
        try {
            when (val state = account) {
                AuthState.Loading -> return@withLock
                is AuthState.Authenticated -> {
                    // The webhook finds the user by this id, so it has to be exactly theirs.
                    val id = state.userId.lowercase()
                    accept(if (store.customerId == id) store.currentTier() else store.logIn(id))
                }
                AuthState.Unauthenticated ->
                    accept(if (store.customerId == null) store.currentTier() else store.logOut())
            }
        } catch (e: StoreException) {
            Timber.d("Tier not refreshed; keeping ${_tier.value}")
        }
    }

    /**
     * Takes the tier from the user's server row and returns the one to cache with it.
     * It lags behind a purchase, so it never takes away what RevenueCat may still confirm.
     */
    suspend fun acceptServerTier(
        authId: String,
        serverTier: SubscriptionTier
    ): SubscriptionTier = mutex.withLock {
        changeOwner(authId)
        if (!store.isConfigured || (!storeHasAnswered && serverTier > _tier.value)) apply(serverTier)
        _tier.value
    }

    suspend fun accept(outcome: PurchaseOutcome) {
        if (outcome is PurchaseOutcome.Completed) mutex.withLock { accept(outcome.tier) }
    }

    /** @return the restored tier, [SubscriptionTier.FREE] when there was nothing to restore. */
    suspend fun restore(): SubscriptionTier {
        val restored = store.restore()
        mutex.withLock { accept(restored) }
        return restored
    }

    /** One account's plan must not carry over to the next one on this phone. */
    private suspend fun changeOwner(authId: String?) {
        if (tierOwner != null && tierOwner != authId) {
            storeHasAnswered = false
            apply(SubscriptionTier.FREE)
        }
        tierOwner = authId
    }

    private suspend fun accept(tier: SubscriptionTier) {
        storeHasAnswered = true
        apply(tier)
    }

    private suspend fun apply(tier: SubscriptionTier) {
        securePreferences.putString(KEY_TIER, tier.name)
        householdDao.getUserProfile()
            ?.takeIf { it.subscriptionTier != tier.name }
            ?.let { householdDao.updateSubscriptionTier(it.id, tier.name) }
        if (_tier.value == tier) return
        _tier.value = tier
        widgetUpdater.requestUpdate()
    }

    private fun stored(): SubscriptionTier =
        securePreferences.getString(KEY_TIER)
            ?.let { name -> SubscriptionTier.entries.find { it.name == name } }
            ?: SubscriptionTier.FREE

    companion object {
        const val KEY_TIER = "subscription_tier"
    }
}
