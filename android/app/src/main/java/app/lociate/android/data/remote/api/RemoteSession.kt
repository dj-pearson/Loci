package app.lociate.android.data.remote.api

import app.lociate.android.data.remote.SupabaseClientProvider
import io.github.jan.supabase.auth.Auth
import io.github.jan.supabase.auth.auth
import io.github.jan.supabase.auth.status.SessionStatus
import io.github.jan.supabase.exceptions.RestException
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withTimeoutOrNull

/**
 * A usable access token for work that may run while the app is closed.
 *
 * The SDK drops its session when the app goes to the background and reads it back when the
 * app returns. A background job in between would send its requests signed out, and row
 * level security answers those with nothing rather than with an error.
 */
@Singleton
class RemoteSession @Inject constructor(private val supabaseProvider: SupabaseClientProvider) {

    private val mutex = Mutex()

    /**
     * @return the auth id of the signed-in user, or null when nobody is signed in.
     * @throws ApiException when there is a session that cannot be renewed right now.
     */
    suspend fun authId(): String? = mutex.withLock {
        val auth = supabaseProvider.client.auth
        if (auth.currentSessionOrNull() == null && !restore(auth)) return@withLock null

        val session = auth.currentSessionOrNull() ?: throw ApiException(ApiFailure.OFFLINE)
        val expiresAt = session.expiresAt.toEpochMilliseconds()
        if (expiresAt <= System.currentTimeMillis() + EXPIRY_MARGIN_MS) renew(auth)
        auth.currentSessionOrNull()?.user?.id
    }

    /** @return false when there is no stored session. */
    private suspend fun restore(auth: Auth): Boolean {
        withTimeoutOrNull(INITIALIZATION_WAIT_MS) { auth.awaitInitialization() }
        return when (auth.sessionStatus.value) {
            is SessionStatus.Authenticated -> true
            is SessionStatus.NotAuthenticated -> false
            // The SDK is already repeating the renewal. A second one would use the same
            // single-use refresh token.
            is SessionStatus.RefreshFailure -> throw ApiException(ApiFailure.OFFLINE)
            // Nothing is loading it: the app is in the background.
            SessionStatus.Initializing -> auth.loadFromStorage(autoRefresh = false)
        }
    }

    private suspend fun renew(auth: Auth) = apiCall {
        try {
            auth.refreshCurrentSession()
        } catch (e: RestException) {
            if (!isRefusal(e.statusCode)) throw e
            // The refresh token was used, revoked or has expired. AuthRepository notices
            // the missing session and signs the user out properly.
            auth.clearSession()
            throw ApiException(ApiFailure.SESSION_ENDED)
        }
    }

    internal companion object {
        private const val INITIALIZATION_WAIT_MS = 3_000L
        private const val EXPIRY_MARGIN_MS = 60_000L

        /** A server that is busy or broken says nothing about the session. */
        fun isRefusal(status: Int) = status in 400..499 && status != 408 && status != 429
    }
}
