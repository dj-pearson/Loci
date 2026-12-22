package app.lociate.android.ui.screen.settings

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ExitToApp
import androidx.compose.material.icons.filled.Fingerprint
import androidx.compose.material.icons.filled.Group
import androidx.compose.material.icons.filled.GroupAdd
import androidx.compose.material.icons.filled.History
import androidx.compose.material.icons.filled.Info
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.Notifications
import androidx.compose.material.icons.filled.Person
import androidx.compose.material.icons.filled.Star
import androidx.compose.material.icons.filled.Storage
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import androidx.fragment.app.FragmentActivity
import androidx.hilt.navigation.compose.hiltViewModel
import androidx.lifecycle.compose.LifecycleResumeEffect
import app.lociate.android.R
import app.lociate.android.domain.model.SubscriptionTier
import app.lociate.android.ui.component.findActivity
import app.lociate.android.ui.component.openScreenLockSettings
import app.lociate.android.ui.screen.settings.SettingsViewModel.AccountState

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SettingsScreen(
    onSignInClick: () -> Unit,
    onCreateHouseholdClick: () -> Unit = {},
    onJoinHouseholdClick: () -> Unit = {},
    onHouseholdMembersClick: () -> Unit = {},
    onUpgradeClick: () -> Unit = {},
    onSecurityActivityClick: () -> Unit = {},
    onRemindersClick: () -> Unit = {},
    // US-212: injected so the biometric toggle reflects and persists real state.
    // It was previously local `remember` state that did nothing at all.
    viewModel: SettingsViewModel = hiltViewModel()
) {
    val account by viewModel.accountState.collectAsState()
    var isConfirmingSignOut by rememberSaveable { mutableStateOf(false) }

    LifecycleResumeEffect(Unit) {
        viewModel.refresh()
        onPauseOrDispose { }
    }

    if (isConfirmingSignOut) {
        AlertDialog(
            onDismissRequest = { isConfirmingSignOut = false },
            title = { Text(stringResource(R.string.sign_out_confirm_title)) },
            text = { Text(stringResource(R.string.sign_out_confirm_body)) },
            confirmButton = {
                TextButton(
                    onClick = {
                        isConfirmingSignOut = false
                        viewModel.signOut()
                    }
                ) {
                    Text(stringResource(R.string.sign_out))
                }
            },
            dismissButton = {
                TextButton(onClick = { isConfirmingSignOut = false }) {
                    Text(stringResource(R.string.cancel))
                }
            }
        )
    }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
    ) {
        TopAppBar(title = { Text("Settings") })

        AccountHeader(
            account = account,
            onClick = {
                if (account is AccountState.SignedIn) onUpgradeClick() else onSignInClick()
            }
        )

        // Account Section
        SettingsSection(title = "Account") {
            when (val state = account) {
                AccountState.Loading, AccountState.SignedOut -> SettingsItem(
                    icon = Icons.Default.Person,
                    title = stringResource(R.string.sign_in),
                    subtitle = stringResource(R.string.account_sign_in_subtitle),
                    onClick = onSignInClick
                )
                is AccountState.SignedIn -> SettingsItem(
                    icon = Icons.AutoMirrored.Filled.ExitToApp,
                    title = stringResource(R.string.sign_out),
                    subtitle = stringResource(R.string.account_signed_in_as, state.email),
                    onClick = { isConfirmingSignOut = true }
                )
            }
        }

        // Subscription Section
        SettingsSection(title = "Subscription") {
            SettingsItem(
                icon = Icons.Default.Star,
                title = "Upgrade",
                subtitle = "Unlock Premium or Family features",
                onClick = onUpgradeClick
            )
        }

        // Family Section
        SettingsSection(title = "Family") {
            SettingsItem(
                icon = Icons.Default.Group,
                title = "Create Household",
                subtitle = "Start a family sharing group",
                onClick = onCreateHouseholdClick
            )
            HorizontalDivider()
            SettingsItem(
                icon = Icons.Default.GroupAdd,
                title = "Join Household",
                subtitle = "Enter an invite code",
                onClick = onJoinHouseholdClick
            )
            HorizontalDivider()
            SettingsItem(
                icon = Icons.Default.Person,
                title = "Household Members",
                subtitle = "Manage your family group",
                onClick = onHouseholdMembersClick
            )
        }

        // Notifications Section
        SettingsSection(title = "Notifications") {
            val remindersOn by viewModel.remindersOn.collectAsState()
            SettingsItem(
                icon = Icons.Default.Notifications,
                title = stringResource(R.string.reminders_title),
                subtitle = stringResource(
                    if (remindersOn) {
                        R.string.reminders_settings_on
                    } else {
                        R.string.reminders_settings_off
                    }
                ),
                onClick = onRemindersClick
            )
        }

        // Security Section
        SettingsSection(title = "Security") {
            val context = LocalContext.current
            val security by viewModel.securityState.collectAsState()

            // Without a screen lock on the phone the switch could not work either way, so it
            // is disabled and the next row leads to where one is set up.
            SettingsToggle(
                icon = Icons.Default.Fingerprint,
                title = stringResource(R.string.biometric_lock),
                subtitle = stringResource(
                    if (security.canAuthenticate) {
                        R.string.biometric_lock_description
                    } else {
                        R.string.biometric_not_enrolled
                    }
                ),
                checked = security.isLockEnabled,
                enabled = security.canAuthenticate,
                onCheckedChange = { enabled ->
                    (context.findActivity() as? FragmentActivity)
                        ?.let { viewModel.setBiometricLockEnabled(it, enabled) }
                }
            )
            if (!security.canAuthenticate) {
                SettingsItem(
                    icon = Icons.Default.Lock,
                    title = stringResource(R.string.set_up_screen_lock),
                    subtitle = stringResource(R.string.set_up_screen_lock_subtitle),
                    onClick = { context.openScreenLockSettings() }
                )
            }

            // US-216: audit-trail visibility, matching the iOS SecurityAuditLogView.
            SettingsItem(
                icon = Icons.Default.History,
                title = stringResource(R.string.security_audit_log),
                subtitle = stringResource(R.string.security_audit_log_subtitle),
                onClick = onSecurityActivityClick
            )
        }

        // Data & Privacy Section
        SettingsSection(title = "Data & Privacy") {
            SettingsItem(
                icon = Icons.Default.Storage,
                title = "Data Management",
                subtitle = "Export or delete your data",
                onClick = { }
            )
        }

        // About Section
        SettingsSection(title = "About") {
            SettingsItem(
                icon = Icons.Default.Info,
                title = "About Lociate",
                subtitle = "Version 1.0.0",
                onClick = { }
            )
        }

        Spacer(modifier = Modifier.height(32.dp))
    }
}

