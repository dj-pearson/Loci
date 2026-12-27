package app.lociate.android.data.remote.api

import app.lociate.android.data.remote.SecureSessionManager
import app.lociate.android.data.remote.SupabaseClientProvider
import app.lociate.android.util.AppConstants
import io.github.jan.supabase.auth.auth
import io.github.jan.supabase.auth.providers.builtin.Email
import io.github.jan.supabase.auth.status.SessionStatus
import io.github.jan.supabase.auth.user.UserInfo
import io.github.jan.supabase.exceptions.RestException
import java.io.IOException
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.filterIsInstance
import kotlinx.coroutines.flow.map
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import timber.log.Timber

/** Why an auth request failed, in terms the UI and the lockout counter can act on. */
enum class AuthFailure {
    INVALID_CREDENTIALS,
    EMAIL_NOT_CONFIRMED,
    LOCKED_OUT,
    NETWORK,
    RATE_LIMITED,
    WEAK_PASSWORD,
    SAME_PASSWORD,
    SIGN_UP_DISABLED,

    /** Never shown as such: it would tell anyone who asks which addresses have accounts. */
    ACCOUNT_EXISTS,

    /** The e-mail link was already used, has expired, or was requested on another device. */
    LINK_INVALID,

    /** The account is gone or the session was revoked. */
    SESSION_INVALID,
    SERVER;

    companion object {
        /** Maps a GoTrue error to a failure. Older servers send no code, hence the status. */
        fun from(errorCode: String?, statusCode: Int): AuthFailure = when (errorCode) {
            "invalid_credentials", "invalid_grant" -> INVALID_CREDENTIALS
            "email_not_confirmed", "provider_email_needs_verification" -> EMAIL_NOT_CONFIRMED
            "weak_password" -> WEAK_PASSWORD
            "same_password" -> SAME_PASSWORD
            "user_already_exists", "email_exists" -> ACCOUNT_EXISTS
            "signup_disabled", "email_provider_disabled" -> SIGN_UP_DISABLED
            "over_request_rate_limit", "over_email_send_rate_limit" -> RATE_LIMITED
            "otp_expired", "flow_state_expired", "flow_state_not_found", "bad_code_verifier" ->
                LINK_INVALID
            "user_not_found", "user_banned", "session_not_found", "session_expired",
            "refresh_token_not_found", "refresh_token_already_used" -> SESSION_INVALID
            else -> if (statusCode == 429) RATE_LIMITED else SERVER
        }
    }
}

/** Carries no message or cause: the SDK's exception text includes request headers. */
class AuthException(val failure: AuthFailure) : Exception(failure.name)

data class AuthUser(val id: String, val email: String)

/** What [AuthRepository] needs from Supabase Auth, so the rules around it are testable. */
interface AuthGateway {
    /** Suspends until the SDK has read the stored session. */
    suspend fun awaitInitialization()

    /** The user of the live session, or of the stored one while it cannot be refreshed. */
    suspend fun sessionUser(): AuthUser?

    /** Emits when the SDK drops the session, whether we asked for it or the server did. */
    val sessionCleared: Flow<Unit>

    suspend fun signIn(email: String, password: String): AuthUser

    /** Returns null when the account needs its e-mail confirmed before a session exists. */
    suspend fun signUp(email: String, password: String, fullName: String): AuthUser?
    suspend fun sendPasswordReset(email: String)
    suspend fun exchangeCode(code: String): AuthUser
    suspend fun updatePassword(password: String)

    /** Re-reads the user from the server. */
    suspend fun refreshUser()

    /** Revokes the session on the server when it can, and always clears it locally. */
    suspend fun signOut()
}

@Singleton
class SupabaseAuthGateway @Inject constructor(
    private val supabaseProvider: SupabaseClientProvider,
    private val sessionManager: SecureSessionManager
) : AuthGateway {

    private val auth get() = supabaseProvider.client.auth

    override suspend fun awaitInitialization() = auth.awaitInitialization()

    // Offline with an expired access token the SDK reports a refresh failure and no
    // current session, although the stored one is still good.
    override suspend fun sessionUser(): AuthUser? =
        (auth.currentSessionOrNull() ?: sessionManager.loadSession())?.user?.toAuthUser()

    override val sessionCleared: Flow<Unit>
        get() = auth.sessionStatus.filterIsInstance<SessionStatus.NotAuthenticated>().map { }

    override suspend fun signIn(email: String, password: String): AuthUser = translate {
        auth.signInWith(Email) {
            this.email = email
            this.password = password
        }
        sessionUser() ?: throw AuthException(AuthFailure.SERVER)
    }

    override suspend fun signUp(email: String, password: String, fullName: String): AuthUser? =
        translate {
            // Returns the new user when a confirmation e-mail is on its way, and null
            // when the server signed the account straight in.
            val awaitingConfirmation = auth.signUpWith(
                Email,
                redirectUrl = AppConstants.AUTH_CALLBACK_URL
            ) {
                this.email = email
                this.password = password
                data = signUpMetadata(fullName)
            }
            if (awaitingConfirmation != null) null else sessionUser()
        }

    override suspend fun sendPasswordReset(email: String) = translate {
        auth.resetPasswordForEmail(email, redirectUrl = AppConstants.AUTH_CALLBACK_URL)
    }

    override suspend fun exchangeCode(code: String): AuthUser = translate {
        auth.exchangeCodeForSession(code).user?.toAuthUser()
            ?: throw AuthException(AuthFailure.SERVER)
    }

    override suspend fun updatePassword(password: String) {
        translate { auth.updateUser { this.password = password } }
    }

    override suspend fun refreshUser() {
        translate { auth.retrieveUserForCurrentSession(updateSession = true) }
    }

    override suspend fun signOut() {
        try {
            translate { auth.signOut() }
        } catch (e: AuthException) {
            // The SDK keeps the session when the request itself fails.
            auth.clearSession()
        }
    }

    private fun UserInfo.toAuthUser() = AuthUser(id = id, email = email.orEmpty())

    private suspend fun <T> translate(block: suspend () -> T): T = try {
        block()
    } catch (e: CancellationException) {
        throw e
    } catch (e: AuthException) {
        throw e
    } catch (e: RestException) {
        throw AuthException(AuthFailure.from(e.error, e.statusCode))
    } catch (e: IOException) {
        throw AuthException(AuthFailure.NETWORK)
    } catch (e: IllegalStateException) {
        // "No session found": the call needed one and there is none.
        throw AuthException(AuthFailure.SESSION_INVALID)
    } catch (e: Exception) {
        // Not a GoTrue answer: a captive portal or a proxy error page, for example.
        Timber.w("Unreadable auth response (${e.javaClass.simpleName})")
        throw AuthException(AuthFailure.SERVER)
    }

    companion object {
        /** `handle_new_user` reads `full_name`; `display_name` alone left the e-mail as the name. */
        internal fun signUpMetadata(fullName: String) = buildJsonObject {
            put("full_name", fullName)
        }
    }
}
