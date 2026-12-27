package app.lociate.android.ui.screen.data

import android.net.Uri
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import app.lociate.android.R
import app.lociate.android.data.remote.api.ApiException
import app.lociate.android.data.remote.api.ApiFailure
import app.lociate.android.data.remote.api.AuthRepository
import app.lociate.android.data.remote.api.AuthResult
import app.lociate.android.data.remote.api.AuthState
import app.lociate.android.data.remote.api.HouseholdRepository
import app.lociate.android.data.remote.api.ProfileRepository
import app.lociate.android.data.repository.AccountRepository
import app.lociate.android.data.repository.DataExporter
import app.lociate.android.data.repository.EntitlementRepository
import app.lociate.android.domain.model.SubscriptionTier
import app.lociate.android.ui.screen.auth.AuthMessage
import app.lociate.android.util.CrashReporting
import dagger.hilt.android.lifecycle.HiltViewModel
import java.io.IOException
import javax.inject.Inject
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import timber.log.Timber

data class DataUiState(
    /** Null when signed out: then there is no account to delete. */
    val email: String? = null,
    /** The household that would be deleted along with the account. */
    val ownedHousehold: String? = null,
    /** Notes another account recorded on this phone. They outlast this one. */
    val keepsOtherNotes: Boolean = false,
    val hasPlan: Boolean = false,
    val progress: DataProgress = DataProgress()
)

data class DataProgress(
    val isExporting: Boolean = false,
    val exportedNotes: Int? = null,
    val exportFailed: Boolean = false,
    val isDeleting: Boolean = false,
    /** The last sign-in is too long ago, so the server wants the password first. */
    val needsPassword: Boolean = false,
    val deleteError: AuthMessage? = null,
    val isDeleted: Boolean = false,
    /** The account is gone, but this phone could not be cleared of it yet. */
    val hasLeftovers: Boolean = false
)

/** Export and account deletion (US-240, US-330). */
@HiltViewModel
class DataViewModel @Inject constructor(
    private val exporter: DataExporter,
    private val accounts: AccountRepository,
    private val authRepository: AuthRepository,
    profileRepository: ProfileRepository,
    householdRepository: HouseholdRepository,
    entitlements: EntitlementRepository
) : ViewModel() {

    private val progress = MutableStateFlow(DataProgress())

    val uiState: StateFlow<DataUiState> = combine(
        authRepository.authState,
        profileRepository.profile,
        combine(householdRepository.household, accounts.keepsOtherNotes, ::Pair),
        entitlements.tier,
        progress
    ) { auth, profile, (household, keepsOtherNotes), tier, progress ->
        DataUiState(
            email = (auth as? AuthState.Authenticated)?.email,
            ownedHousehold = household?.takeIf { it.ownerId == profile?.id }?.name,
            keepsOtherNotes = keepsOtherNotes,
            hasPlan = tier != SubscriptionTier.FREE,
            progress = progress
        )
    }.stateIn(viewModelScope, SharingStarted.Eagerly, DataUiState())

    /** What the recordings take up on this phone, in bytes; null until it has been counted. */
    val recordingsSize: StateFlow<Long?> = flow<Long?> { emit(exporter.recordingsSize()) }
        .stateIn(viewModelScope, SharingStarted.WhileSubscribed(), null)

    fun export(destination: Uri) {
        if (progress.value.isExporting) return
        progress.update {
            it.copy(isExporting = true, exportedNotes = null, exportFailed = false)
        }
        viewModelScope.launch {
            val count = try {
                exporter.export(destination)
            } catch (e: IOException) {
                Timber.w(e, "Export failed")
                null
            } catch (e: SecurityException) {
                // The document's app took the permission back.
                CrashReporting.captureException(e, mapOf("operation" to "export"))
                null
            }
            progress.update {
                it.copy(isExporting = false, exportedNotes = count, exportFailed = count == null)
            }
        }
    }

    fun deleteAccount() = delete { null }

    /** US-240: a real sign-in; renewing the session does not count for the server. */
    fun confirmWithPassword(password: String) = delete {
        val email = checkNotNull(uiState.value.email) { "Nobody is signed in" }
        when (val result = authRepository.signIn(email, password)) {
            is AuthResult.Failure -> AuthMessage.Text(AuthMessage.textFor(result.reason))
            else -> null
        }
    }

    /** @param first anything to do before, returning what went wrong with it. */
    private fun delete(first: suspend () -> AuthMessage?) {
        if (progress.value.isDeleting || uiState.value.email == null) return
        progress.update { it.copy(isDeleting = true, deleteError = null) }
        viewModelScope.launch {
            val error = first()
            if (error != null) {
                progress.update { it.copy(isDeleting = false, deleteError = error) }
                return@launch
            }
            try {
                val isCleared = accounts.deleteAccount()
                progress.update {
                    it.copy(isDeleting = false, isDeleted = isCleared, hasLeftovers = !isCleared)
                }
            } catch (e: ApiException) {
                progress.update { it.after(e) }
            }
        }
    }

    private fun DataProgress.after(e: ApiException): DataProgress {
        val needsPassword = e.code == AccountRepository.REAUTH_REQUIRED
        val message = when {
            // Asking for the password says enough the first time.
            needsPassword && !this.needsPassword -> null
            e.failure == ApiFailure.OFFLINE -> R.string.error_offline
            e.failure == ApiFailure.SESSION_ENDED -> R.string.auth_error_session_invalid
            e.failure == ApiFailure.RATE_LIMITED -> R.string.auth_error_rate_limited
            else -> R.string.delete_account_failed
        }
        return copy(
            isDeleting = false,
            needsPassword = this.needsPassword || needsPassword,
            deleteError = message?.let(AuthMessage::Text)
        )
    }
}
