package app.lociate.android.ui.screen.data

import android.net.Uri
import android.text.format.Formatter
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts.CreateDocument
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.hilt.navigation.compose.hiltViewModel
import app.lociate.android.R
import app.lociate.android.ui.component.ScrollingScreen
import app.lociate.android.ui.screen.auth.AuthErrorText
import app.lociate.android.ui.screen.auth.PasswordField
import app.lociate.android.ui.screen.auth.SubmitButton
import java.time.LocalDate

@Composable
fun DataScreen(
    onBack: () -> Unit,
    onDeleted: () -> Unit,
    viewModel: DataViewModel = hiltViewModel()
) {
    val state by viewModel.uiState.collectAsState()

    LaunchedEffect(state.progress.isDeleted) {
        if (state.progress.isDeleted) onDeleted()
    }

    ScrollingScreen(title = stringResource(R.string.data_title), onBack = onBack) {
        val size by viewModel.recordingsSize.collectAsState()
        size?.let {
            Text(
                text = stringResource(
                    R.string.storage_used,
                    Formatter.formatShortFileSize(LocalContext.current, it)
                ),
                style = MaterialTheme.typography.bodyLarge
            )
        }
        ExportSection(state.progress, onExport = viewModel::export)
        if (state.email != null) {
            HorizontalDivider()
            DeleteSection(
                state = state,
                onDelete = viewModel::deleteAccount,
                onPassword = viewModel::confirmWithPassword
            )
        } else if (state.progress.hasLeftovers) {
            HorizontalDivider()
            Text(
                text = stringResource(R.string.delete_account_leftovers),
                style = MaterialTheme.typography.bodyLarge,
                color = MaterialTheme.colorScheme.error,
                modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite }
            )
        }
    }
}

@Composable
private fun ExportSection(progress: DataProgress, onExport: (Uri) -> Unit) {
    val chooseFile = rememberLauncherForActivityResult(CreateDocument("application/zip")) { uri ->
        if (uri != null) onExport(uri)
    }
    SectionTitle(stringResource(R.string.export_title))
    Text(
        text = stringResource(R.string.export_body),
        style = MaterialTheme.typography.bodyLarge
    )
    SubmitButton(
        label = stringResource(R.string.export_action),
        isLoading = progress.isExporting,
        onClick = { chooseFile.launch("lociate-${LocalDate.now()}.zip") }
    )
    progress.exportedNotes?.let {
        Text(
            text = pluralStringResource(R.plurals.export_done, it, it),
            style = MaterialTheme.typography.bodyMedium,
            modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite }
        )
    }
    if (progress.exportFailed) {
        Text(
            text = stringResource(R.string.export_failed),
            style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.error,
            modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite }
        )
    }
}

@Composable
private fun DeleteSection(
    state: DataUiState,
    onDelete: () -> Unit,
    onPassword: (String) -> Unit
) {
    val word = stringResource(R.string.delete_account_word)
    var typed by rememberSaveable { mutableStateOf("") }
    // Not saveable: a password has no business in the saved instance state.
    var password by remember { mutableStateOf("") }
    val isBusy = state.progress.isDeleting

    SectionTitle(stringResource(R.string.delete_account))
    Text(
        text = stringResource(R.string.delete_account_body),
        style = MaterialTheme.typography.bodyLarge
    )
    if (state.keepsOtherNotes) {
        Text(
            text = stringResource(R.string.delete_account_other_notes),
            style = MaterialTheme.typography.bodyLarge
        )
    }
    state.ownedHousehold?.let {
        Text(
            text = stringResource(R.string.delete_account_household, it),
            style = MaterialTheme.typography.bodyLarge
        )
    }
    if (state.hasPlan) {
        Text(
            text = stringResource(R.string.delete_account_subscription),
            style = MaterialTheme.typography.bodyLarge
        )
    }

    if (state.progress.needsPassword) {
        Text(
            text = stringResource(R.string.delete_account_sign_in_body, state.email.orEmpty()),
            style = MaterialTheme.typography.bodyLarge,
            modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite }
        )
        PasswordField(
            value = password,
            onValueChange = { password = it },
            label = stringResource(R.string.password_label),
            enabled = !isBusy,
            isNew = false
        )
    } else {
        OutlinedTextField(
            value = typed,
            onValueChange = { typed = it },
            label = { Text(stringResource(R.string.delete_account_confirm_label, word)) },
            keyboardOptions = KeyboardOptions(
                capitalization = KeyboardCapitalization.Characters,
                autoCorrectEnabled = false
            ),
            singleLine = true,
            enabled = !isBusy,
            modifier = Modifier.fillMaxWidth()
        )
    }
    AuthErrorText(state.progress.deleteError)
    Button(
        onClick = { if (state.progress.needsPassword) onPassword(password) else onDelete() },
        enabled = !isBusy && if (state.progress.needsPassword) {
            password.isNotEmpty()
        } else {
            typed.trim().equals(word, ignoreCase = true)
        },
        colors = ButtonDefaults.buttonColors(
            containerColor = MaterialTheme.colorScheme.error,
            contentColor = MaterialTheme.colorScheme.onError
        ),
        modifier = Modifier.fillMaxWidth()
    ) {
        Text(stringResource(R.string.delete_account_action))
    }
}

@Composable
private fun SectionTitle(text: String) {
    Text(
        text = text,
        style = MaterialTheme.typography.titleLarge,
        modifier = Modifier.semantics { heading() }
    )
}
