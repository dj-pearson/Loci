package app.lociate.android.ui.screen.auth

import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.input.ImeAction
import androidx.hilt.navigation.compose.hiltViewModel
import app.lociate.android.R
import app.lociate.android.ui.component.ScrollingScreen

@Composable
fun ForgotPasswordScreen(
    onBack: () -> Unit,
    viewModel: AuthViewModel = hiltViewModel()
) {
    val state by viewModel.state.collectAsState()
    var email by rememberSaveable { mutableStateOf("") }
    val submit = { viewModel.requestPasswordReset(email) }

    ScrollingScreen(title = stringResource(R.string.reset_password_title), onBack = onBack) {
        state.linkSentTo?.let { address ->
            CheckEmailMessage(
                body = stringResource(R.string.check_email_reset, address),
                actionLabel = stringResource(R.string.done),
                onAction = onBack
            )
            return@ScrollingScreen
        }

        Text(
            text = stringResource(R.string.reset_password_body),
            style = MaterialTheme.typography.bodyLarge,
            color = MaterialTheme.colorScheme.onSurfaceVariant
        )
        EmailField(
            value = email,
            onValueChange = { email = it; viewModel.clearError() },
            enabled = !state.isLoading,
            imeAction = ImeAction.Done,
            onDone = submit
        )
        AuthErrorText(state.error)
        SubmitButton(
            label = stringResource(R.string.send_reset_link),
            isLoading = state.isLoading,
            onClick = submit
        )
    }
}

/** Opened by the link in a reset e-mail, once it has signed the user in. */
@Composable
fun NewPasswordScreen(
    onDone: () -> Unit,
    viewModel: AuthViewModel = hiltViewModel()
) {
    val state by viewModel.state.collectAsState()
    var password by remember { mutableStateOf("") }
    var confirmation by remember { mutableStateOf("") }
    val submit = { viewModel.updatePassword(password, confirmation) }

    LaunchedEffect(state.isDone) { if (state.isDone) onDone() }

    ScrollingScreen(title = stringResource(R.string.new_password_title), onBack = onDone) {
        PasswordField(
            value = password,
            onValueChange = { password = it; viewModel.clearError() },
            label = stringResource(R.string.new_password_label),
            enabled = !state.isLoading,
            isNew = true,
            imeAction = ImeAction.Next
        )
        PasswordRules(password)
        PasswordField(
            value = confirmation,
            onValueChange = { confirmation = it; viewModel.clearError() },
            label = stringResource(R.string.confirm_password_label),
            enabled = !state.isLoading,
            isNew = true,
            onDone = submit
        )
        AuthErrorText(state.error)
        SubmitButton(
            label = stringResource(R.string.save_password),
            isLoading = state.isLoading,
            onClick = submit
        )
    }
}
