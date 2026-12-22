package app.lociate.android.ui.screen.settings

import androidx.fragment.app.FragmentActivity
import androidx.lifecycle.ViewModel
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.viewModelScope
import app.lociate.android.data.local.entity.HouseholdEntity
import app.lociate.android.data.remote.api.ApiException
import app.lociate.android.data.remote.api.ApiFailure
import app.lociate.android.data.remote.api.AuthRepository
import app.lociate.android.data.remote.api.AuthState
import app.lociate.android.data.remote.api.HouseholdRepository
import app.lociate.android.data.remote.api.ProfileRepository
import app.lociate.android.data.remote.api.SyncProgress
import app.lociate.android.data.remote.api.SyncRepository
import app.lociate.android.data.repository.EntitlementRepository
import app.lociate.android.domain.model.SubscriptionTier
import app.lociate.android.service.AlertPreferences
import app.lociate.android.service.AlertSettings
import app.lociate.android.service.BiometricLockService
import app.lociate.android.service.SyncScheduler
import app.lociate.android.util.AppPermissions
import app.lociate.android.util.InputSanitizer
import app.lociate.android.util.NetworkMonitor
import dagger.hilt.android.lifecycle.HiltViewModel
import javax.inject.Inject
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch

/**
 * Backs the Settings screen's security section (US-212).
 *
 * The biometric toggle was previously local `remember { mutableStateOf(false) }`
 * state — it reset on every recomposition and persisted nothing, so the setting
 * the tier table and Settings screen advertised did not exist.
 */
@HiltViewModel
class SettingsViewModel @Inject constructor(
    private val biometricLockService: BiometricLockService,
    private val authRepository: AuthRepository,
    private val profileRepository: ProfileRepository,
    householdRepository: HouseholdRepository,
    syncRepository: SyncRepository,
    private val syncScheduler: SyncScheduler,
    entitlements: EntitlementRepository,
    private val appPermissions: AppPermissions,
    alertSettings: AlertSettings,
    networkMonitor: NetworkMonitor
) : ViewModel() {

    /** US-312: who is signed in, from the live auth state and the cached profile. */
    sealed interface AccountState {
        data object Loading : AccountState
        data object SignedOut : AccountState
        data class SignedIn(
            /** Falls back to the e-mail until the profile has been fetched once. */
            val name: String,
            val email: String,
            val tier: SubscriptionTier,
            /** Empty until there is one; the server is where it is kept. */
            val displayName: String,
            /** False while the profile has never been read, so there is nothing to change. */
            val hasProfile: Boolean,
            val isDigestEnabled: Boolean,
            /**
             * The server writes the summary, so there is one only for notes that sync: with a
             * paid plan, or in a household.
             */
            val hasDigest: Boolean
        ) : AccountState
    }

    val accountState: StateFlow<AccountState> =
        combine(
            authRepository.authState,
            profileRepository.profile,
            entitlements.tier,
            householdRepository.household
        ) { auth, profile, tier, household ->
            when (auth) {
                AuthState.Loading -> AccountState.Loading
                AuthState.Unauthenticated -> AccountState.SignedOut
                is AuthState.Authenticated -> {
                    val own = profile?.takeIf { it.authId == auth.userId }
                    AccountState.SignedIn(
                        name = own?.displayName?.takeIf { it.isNotBlank() } ?: auth.email,
                        email = auth.email,
                        tier = tier,
                        displayName = own?.displayName.orEmpty(),
                        hasProfile = own != null,
                        isDigestEnabled = own?.digestEnabled ?: true,
                        hasDigest = tier.hasCloudSync || household != null
                    )
                }
            }
        }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), AccountState.Loading)

    fun signOut() {
        viewModelScope.launch { authRepository.signOut() }
    }

    /** Null when the user is in no household. */
    val household: StateFlow<HouseholdEntity?> = householdRepository.household
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), null)

    val syncProgress: StateFlow<SyncProgress> = syncRepository.progress

    val isOnline: StateFlow<Boolean> = networkMonitor.isConnected

    fun syncNow() = syncScheduler.syncNow()

    private val _profileError = MutableStateFlow<ApiFailure?>(null)

    /** Why the last change to the profile was not kept. */
    val profileError: StateFlow<ApiFailure?> = _profileError.asStateFlow()

    fun onProfileErrorShown() {
        _profileError.value = null
    }

    /** US-239 */
    fun setDisplayName(name: String) {
        val cleaned = InputSanitizer.sanitizeDisplayName(name).trim()
        if (cleaned.isNotEmpty()) changeProfile { profileRepository.updateDisplayName(cleaned) }
    }

    /** US-245 */
    fun setDigestEnabled(isEnabled: Boolean) =
        changeProfile { profileRepository.setDigestEnabled(isEnabled) }

    private fun changeProfile(change: suspend () -> Unit) {
        viewModelScope.launch {
            try {
                change()
            } catch (e: ApiException) {
                _profileError.value = e.failure
            }
        }
    }

    private val _canRemind = MutableStateFlow(appPermissions.canDeliverReminders)

    /** US-314: true when every permission a proximity reminder needs is granted. */
    val canRemind: StateFlow<Boolean> = _canRemind.asStateFlow()

    /** US-335: whether the user wants them, and when. */
    val alerts: StateFlow<AlertPreferences> = alertSettings.preferences

    data class SecurityState(
        /** False means a fingerprint, face or screen lock has to be set up first. */
        val canAuthenticate: Boolean = false,
        val isLockEnabled: Boolean = false,
    )

    private val _securityState = MutableStateFlow(readSecurityState())
    val securityState: StateFlow<SecurityState> = _securityState.asStateFlow()

    /**
     * US-323: asks the user to authenticate first; see [BiometricLockService.setEnabled].
     *
     * On the activity's scope, not this model's: a prompt belongs to the activity showing
     * it, and one left over from before a rotation would never answer.
     */
    fun setBiometricLockEnabled(activity: FragmentActivity, enabled: Boolean) {
        activity.lifecycleScope.launch {
            biometricLockService.setEnabled(activity, enabled)
            _securityState.value = readSecurityState()
        }
    }

    /** Re-reads what system settings can change while the app is backgrounded. */
    fun refresh() {
        _securityState.value = readSecurityState()
        _canRemind.value = appPermissions.canDeliverReminders
    }

    private fun readSecurityState() = SecurityState(
        canAuthenticate = biometricLockService.canAuthenticate(),
        isLockEnabled = biometricLockService.isEnabled.value
    )
}
