package app.lociate.android.data.repository

import app.lociate.android.data.remote.api.ApiException
import app.lociate.android.data.remote.api.AuthRepository
import app.lociate.android.data.remote.api.EdgeApi
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.withContext

/** Deletes the account and everything that belongs to it (US-240, US-330). */
@Singleton
class AccountRepository @Inject constructor(
    private val edgeApi: EdgeApi,
    private val authRepository: AuthRepository,
    private val eraser: LocalDataEraser
) {
    /**
     * Nothing here is touched until the server has confirmed.
     *
     * @throws ApiException with [REAUTH_REQUIRED] as its code when the last sign-in is too
     *   long ago. Every failure can be repeated.
     */
    suspend fun deleteAccount() {
        edgeApi.post("api/account/delete")
        withContext(NonCancellable) {
            authRepository.onAccountDeleted()
            eraser.erase()
        }
    }

    companion object {
        const val REAUTH_REQUIRED = "reauth_required"
    }
}
