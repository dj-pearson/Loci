package app.lociate.android.ui

import android.content.Context
import android.content.Intent
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import app.lociate.android.data.remote.api.AuthFailure
import app.lociate.android.data.remote.api.AuthRepository
import app.lociate.android.data.remote.api.EmailLinkResult
import app.lociate.android.data.repository.EntitlementRepository
import app.lociate.android.service.GeofenceRegistrationWorker
import app.lociate.android.service.SyncScheduler
import app.lociate.android.ui.navigation.Screen
import app.lociate.android.util.AppPermissions
import app.lociate.android.util.DeepLinkValidator
import app.lociate.android.util.SecurePreferences
import dagger.hilt.android.lifecycle.HiltViewModel
import dagger.hilt.android.qualifiers.ApplicationContext
import javax.inject.Inject
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch

/** Decides what a launch opens on, and handles what the launching intent asked for. */
@HiltViewModel
class LaunchViewModel @Inject constructor(
    private val securePreferences: SecurePreferences,
    private val authRepository: AuthRepository,
    private val appPermissions: AppPermissions,
    private val entitlements: EntitlementRepository,
    private val syncScheduler: SyncScheduler,
    @ApplicationContext private val appContext: Context
) : ViewModel() {

    /**
     * US-315: read once, before the first frame, so the map never flashes on a fresh
     * install, and held for the activity's life so finishing onboarding cannot rebuild
     * the nav graph underneath the user.
     */
    val startRoute: String = startRouteFor(
        onboardingCompleted = securePreferences.getBoolean(
            SecurePreferences.KEY_ONBOARDING_COMPLETED
        )
    )

    private val _emailLinkResult = MutableStateFlow<EmailLinkResult?>(null)
    val emailLinkResult: StateFlow<EmailLinkResult?> = _emailLinkResult.asStateFlow()

    fun completeOnboarding() {
        securePreferences.putBoolean(SecurePreferences.KEY_ONBOARDING_COMPLETED, true)
    }

    fun onLocationGranted() {
        GeofenceRegistrationWorker.enqueue(appContext)
    }

    /** Offers reminder setup once, after the first note, when it finally makes sense. */
    fun shouldOfferReminders(): Boolean {
        if (appPermissions.canDeliverReminders) return false
        if (securePreferences.getBoolean(SecurePreferences.KEY_REMINDERS_OFFERED)) return false
        securePreferences.putBoolean(SecurePreferences.KEY_REMINDERS_OFFERED, true)
        return true
    }

    private val _destination = MutableStateFlow<DeepLinkValidator.Destination?>(null)

    /**
     * US-322: where the last tapped notification, widget row or link leads. It waits here
     * until the nav graph is on screen, which it isn't while the app is locked.
     */
    val destination: StateFlow<DeepLinkValidator.Destination?> = _destination.asStateFlow()

    fun onDestinationHandled() {
        _destination.value = null
    }

    /**
     * US-323: set across a configuration change, which stops and starts the activity
     * without the user having gone anywhere.
     */
    var isRecreating = false

    fun handleIntent(intent: Intent) {
        when (val callback = DeepLinkValidator.parseAuthCallback(intent.data)) {
            null -> DeepLinkValidator.resolve(intent)?.let { _destination.value = it }
            DeepLinkValidator.AuthCallback.Failed ->
                _emailLinkResult.value = EmailLinkResult.Failed(AuthFailure.LINK_INVALID)
            is DeepLinkValidator.AuthCallback.Code -> viewModelScope.launch {
                _emailLinkResult.value = authRepository.completeEmailLink(callback.value)
            }
        }
    }

    fun onEmailLinkHandled() {
        _emailLinkResult.value = null
    }

    /** Keeps the idle clock running, or ends a session left unused for too long. */
    fun onForeground() {
        viewModelScope.launch { authRepository.onForeground() }
        // A plan can end or start while the app is away, and a failed lookup needs a retry.
        viewModelScope.launch { entitlements.refresh() }
        syncScheduler.requestSync()
    }

    companion object {
        internal fun startRouteFor(onboardingCompleted: Boolean): String =
            if (onboardingCompleted) Screen.Map.route else Screen.Onboarding.route
    }
}
