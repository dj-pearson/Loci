package app.lociate.android.service

import androidx.fragment.app.FragmentActivity
import app.lociate.android.util.SecurePreferences
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/**
 * Biometric app lock (US-212, US-323).
 *
 * The timing rules live in [BiometricLockState] and the system prompt in
 * [BiometricAuthenticator]; this class holds the state between them.
 */
@Singleton
class BiometricLockService @Inject constructor(
    private val securePreferences: SecurePreferences,
    private val securityAuditLogger: SecurityAuditLogger,
    private val authenticator: BiometricAuthenticator
) {
    private val _isLocked = MutableStateFlow(false)
    val isLocked: StateFlow<Boolean> = _isLocked.asStateFlow()

    private val _isEnabled = MutableStateFlow(
        securePreferences.getBoolean(SecurePreferences.KEY_BIOMETRIC_ENABLED)
    )

    /** Changed only through [setEnabled]. */
    val isEnabled: StateFlow<Boolean> = _isEnabled.asStateFlow()

    /** Never persisted: a stored timestamp would survive a reboot and extend the grace period. */
    private var lastAuthenticatedAtMs: Long? = null

    /** Can change whenever the app is in the background, so ask again on every resume. */
    fun canAuthenticate(): Boolean = authenticator.canAuthenticate()

    /**
     * Turns the lock on or off once the user has proved they can open it.
     *
     * Turning it on without a credential would lock the owner out. Turning it off without
     * asking would let anyone holding an unlocked phone remove it.
     *
     * @return whether the setting changed.
     */
    suspend fun setEnabled(activity: FragmentActivity, enabled: Boolean): Boolean {
        if (enabled == _isEnabled.value) return false
        if (!canAuthenticate() || !authenticate(activity)) return false

        securePreferences.putBoolean(SecurePreferences.KEY_BIOMETRIC_ENABLED, enabled)
        _isEnabled.value = enabled
        if (!enabled) lastAuthenticatedAtMs = null
        return true
    }

    /** Shows the system prompt. A failed or cancelled attempt is false, not an exception. */
    suspend fun authenticate(activity: FragmentActivity): Boolean {
        val unlocked = authenticator.prompt(activity)
        if (unlocked) {
            lastAuthenticatedAtMs = System.currentTimeMillis()
            _isLocked.value = false
        }
        securityAuditLogger.log(
            if (unlocked) {
                SecurityAuditEvent.BIOMETRIC_UNLOCK
            } else {
                SecurityAuditEvent.BIOMETRIC_FAILURE
            }
        )
        return unlocked
    }

    /** Called when the app returns to the foreground. */
    fun lockIfNeeded(nowMs: Long = System.currentTimeMillis()) {
        _isLocked.value = BiometricLockState.shouldLockOnForeground(
            enabled = _isEnabled.value,
            lastAuthenticatedAtMs = lastAuthenticatedAtMs,
            nowMs = nowMs
        )
    }

    /**
     * Called when the app goes to the background.
     *
     * Locks at once and discards the grace period, as iOS does since US-175. Otherwise
     * anyone who picks up a briefly unlocked phone could reopen the app.
     */
    fun recordBackgroundTransition() {
        if (!BiometricLockState.shouldInvalidateOnBackground(_isEnabled.value)) return
        lastAuthenticatedAtMs = null
        _isLocked.value = true
    }
}
