package app.lociate.android.data.remote.api

import app.lociate.android.di.ApplicationScope
import app.lociate.android.service.PushRegistrationService
import app.lociate.android.service.SecurityAuditEvent
import app.lociate.android.service.SecurityAuditLogger
import app.lociate.android.util.AppConstants
import app.lociate.android.util.InputSanitizer
import app.lociate.android.util.LoginAttemptTracker
import app.lociate.android.util.SecurePreferences
import java.util.concurrent.TimeUnit
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.getAndUpdate
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import timber.log.Timber

sealed class AuthState {
    /** The stored session has not been read yet. */
    data object Loading : AuthState()
    data object Unauthenticated : AuthState()
    data class Authenticated(val userId: String, val email: String) : AuthState()
}

sealed interface AuthResult {
    data object Success : AuthResult

    /**
     * No session yet: a confirmation e-mail is on its way. Also returned when the address
     * already has an account, so the form does not reveal who is registered.
     */
    data object ConfirmationRequired : AuthResult
    data class Failure(val reason: AuthFailure, val retryAfterMinutes: Int = 0) : AuthResult
}

/** What a tapped e-mail link turned out to be for. */
enum class EmailLink { SIGN_UP, PASSWORD_RESET }

sealed interface EmailLinkResult {
    data class Completed(val link: EmailLink) : EmailLinkResult
    data class Failed(val reason: AuthFailure) : EmailLinkResult
}

/**
 * Account state and the rules around it (US-312).
 *
 * The app works signed out, so nothing here ever blocks a screen, and being offline is
 * never treated as being signed out.
 */
