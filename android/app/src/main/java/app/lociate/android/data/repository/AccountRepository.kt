package app.lociate.android.data.repository

import app.lociate.android.data.local.dao.LocusDao
import app.lociate.android.data.remote.api.ApiException
import app.lociate.android.data.remote.api.ApiFailure
import app.lociate.android.data.remote.api.AuthRepository
import app.lociate.android.data.remote.api.AuthState
import app.lociate.android.data.remote.api.EdgeApi
import app.lociate.android.data.remote.api.ProfileRepository
import app.lociate.android.util.CrashReporting
import app.lociate.android.util.SecurePreferences
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.SerializationException
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json

/** Deletes the account and everything that belongs to it (US-240, US-330). */
@Singleton
class AccountRepository @Inject constructor(
    private val edgeApi: EdgeApi,
    private val authRepository: AuthRepository,
    private val profiles: ProfileRepository,
    private val locusDao: LocusDao,
    private val remover: LocalNoteRemover,
    private val eraser: LocalDataEraser,
    private val securePreferences: SecurePreferences
) {
    /** An account the server has deleted and this phone has not finished forgetting. */
    @Serializable
    private data class PendingErasure(val authId: String, val userId: String?, val deletedAt: Long)

    private val erasures = Mutex()

    /** Whether notes that another account recorded here would outlast this one. */
    val keepsOtherNotes: Flow<Boolean> = locusDao.observeHasNotesOfOtherAccounts()

    /**
     * Nothing here is touched until the server has confirmed.
     *
     * @return false when the account is gone but this phone could not be cleared. The next
     *   start of the app does the rest.
     * @throws ApiException with [REAUTH_REQUIRED] as its code when the last sign-in is too
     *   long ago. Every failure can be repeated.
     */
    suspend fun deleteAccount(): Boolean {
        val authId = (authRepository.authState.value as? AuthState.Authenticated)?.userId
            ?: throw ApiException(ApiFailure.SESSION_ENDED)
        // Asked first: afterwards nobody can say which notes were theirs.
        val userId = profiles.userIdOf(authId)
        edgeApi.post("api/account/delete")
        return withContext(NonCancellable) {
            val pending = PendingErasure(authId, userId, System.currentTimeMillis())
            securePreferences.putStringNow(KEY_PENDING_ERASURE, Json.encodeToString(pending))
            finishErasure()
        }
    }

    /**
     * Clears this phone of an account that was deleted, if that is still to be done. Call it
     * at every start, before the session is read: the app may have been closed half way.
     *
     * @return false when something is left.
     */
    suspend fun finishErasure(): Boolean = erasures.withLock {
        val pending = pendingErasure() ?: return@withLock true
        try {
            withContext(NonCancellable) { erase(pending) }
            true
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            CrashReporting.captureException(e, mapOf("operation" to "erase_account"))
            false
        }
    }

    private suspend fun erase(pending: PendingErasure) {
        val signedIn = securePreferences.getString(SecurePreferences.KEY_USER_ID)
        if (signedIn == null || signedIn == pending.authId) {
            authRepository.onAccountDeleted()
            eraser.erase(pending.userId, pending.deletedAt)
        } else {
            // Somebody else has signed in since. Their session and settings are not ours to end.
            pending.userId?.let { remover.remove(locusDao.getOwnedBy(it)) }
        }
        securePreferences.remove(KEY_PENDING_ERASURE)
    }

    private fun pendingErasure(): PendingErasure? =
        securePreferences.getString(KEY_PENDING_ERASURE)?.let {
            try {
                Json.decodeFromString<PendingErasure>(it)
            } catch (e: SerializationException) {
                CrashReporting.captureException(e, mapOf("operation" to "read_pending_erasure"))
                null
            }
        }

    companion object {
        const val REAUTH_REQUIRED = "reauth_required"
        const val KEY_PENDING_ERASURE = "account_pending_erasure"
    }
}
