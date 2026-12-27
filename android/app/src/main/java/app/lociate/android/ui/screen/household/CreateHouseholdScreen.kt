package app.lociate.android.ui.screen.household

import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Button
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.hilt.navigation.compose.hiltViewModel
import app.lociate.android.R
import app.lociate.android.domain.model.SubscriptionTier
import app.lociate.android.ui.component.ScrollingScreen
import app.lociate.android.ui.component.UpgradePrompt

@Composable
fun CreateHouseholdScreen(
    onBack: () -> Unit,
    onCreated: () -> Unit,
    onUpgradeClick: () -> Unit,
    onSignInClick: () -> Unit,
    viewModel: HouseholdViewModel = hiltViewModel()
) {
    val state by viewModel.uiState.collectAsState()
    var name by rememberSaveable { mutableStateOf("") }

    LaunchedEffect(state.action.isDone) {
        if (state.action.isDone) onCreated()
    }

    ScrollingScreen(title = stringResource(R.string.household_create), onBack = onBack) {
        when {
            state.account == HouseholdAccount.LOADING -> Unit
            state.account == HouseholdAccount.SIGNED_OUT -> HouseholdSignIn(onSignInClick)
            !state.tier.hasFamilySharing -> UpgradePrompt(
                title = stringResource(R.string.household_locked_title),
                message = stringResource(
                    R.string.household_locked_body,
                    SubscriptionTier.FAMILY.maxHouseholdMembers
                ),
                onUpgradeClick = onUpgradeClick
            )
            else -> {
                fun create() {
                    if (name.isNotBlank()) viewModel.createHousehold(name)
                }
                Text(
                    text = stringResource(R.string.household_create_body),
                    style = MaterialTheme.typography.bodyLarge
                )
                OutlinedTextField(
                    value = name,
                    onValueChange = { name = it.take(HouseholdViewModel.MAX_NAME_LENGTH) },
                    label = { Text(stringResource(R.string.household_name_label)) },
                    singleLine = true,
                    keyboardOptions = KeyboardOptions(
                        capitalization = KeyboardCapitalization.Words,
                        imeAction = ImeAction.Done
                    ),
                    keyboardActions = KeyboardActions(onDone = { create() }),
                    modifier = Modifier.fillMaxWidth()
                )
                HouseholdErrorText(state.action.error)
                Button(
                    onClick = ::create,
                    enabled = name.isNotBlank() && !state.action.isBusy,
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Text(stringResource(R.string.household_create))
                }
            }
        }
    }
}