@Singleton
class AuthRepository @Inject constructor(
    private val gateway: AuthGateway,
    private val profileRepository: ProfileRepository,
    private val securePreferences: SecurePreferences,
    private val loginAttemptTracker: LoginAttemptTracker,
    private val pushRegistrationService: PushRegistrationService,
    // US-216: audit trail parity with iOS (US-149).
    private val securityAuditLogger: SecurityAuditLogger,
    @ApplicationScope private val applicationScope: CoroutineScope
) {
    private val _authState = MutableStateFlow<AuthState>(AuthState.Loading)
    val authState: StateFlow<AuthState> = _authState.asStateFlow()

    suspend fun signIn(email: String, password: String): AuthResult {
        val sanitizedEmail = InputSanitizer.sanitizeEmail(email)

        val lockout = loginAttemptTracker.checkLockout(sanitizedEmail)
        if (lockout.isLockedOut) {
            return AuthResult.Failure(
                AuthFailure.LOCKED_OUT,
                retryAfterMinutes = ((lockout.remainingSeconds + 59) / 60).toInt()
            )
        }

        val user = try {
            gateway.signIn(sanitizedEmail, password)
        } catch (e: AuthException) {
            // Only a wrong password counts. Being offline used to count too, which
            // locked people out of their own account for losing signal.
            if (e.failure == AuthFailure.INVALID_CREDENTIALS) {
                loginAttemptTracker.recordFailure(sanitizedEmail)
                securityAuditLogger.log(SecurityAuditEvent.SIGN_IN_FAILURE, sanitizedEmail)
            }
            Timber.w("Sign in failed: ${e.failure}")
            return AuthResult.Failure(e.failure)
        }

        loginAttemptTracker.recordSuccess(sanitizedEmail)
        onSessionStarted(user, SecurityAuditEvent.SIGN_IN_SUCCESS)
        return AuthResult.Success
    }

    suspend fun signUp(email: String, password: String, displayName: String): AuthResult {
        val sanitizedEmail = InputSanitizer.sanitizeEmail(email)
        val name = InputSanitizer.sanitizeDisplayName(displayName)

        val user = try {
            rememberPendingLink(EmailLink.SIGN_UP)
            gateway.signUp(sanitizedEmail, password, name)
        } catch (e: AuthException) {
            Timber.w("Sign up failed: ${e.failure}")
            if (e.failure == AuthFailure.ACCOUNT_EXISTS) return AuthResult.ConfirmationRequired
            return AuthResult.Failure(e.failure)
        }

        if (user == null) {
            securityAuditLogger.log(SecurityAuditEvent.SIGN_UP, sanitizedEmail)
            return AuthResult.ConfirmationRequired
        }
        onSessionStarted(user, SecurityAuditEvent.SIGN_UP)
        return AuthResult.Success
    }

    /** Succeeds whether or not the address has an account; the UI words it that way. */
    suspend fun requestPasswordReset(email: String): AuthResult {
        val sanitizedEmail = InputSanitizer.sanitizeEmail(email)
        return try {
            rememberPendingLink(EmailLink.PASSWORD_RESET)
            gateway.sendPasswordReset(sanitizedEmail)
            securityAuditLogger.log(SecurityAuditEvent.PASSWORD_RESET_REQUEST, sanitizedEmail)
            AuthResult.Success
        } catch (e: AuthException) {
            Timber.w("Password reset request failed: ${e.failure}")
            AuthResult.Failure(e.failure)
        }
    }

    /** Finishes a confirmation or reset link the user opened from their e-mail. */
    suspend fun completeEmailLink(code: String): EmailLinkResult {
        // The verifier and this marker are written by the same request, so a code that
        // exchanges successfully always belongs to the link remembered here.
        val link = securePreferences.getString(SecurePreferences.KEY_PENDING_EMAIL_LINK)
            ?.let { name -> EmailLink.entries.find { it.name == name } }
            ?: return EmailLinkResult.Failed(AuthFailure.LINK_INVALID)

        val user = try {
            gateway.exchangeCode(code)
        } catch (e: AuthException) {
            // A rejected code is a used or expired link, whatever the server called it.
            val reason = when (e.failure) {
                AuthFailure.NETWORK, AuthFailure.RATE_LIMITED -> e.failure
                else -> AuthFailure.LINK_INVALID
            }
            return EmailLinkResult.Failed(reason)
        }

        securePreferences.remove(SecurePreferences.KEY_PENDING_EMAIL_LINK)
        // Proving control of the mailbox clears a lockout earned by forgetting the password.
        loginAttemptTracker.recordSuccess(user.email)
        onSessionStarted(user, SecurityAuditEvent.SIGN_IN_SUCCESS)
        return EmailLinkResult.Completed(link)
    }

    suspend fun updatePassword(password: String): AuthResult = try {
        gateway.updatePassword(password)
        AuthResult.Success
    } catch (e: AuthException) {
        Timber.w("Password update failed: ${e.failure}")
        AuthResult.Failure(e.failure)
    }

    /** Signs out of this account. Local notes stay on the device. */
    suspend fun signOut() = withContext(NonCancellable) {
        securityAuditLogger.log(SecurityAuditEvent.SIGN_OUT, _authState.value.email())
        endSession()
    }

    /**
     * Restores the stored session on cold start, then watches for the server ending it.
     * Never returns; run it in the application scope.
     */
    suspend fun restoreAndObserveSession() {
        restoreSession()
        gateway.sessionCleared.collect {
            // Our own sign-out has already left the Authenticated state by now, so this
            // is a revoked or expired refresh token.
            val state = _authState.value
            if (state is AuthState.Authenticated && gateway.sessionUser() == null) expireSession()
        }
    }

    internal suspend fun restoreSession() {
        gateway.awaitInitialization()
        // A sign-in can finish first when the user is quick.
        if (_authState.value !is AuthState.Loading) return

        val user = gateway.sessionUser()
        if (user == null) {
            val hadSession = securePreferences.getString(SecurePreferences.KEY_USER_ID) != null
            if (hadSession) expireSession() else _authState.value = AuthState.Unauthenticated
            return
        }
        if (isIdleTooLong()) {
            expireSession()
            return
        }

        // Trust the stored session. The server gets its say when it can be reached.
        _authState.value = AuthState.Authenticated(user.id, user.email)
        securePreferences.putString(SecurePreferences.KEY_USER_ID, user.id)
        applicationScope.launch {
            try {
                gateway.refreshUser()
            } catch (e: AuthException) {
                Timber.d("Could not refresh the user: ${e.failure}")
                if (e.failure == AuthFailure.SESSION_INVALID && gateway.sessionUser() == null) {
                    expireSession()
                    return@launch
                }
            }
            profileRepository.refresh(user.id)
        }
    }

    /**
     * Call when the app comes to the foreground. Ends a session nobody has used for
     * [AppConstants.SESSION_EXPIRY_DAYS] days, otherwise restarts that clock.
     */
    suspend fun onForeground() {
        val state = authState.first { it !is AuthState.Loading }
        if (state !is AuthState.Authenticated) return
        if (isIdleTooLong()) expireSession() else recordActivity()
    }

    private fun recordActivity() {
        val now = System.currentTimeMillis()
        val last = securePreferences.getLong(SecurePreferences.KEY_LAST_ACTIVITY, 0)
        val throttle =
            TimeUnit.MINUTES.toMillis(AppConstants.SESSION_ACTIVITY_THROTTLE_MINUTES.toLong())
        if (now - last !in 0 until throttle) {
            securePreferences.putLong(SecurePreferences.KEY_LAST_ACTIVITY, now)
        }
    }

    /** A missing timestamp means "never recorded", not "idle since 1970". */
    private fun isIdleTooLong(): Boolean {
        val last = securePreferences.getLong(SecurePreferences.KEY_LAST_ACTIVITY, 0)
        if (last == 0L) return false
        val limit = TimeUnit.DAYS.toMillis(AppConstants.SESSION_EXPIRY_DAYS.toLong())
        return System.currentTimeMillis() - last > limit
    }

    private suspend fun onSessionStarted(user: AuthUser, event: SecurityAuditEvent) =
        // The server side is done, so leaving the screen must not leave this half finished.
        withContext(NonCancellable) {
            securePreferences.putString(SecurePreferences.KEY_USER_ID, user.id)
            securePreferences.putLong(
                SecurePreferences.KEY_LAST_ACTIVITY,
                System.currentTimeMillis()
            )
            _authState.value = AuthState.Authenticated(user.id, user.email)
            securityAuditLogger.log(event, user.email)

            applicationScope.launch {
                profileRepository.refresh(user.id)
            }
            // US-331: this phone's push messages belong to this account from now on.
            pushRegistrationService.requestReconcile()
        }

    private suspend fun expireSession() = withContext(NonCancellable) {
        // Several checks can notice the same lost session; only the first one acts.
        val previous = _authState.getAndUpdate { AuthState.Unauthenticated }
        if (previous is AuthState.Unauthenticated) return@withContext

        securityAuditLogger.log(SecurityAuditEvent.SESSION_EXPIRED, previous.email())
        endSession()
    }

    private suspend fun endSession() {
        // First, so the sessionCleared that follows is recognised as our own.
        _authState.value = AuthState.Unauthenticated

        // US-197: clear the FCM token *before* dropping the session — afterwards
        // there is no authenticated row to update, and a stale token keeps
        // delivering the previous account's notifications to this device.
        pushRegistrationService.onSignOut()
        forgetSession()
    }

    private suspend fun forgetSession() {
        gateway.signOut()

        securePreferences.remove(SecurePreferences.KEY_USER_ID)
        securePreferences.remove(SecurePreferences.KEY_LAST_ACTIVITY)
        securePreferences.remove(SecurePreferences.KEY_PENDING_EMAIL_LINK)
        profileRepository.clear()
    }

    /** The server has deleted the account, so there is no push token left to clear there. */
    internal suspend fun onAccountDeleted() = withContext(NonCancellable) {
        // First, so the sessionCleared that follows is recognised as our own.
        _authState.value = AuthState.Unauthenticated
        forgetSession()
    }

    private fun AuthState.email(): String? =
        (this as? AuthState.Authenticated)?.email?.takeIf { it.isNotEmpty() }

    private fun rememberPendingLink(link: EmailLink) {
        securePreferences.putString(SecurePreferences.KEY_PENDING_EMAIL_LINK, link.name)
    }
}
