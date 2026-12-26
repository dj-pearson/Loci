package app.lociate.android.data.remote

import app.lociate.android.util.SecurePreferences
import io.github.jan.supabase.auth.CodeVerifierCache
import io.github.jan.supabase.auth.SessionManager
import io.github.jan.supabase.auth.user.UserSession
import kotlinx.serialization.SerializationException
import kotlinx.serialization.json.Json
import timber.log.Timber

/**
 * Keeps the Supabase session in [SecurePreferences] (US-313).
 *
 * The SDK's default writes access and refresh tokens to ordinary SharedPreferences.
 */
class SecureSessionManager(private val securePreferences: SecurePreferences) : SessionManager {

    private val json = Json {
        ignoreUnknownKeys = true
        encodeDefaults = true
    }

    override suspend fun saveSession(session: UserSession) {
        securePreferences.putString(
            SecurePreferences.KEY_SESSION,
            json.encodeToString(UserSession.serializer(), session)
        )
    }

    override suspend fun loadSession(): UserSession? {
        val stored = securePreferences.getString(SecurePreferences.KEY_SESSION) ?: return null
        return try {
            json.decodeFromString(UserSession.serializer(), stored)
        } catch (e: SerializationException) {
            // The exception text can quote the stored tokens, so only its type is logged.
            Timber.w("Discarding an unreadable stored session (${e.javaClass.simpleName})")
            deleteSession()
            null
        }
    }

    override suspend fun deleteSession() {
        securePreferences.remove(SecurePreferences.KEY_SESSION)
    }
}

/** Keeps the PKCE verifier with the session, for the same reason. */
class SecureCodeVerifierCache(
    private val securePreferences: SecurePreferences
) : CodeVerifierCache {

    override suspend fun saveCodeVerifier(codeVerifier: String) {
        securePreferences.putString(SecurePreferences.KEY_CODE_VERIFIER, codeVerifier)
    }

    override suspend fun loadCodeVerifier(): String? =
        securePreferences.getString(SecurePreferences.KEY_CODE_VERIFIER)

    override suspend fun deleteCodeVerifier() {
        securePreferences.remove(SecurePreferences.KEY_CODE_VERIFIER)
    }
}
