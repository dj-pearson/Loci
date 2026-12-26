package app.lociate.android.ui.screen.settings

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import androidx.hilt.navigation.compose.hiltViewModel
import app.lociate.android.R
import app.lociate.android.service.SecurityAuditEvent
import app.lociate.android.ui.component.ScreenFrame
import app.lociate.android.ui.component.listPadding
import app.lociate.android.util.toNoteTime
import java.time.Instant

/**
 * Read-only audit log viewer (US-216), mirroring the iOS `SecurityAuditLogView`.
 *
 * Read-only on purpose: a log the user can edit is not an audit trail. Entries hold
 * only a hashed email, so nothing here re-exposes an address.
 */
@Composable
fun SecurityAuditLogScreen(
    onBack: () -> Unit,
    viewModel: SecurityAuditLogViewModel = hiltViewModel()
) {
    val entries by viewModel.entries.collectAsState()
    val context = LocalContext.current

    ScreenFrame(stringResource(R.string.security_audit_log), onBack) {
        if (entries.isEmpty()) {
            Text(
                text = stringResource(R.string.security_audit_log_empty),
                style = MaterialTheme.typography.bodyLarge,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(horizontal = 24.dp, vertical = 8.dp)
            )
            return@ScreenFrame
        }

        LazyColumn(modifier = Modifier.fillMaxSize(), contentPadding = listPadding()) {
            items(entries, key = { it.id }) { entry ->
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 24.dp, vertical = 12.dp)
                ) {
                    Text(
                        // A newer build may have written an event this one has no words for.
                        // Showing its raw name beats hiding it.
                        text = SecurityAuditEvent.fromRawValue(entry.eventType)
                            ?.let { stringResource(it.label) } ?: entry.eventType,
                        style = MaterialTheme.typography.bodyLarge
                    )
                    Text(
                        text = Instant.ofEpochMilli(entry.timestamp).toNoteTime(context),
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                    Text(
                        text = stringResource(
                            R.string.audit_device_and_version,
                            entry.deviceInfo,
                            entry.appVersion
                        ),
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
                HorizontalDivider(
                    color = MaterialTheme.colorScheme.outlineVariant,
                    modifier = Modifier.padding(horizontal = 24.dp)
                )
            }
        }
    }
}

private val SecurityAuditEvent.label: Int
    get() = when (this) {
        SecurityAuditEvent.SIGN_IN_SUCCESS -> R.string.audit_sign_in
        SecurityAuditEvent.SIGN_IN_FAILURE -> R.string.audit_sign_in_failed
        SecurityAuditEvent.SIGN_UP -> R.string.audit_sign_up
        SecurityAuditEvent.SIGN_OUT -> R.string.audit_sign_out
        SecurityAuditEvent.PASSWORD_RESET_REQUEST -> R.string.audit_password_reset
        SecurityAuditEvent.SESSION_EXPIRED -> R.string.audit_session_expired
        SecurityAuditEvent.ACCOUNT_DELETED -> R.string.audit_account_deleted
        SecurityAuditEvent.BIOMETRIC_UNLOCK -> R.string.audit_unlocked
        SecurityAuditEvent.BIOMETRIC_FAILURE -> R.string.audit_unlock_failed
    }
