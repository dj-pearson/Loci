package app.lociate.android.ui.screen.auth

import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.hilt.navigation.compose.hiltViewModel
import app.lociate.android.R
import app.lociate.android.ui.component.ScrollingScreen

@Composable
fun SignInScreen(
    onSignInSuccess: () -> Unit,
    onSignUpClick: () -> Unit,
    onForgotPasswordClick: () -> Unit,
    onBack: () -> Unit,
    viewModel: AuthViewModel = hiltViewModel()
) {
    val state by viewModel.state.collectAsState()
    var email by rememberSaveable { mutableStateOf("") }
    // Not saveable: saved state is written to disk in the clear.
    var password by remember { mutableStateOf("") }

    LaunchedEffect(state.isDone) { if (state.isDone) onSignInSuccess() }

    val submit = { viewModel.signIn(email, password) }

    ScrollingScreen(title = stringResource(R.string.sign_in_title), onBack = onBack) {
        Text(
            text = stringResource(R.string.sign_in_subtitle),
            style = MaterialTheme.typography.bodyLarge,
            color = MaterialTheme.colorScheme.onSurfaceVariant
        )
        EmailField(
            value = email,
            onValueChange = { email = it; viewModel.clearError() },
            enabled = !state.isLoading
        )
        PasswordField(
            value = password,
            onValueChange = { password = it; viewModel.clearError() },
            label = stringResource(R.string.password_label),
            enabled = !state.isLoading,
            isNew = false,
            onDone = submit
        )
        AuthErrorText(state.error)
        SubmitButton(
            label = stringResource(R.string.sign_in),
            isLoading = state.isLoading,
            onClick = submit
        )
        TextButton(
            onClick = onForgotPasswordClick,
            enabled = !state.isLoading,
            modifier = Modifier.fillMaxWidth()
        ) {
            Text(stringResource(R.string.forgot_password))
        }
        TextButton(
            onClick = onSignUpClick,
            enabled = !state.isLoading,
            modifier = Modifier.fillMaxWidth()
        ) {
            Text(stringResource(R.string.go_to_sign_up))
        }
    }
}
