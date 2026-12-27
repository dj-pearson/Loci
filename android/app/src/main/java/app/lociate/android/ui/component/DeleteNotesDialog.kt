package app.lociate.android.ui.component

import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import app.lociate.android.R

/** Asked before any deletion: unlike archiving, it can't be undone. */
@Composable
fun DeleteNotesDialog(count: Int, onConfirm: () -> Unit, onDismiss: () -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(pluralStringResource(R.plurals.delete_notes_title, count, count)) },
        text = { Text(pluralStringResource(R.plurals.delete_notes_body, count)) },
        confirmButton = {
            TextButton(
                onClick = onConfirm,
                colors = ButtonDefaults.textButtonColors(
                    contentColor = MaterialTheme.colorScheme.error
                )
            ) {
                Text(stringResource(R.string.delete_locus))
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) { Text(stringResource(R.string.cancel)) }
        }
    )
}

/** The free plan is full, so an archived note can't become active again. */
@Composable
fun NoteLimitDialog(limit: Int, onUpgradeClick: () -> Unit, onDismiss: () -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(stringResource(R.string.restore_limit_title)) },
        text = { Text(stringResource(R.string.restore_limit_body, limit)) },
        confirmButton = {
            TextButton(
                onClick = {
                    onDismiss()
                    onUpgradeClick()
                }
            ) {
                Text(stringResource(R.string.upgrade))
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) { Text(stringResource(R.string.cancel)) }
        }
    )
}
