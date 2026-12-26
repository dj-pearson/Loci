package app.lociate.android.ui.screen.household

import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Button
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.hilt.navigation.compose.hiltViewModel
import app.lociate.android.R
import app.lociate.android.ui.component.ScrollingScreen
import app.lociate.android.util.AppConstants

/** Open to every plan: the owner's Family plan covers everyone in the household. */
@Composable
fun JoinHouseholdScreen(
    onBack: () -> Unit,
    onJoined: () -> Unit,
    onSignInClick: () -> Unit,
    viewModel: HouseholdViewModel = hiltViewModel()
) {
    val state by viewModel.uiState.collectAsState()
    var code by rememberSaveable { mutableStateOf("") }
    val invite = state.action.invite

    LaunchedEffect(state.action.isDone) {
        if (state.action.isDone) onJoined()
    }

    ScrollingScreen(title = stringResource(R.string.household_join), onBack = onBack) {
        when {
            state.account == HouseholdAccount.LOADING -> Unit
            state.account == HouseholdAccount.SIGNED_OUT -> HouseholdSignIn(onSignInClick)
            invite != null -> {
                Text(
                    text = stringResource(R.string.household_join_confirm, invite.householdName),
                    style = MaterialTheme.typography.headlineSmall,
                    modifier = Modifier.semantics { heading() }
                )
                Text(
                    text = pluralStringResource(
                        R.plurals.household_member_count,
                        invite.memberCount,
                        invite.memberCount
                    ),
                    style = MaterialTheme.typography.bodyLarge
                )
                Text(
                    text = stringResource(R.string.household_join_what_is_shared),
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
                HouseholdErrorText(state.action.error)
                Button(
                    onClick = { viewModel.joinHousehold(code) },
                    enabled = !state.action.isBusy,
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Text(stringResource(R.string.household_join))
                }
                TextButton(onClick = viewModel::forgetInvite, enabled = !state.action.isBusy) {
                    Text(stringResource(R.string.household_other_code))
                }
            }
            else -> {
                val isComplete = code.length == AppConstants.INVITE_CODE_LENGTH
                fun check() {
                    if (isComplete) viewModel.checkInvite(code)
                }
                Text(
                    text = stringResource(R.string.household_join_body),
                    style = MaterialTheme.typography.bodyLarge
                )
                OutlinedTextField(
                    value = code,
                    onValueChange = { code = HouseholdViewModel.cleanCode(it) },
                    label = { Text(stringResource(R.string.household_code_label)) },
                    singleLine = true,
                    keyboardOptions = KeyboardOptions(
                        capitalization = KeyboardCapitalization.Characters,
                        autoCorrectEnabled = false,
                        imeAction = ImeAction.Done
                    ),
                    keyboardActions = KeyboardActions(onDone = { check() }),
                    modifier = Modifier.fillMaxWidth()
                )
                HouseholdErrorText(state.action.error)
                Button(
                    onClick = ::check,
                    enabled = isComplete && !state.action.isBusy,
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Text(stringResource(R.string.continue_label))
                }
            }
        }
    }
}
