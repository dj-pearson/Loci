package app.lociate.android.ui.screen.auth

import androidx.annotation.PluralsRes
import androidx.annotation.StringRes
import androidx.compose.runtime.Composable
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import app.lociate.android.R
import app.lociate.android.data.remote.api.AuthFailure
import app.lociate.android.data.remote.api.AuthRepository
import app.lociate.android.data.remote.api.AuthResult
import app.lociate.android.util.InputSanitizer
import app.lociate.android.util.PasswordValidator
import dagger.hilt.android.lifecycle.HiltViewModel
import javax.inject.Inject
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

/** An error the screen can localize. */
sealed interface AuthMessage {
    data class Text(@StringRes val res: Int) : AuthMessage
    data class Count(@PluralsRes val res: Int, val count: Int) : AuthMessage

    @Composable
    fun resolve(): String = when (this) {
        is Text -> stringResource(res)
        is Count -> pluralStringResource(res, count, count)
    }

    companion object {
        @StringRes
        fun textFor(failure: AuthFailure): Int = when (failure) {
            AuthFailure.INVALID_CREDENTIALS -> R.string.invalid_credentials
            AuthFailure.EMAIL_NOT_CONFIRMED -> R.string.auth_error_email_not_confirmed
            AuthFailure.NETWORK -> R.string.auth_error_network
            AuthFailure.LOCKED_OUT, AuthFailure.RATE_LIMITED -> R.string.auth_error_rate_limited
            AuthFailure.WEAK_PASSWORD -> R.string.auth_error_weak_password
            AuthFailure.SAME_PASSWORD -> R.string.auth_error_same_password
            AuthFailure.SIGN_UP_DISABLED -> R.string.auth_error_sign_up_disabled
            AuthFailure.LINK_INVALID -> R.string.auth_error_link_invalid
            AuthFailure.SESSION_INVALID -> R.string.auth_error_session_invalid
            AuthFailure.ACCOUNT_EXISTS, AuthFailure.SERVER -> R.string.auth_error_server
        }
    }
}

data class AuthUiState(
    val isLoading: Boolean = false,
    val error: AuthMessage? = null,

    /** Set once a link has been e-mailed; the form is replaced by "check your email". */
    val linkSentTo: String? = null,

    /** The request finished and the screen should close. */
    val isDone: Boolean = false
)

/** Backs the four account screens. Each gets its own instance. */
@HiltViewModel
class AuthViewModel @Inject constructor(
    private val authRepository: AuthRepository
) : ViewModel() {

    private val _state = MutableStateFlow(AuthUiState())
    val state: StateFlow<AuthUiState> = _state.asStateFlow()

    fun clearError() = _state.update { it.copy(error = null) }

    fun signIn(email: String, password: String) {
        if (!checkEmail(email) || password.isEmpty()) return
        submit(email) { authRepository.signIn(email, password) }
    }

    fun signUp(displayName: String, email: String, password: String, confirmation: String) {
        if (InputSanitizer.sanitizeDisplayName(displayName).isEmpty()) {
            return fail(R.string.auth_error_name_required)
        }
        if (!checkEmail(email) || !checkNewPassword(password, confirmation)) return
        submit(email) { authRepository.signUp(email, password, displayName) }
    }

    fun requestPasswordReset(email: String) {
        if (!checkEmail(email)) return
        submit(email) {
            // Success means "sent if it exists", which is a message, not a finished flow.
            when (val result = authRepository.requestPasswordReset(email)) {
                AuthResult.Success -> AuthResult.ConfirmationRequired
                else -> result
            }
        }
    }

    fun updatePassword(password: String, confirmation: String) {
        if (!checkNewPassword(password, confirmation)) return
        submit(email = "") { authRepository.updatePassword(password) }
    }

    private fun submit(email: String, request: suspend () -> AuthResult) {
        if (_state.value.isLoading) return
        _state.value = AuthUiState(isLoading = true)
        viewModelScope.launch {
            _state.value = when (val result = request()) {
                AuthResult.Success -> AuthUiState(isDone = true)
                AuthResult.ConfirmationRequired -> AuthUiState(linkSentTo = email.trim())
                is AuthResult.Failure -> AuthUiState(error = messageFor(result))
            }
        }
    }

    private fun messageFor(failure: AuthResult.Failure): AuthMessage =
        if (failure.reason == AuthFailure.LOCKED_OUT) {
            AuthMessage.Count(
                R.plurals.auth_error_locked_out,
                failure.retryAfterMinutes.coerceAtLeast(1)
            )
        } else {
            AuthMessage.Text(AuthMessage.textFor(failure.reason))
        }

    private fun checkEmail(email: String): Boolean {
        val isValid = InputSanitizer.isValidEmail(InputSanitizer.sanitizeEmail(email))
        if (!isValid) fail(R.string.auth_error_invalid_email)
        return isValid
    }

    private fun checkNewPassword(password: String, confirmation: String): Boolean {
        val problem = when {
            !PasswordValidator.meetsMinimum(password) -> R.string.auth_error_weak_password
            password != confirmation -> R.string.passwords_do_not_match
            else -> return true
        }
        fail(problem)
        return false
    }

    private fun fail(@StringRes message: Int) {
        _state.update { it.copy(error = AuthMessage.Text(message)) }
    }
}
