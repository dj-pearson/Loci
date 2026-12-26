package app.lociate.android.ui.screen.auth

import androidx.compose.foundation.layout.fillMaxWidth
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
import androidx.compose.ui.text.input.ImeAction
import androidx.hilt.navigation.compose.hiltViewModel
import app.lociate.android.R
import app.lociate.android.ui.component.ScrollingScreen

@Composable
fun SignUpScreen(
    onSignedUp: () -> Unit,
    onSignInClick: () -> Unit,
    viewModel: AuthViewModel = hiltViewModel()
) {
    val state by viewModel.state.collectAsState()
    var name by rememberSaveable { mutableStateOf("") }
    var email by rememberSaveable { mutableStateOf("") }
    var password by remember { mutableStateOf("") }
    var confirmation by remember { mutableStateOf("") }

    LaunchedEffect(state.isDone) { if (state.isDone) onSignedUp() }

    val submit = { viewModel.signUp(name, email, password, confirmation) }

    ScrollingScreen(title = stringResource(R.string.sign_up_title), onBack = onSignInClick) {
        state.linkSentTo?.let { address ->
            CheckEmailMessage(
                body = stringResource(R.string.check_email_sign_up, address),
                actionLabel = stringResource(R.string.sign_in),
                onAction = onSignInClick
            )
            return@ScrollingScreen
        }

        NameField(
            value = name,
            onValueChange = { name = it; viewModel.clearError() },
            enabled = !state.isLoading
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
            label = stringResource(R.string.sign_up),
            isLoading = state.isLoading,
            onClick = submit
        )
        TextButton(
            onClick = onSignInClick,
            enabled = !state.isLoading,
            modifier = Modifier.fillMaxWidth()
        ) {
            Text(stringResource(R.string.go_to_sign_in))
        }
    }
}