@Composable
private fun SettingsSection(
    title: String,
    content: @Composable () -> Unit
) {
    Column(modifier = Modifier.padding(vertical = 8.dp)) {
        Text(
            text = title,
            style = MaterialTheme.typography.labelLarge,
            color = MaterialTheme.colorScheme.primary,
            modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp)
        )
        Card(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp),
            elevation = CardDefaults.cardElevation(defaultElevation = 1.dp)
        ) {
            content()
        }
    }
}

@Composable
private fun SettingsItem(
    icon: ImageVector,
    title: String,
    subtitle: String,
    onClick: () -> Unit
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onClick)
            .padding(16.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Icon(
            imageVector = icon,
            contentDescription = null,
            tint = MaterialTheme.colorScheme.onSurfaceVariant
        )
        Spacer(modifier = Modifier.width(16.dp))
        Column(modifier = Modifier.weight(1f)) {
            Text(text = title, style = MaterialTheme.typography.bodyLarge)
            Text(
                text = subtitle,
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
        }
    }
}

@Composable
private fun SettingsToggle(
    icon: ImageVector,
    title: String,
    subtitle: String,
    checked: Boolean,
    enabled: Boolean,
    onCheckedChange: (Boolean) -> Unit
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(16.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Icon(
            imageVector = icon,
            contentDescription = null,
            tint = MaterialTheme.colorScheme.onSurfaceVariant
        )
        Spacer(modifier = Modifier.width(16.dp))
        Column(modifier = Modifier.weight(1f)) {
            Text(text = title, style = MaterialTheme.typography.bodyLarge)
            Text(
                text = subtitle,
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
        }
        Switch(checked = checked, onCheckedChange = onCheckedChange, enabled = enabled)
    }
}

/** Who is signed in and on which plan. Opens sign-in when nobody is. */
@Composable
private fun AccountHeader(account: AccountState, onClick: () -> Unit) {
    // Nothing to say until the stored session has been read; "Not signed in" would flash.
    if (account is AccountState.Loading) return
    val signedIn = account as? AccountState.SignedIn

    Surface(
        shape = RoundedCornerShape(16.dp),
        color = MaterialTheme.colorScheme.primaryContainer,
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp, vertical = 8.dp)
    ) {
        Row(
            modifier = Modifier
                .clickable(onClick = onClick)
                .padding(16.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = signedIn?.name ?: stringResource(R.string.account_signed_out),
                    style = MaterialTheme.typography.titleMedium,
                    color = MaterialTheme.colorScheme.onPrimaryContainer
                )
                Text(
                    text = signedIn?.email
                        ?: stringResource(R.string.account_signed_out_subtitle),
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onPrimaryContainer
                )
            }
            if (signedIn != null) {
                Spacer(modifier = Modifier.width(16.dp))
                Text(
                    text = stringResource(
                        when (signedIn.tier) {
                            SubscriptionTier.FREE -> R.string.free_tier
                            SubscriptionTier.PREMIUM -> R.string.premium_tier
                            SubscriptionTier.FAMILY -> R.string.family_tier
                        }
                    ),
                    style = MaterialTheme.typography.labelLarge,
                    color = MaterialTheme.colorScheme.onPrimaryContainer
                )
            }
        }
    }
}
