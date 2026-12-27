package app.lociate.android.service

import android.content.Context
import app.lociate.android.data.remote.api.ApiException
import app.lociate.android.data.remote.api.ApiFailure
import app.lociate.android.data.remote.api.ProfileRemote
import app.lociate.android.data.remote.api.RemoteSession
import app.lociate.android.util.SecurePreferences
import dagger.hilt.android.qualifiers.ApplicationContext
import java.io.IOException
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import timber.log.Timber

/**
 * Sends the pushes of the account that is signed in on this phone here (US-197, US-331).
 * The account's other phones are registered on their own and stay so.
 *
 * [reconcile] can be repeated at any time. [PushTokenWorker] runs it once there is a
 * connection.
 */
@Singleton
class PushRegistrationService @Inject constructor(
    @ApplicationContext private val context: Context,
    private val tokens: PushTokens,
    private val profiles: ProfileRemote,
    private val session: RemoteSession,
    private val securePreferences: SecurePreferences
) {
    private val mutex = Mutex()

    /** `<auth id> <token>`. Not stored: the server may have dropped it since the last start. */
    private var registered: String? = null

    /** At app start, after a sign-in, and when Firebase has replaced the token. */
    fun requestReconcile() {
        if (tokens.isAvailable) PushTokenWorker.enqueue(context)
    }

    /** @throws IOException or [ApiException] when it has to be repeated. */
    suspend fun reconcile() = mutex.withLock {
        if (!tokens.isAvailable) return@withLock

        // Before the next account gets a token: the last one may still be sent to this one.
        if (securePreferences.getBoolean(KEY_IS_TOKEN_STALE)) {
            tokens.delete()
            securePreferences.remove(KEY_IS_TOKEN_STALE)
        }

        val authId = session.authId() ?: return@withLock
        val token = tokens.current()
        if (registered == "$authId $token") return@withLock
        profiles.registerPushToken(token)
        registered = "$authId $token"
    }

    /**
     * Call while there is still a session: afterwards nobody may take the phone off the account.
     *
     * When that fails, the account would go on sending its household's notes to a phone it
     * has left, so the token itself is deleted as soon as there is a connection.
     */
    suspend fun onSignOut() = mutex.withLock {
        if (!tokens.isAvailable) return@withLock
        val isCleared = try {
            val hasSession = session.authId() != null
            if (hasSession) profiles.unregisterPushToken(tokens.current())
            hasSession
        } catch (e: IOException) {
            Timber.w("Push token not known: ${e.message}")
            false
        } catch (e: ApiException) {
            Timber.w("Push token not cleared: ${e.message}")
            false
        }
        registered = null
        if (!isCleared) {
            securePreferences.putBoolean(KEY_IS_TOKEN_STALE, true)
            PushTokenWorker.enqueue(context)
        }
    }

    companion object {
        /** Survives a restart: the sign-out may have been offline. */
        const val KEY_IS_TOKEN_STALE = "push_token_stale"

        fun isWorthRepeating(e: ApiException) = e.failure != ApiFailure.SESSION_ENDED
    }
}
