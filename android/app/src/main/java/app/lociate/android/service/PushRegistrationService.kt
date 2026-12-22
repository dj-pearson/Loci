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
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import timber.log.Timber

/**
 * Keeps `users.fcm_token` on the account that is signed in on this phone (US-197, US-331).
 *
 * [reconcile] compares what the server should have with what it was last told, so it can be
 * repeated at any time. [PushTokenWorker] runs it once there is a connection.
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
        if (securePreferences.getString(KEY_REGISTERED) == "$authId $token") return@withLock
        write(authId, token)
        securePreferences.putString(KEY_REGISTERED, "$authId $token")
    }

    /**
     * Call while there is still a session: afterwards nobody may clear the column.
     *
     * When that fails, the account would go on sending its household's notes to a phone it
     * has left, so the token itself is deleted as soon as there is a connection.
     */
    suspend fun onSignOut() = mutex.withLock {
        if (!tokens.isAvailable) return@withLock
        val isCleared = try {
            val authId = session.authId()
            if (authId != null) write(authId, token = null)
            authId != null
        } catch (e: ApiException) {
            Timber.w("Push token not cleared: ${e.message}")
            false
        }
        securePreferences.remove(KEY_REGISTERED)
        if (!isCleared) {
            securePreferences.putBoolean(KEY_IS_TOKEN_STALE, true)
            PushTokenWorker.enqueue(context)
        }
    }

    private suspend fun write(authId: String, token: String?) = profiles.update(
        authId,
        JsonObject(mapOf("fcm_token" to (token?.let(::JsonPrimitive) ?: JsonNull)))
    )

    companion object {
        /** `<auth id> <token>`, as last written to the server. */
        const val KEY_REGISTERED = "push_registered"

        /** Survives a restart: the sign-out may have been offline. */
        const val KEY_IS_TOKEN_STALE = "push_token_stale"

        fun isWorthRepeating(e: ApiException) = e.failure != ApiFailure.SESSION_ENDED
    }
}
