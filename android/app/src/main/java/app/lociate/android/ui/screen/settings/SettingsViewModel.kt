package app.lociate.android.ui.screen.settings

import android.app.Application
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import app.lociate.android.data.remote.api.AuthRepository
import app.lociate.android.data.remote.api.AuthState
import app.lociate.android.data.remote.api.ProfileRepository
import app.lociate.android.domain.model.SubscriptionTier
import app.lociate.android.service.BiometricLockService
import app.lociate.android.util.AppPermissions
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
    application: Application,
    private val biometricLockService: BiometricLockService,
    private val authRepository: AuthRepository,
    profileRepository: ProfileRepository,
    private val appPermissions: AppPermissions
) : AndroidViewModel(application) {

    /** US-312: who is signed in, from the live auth state and the cached profile. */
    sealed interface AccountState {
        data object Loading : AccountState
        data object SignedOut : AccountState
        data class SignedIn(
            /** Falls back to the e-mail until the profile has been fetched once. */
            val name: String,
            val email: String,
            val tier: SubscriptionTier
        ) : AccountState
    }

    val accountState: StateFlow<AccountState> =
        combine(authRepository.authState, profileRepository.profile) { auth, profile ->
            when (auth) {
                AuthState.Loading -> AccountState.Loading
                AuthState.Unauthenticated -> AccountState.SignedOut
                is AuthState.Authenticated -> {
                    val own = profile?.takeIf { it.authId == auth.userId }
                    AccountState.SignedIn(
                        name = own?.displayName?.takeIf { it.isNotBlank() } ?: auth.email,
                        email = auth.email,
                        tier = SubscriptionTier.entries
                            .find { it.name == own?.subscriptionTier } ?: SubscriptionTier.FREE
                    )
                }
            }
        }.stateIn(viewModelScope, SharingStarted.WhileSubscribed(5_000), AccountState.Loading)

    fun signOut() {
        viewModelScope.launch { authRepository.signOut() }
    }

    private val _remindersOn = MutableStateFlow(appPermissions.canDeliverReminders)

    /** US-314: true when every permission a proximity reminder needs is granted. */
    val remindersOn: StateFlow<Boolean> = _remindersOn.asStateFlow()

    data class SecurityState(
        /** False hides the toggle entirely — no usable hardware or screen lock. */
        val isBiometricSupported: Boolean = false,
        /** False means the user must enrol a credential in system settings first. */
        val isBiometricEnrolled: Boolean = false,
        val isBiometricEnabled: Boolean = false,
    )

    private val _securityState = MutableStateFlow(readSecurityState())
    val securityState: StateFlow<SecurityState> = _securityState.asStateFlow()

    fun setBiometricLockEnabled(enabled: Boolean) {
        biometricLockService.isEnabled = enabled
        _securityState.value = readSecurityState()
    }

    /** Re-reads what system settings can change while the app is backgrounded. */
    fun refresh() {
        _securityState.value = readSecurityState()
        _remindersOn.value = appPermissions.canDeliverReminders
    }

    private fun readSecurityState(): SecurityState {
        val context = getApplication<Application>()
        val capability = biometricLockService.capability(context)
        return SecurityState(
            isBiometricSupported = capability != BiometricLockService.Capability.UNAVAILABLE,
            isBiometricEnrolled = capability == BiometricLockService.Capability.AVAILABLE,
            isBiometricEnabled = biometricLockService.isEnabled,
        )
    }
}
