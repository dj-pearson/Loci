package app.lociate.android.ui.screen.settings

import android.text.format.DateUtils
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
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ExitToApp
import androidx.compose.material.icons.filled.Archive
import androidx.compose.material.icons.filled.CloudUpload
import androidx.compose.material.icons.filled.DateRange
import androidx.compose.material.icons.filled.Edit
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
import androidx.compose.material3.OutlinedTextField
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
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.unit.dp
import androidx.fragment.app.FragmentActivity
import androidx.hilt.navigation.compose.hiltViewModel
import androidx.lifecycle.compose.LifecycleResumeEffect
import app.lociate.android.BuildConfig
import app.lociate.android.R
import app.lociate.android.data.remote.api.ApiFailure
import app.lociate.android.data.remote.api.SyncProgress
import app.lociate.android.domain.model.SubscriptionTier
import app.lociate.android.service.SyncProblem
import app.lociate.android.ui.component.findActivity
import app.lociate.android.ui.component.openLink
import app.lociate.android.ui.component.openScreenLockSettings
import app.lociate.android.ui.screen.settings.SettingsViewModel.AccountState
import app.lociate.android.util.AppConstants
import app.lociate.android.util.InputSanitizer
import app.lociate.android.util.formatTimeOfDay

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
    onDataClick: () -> Unit = {},
    onArchivedClick: () -> Unit = {},
    onLicensesClick: () -> Unit = {},
    // US-212: injected so the biometric toggle reflects and persists real state.
    // It was previously local `remember` state that did nothing at all.
    viewModel: SettingsViewModel = hiltViewModel()
) {
    val account by viewModel.accountState.collectAsState()
    val household by viewModel.household.collectAsState()
    val syncProgress by viewModel.syncProgress.collectAsState()
    val profileError by viewModel.profileError.collectAsState()
    val signedIn = account as? AccountState.SignedIn
    var isEditingName by rememberSaveable { mutableStateOf(false) }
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

    if (isEditingName && signedIn != null) {
        NameDialog(
            current = signedIn.displayName,
            onSave = {
                isEditingName = false
                viewModel.setDisplayName(it)
            },
            onDismiss = { isEditingName = false }
        )
    }
    profileError?.let { failure ->
        AlertDialog(
            onDismissRequest = viewModel::onProfileErrorShown,
            text = {
                Text(
                    stringResource(
                        when (failure) {
                            ApiFailure.OFFLINE -> R.string.error_offline
                            ApiFailure.SESSION_ENDED -> R.string.auth_error_session_invalid
                            else -> R.string.error_try_later
                        }
                    )
                )
            },
            confirmButton = {
                TextButton(onClick = viewModel::onProfileErrorShown) {
                    Text(stringResource(R.string.ok))
                }
            }
        )
    }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
    ) {
        TopAppBar(title = { Text(stringResource(R.string.settings_title)) })

        AccountHeader(
            account = account,
            onClick = {
                if (account is AccountState.SignedIn) onUpgradeClick() else onSignInClick()
            }
        )

        // Account Section
        SettingsSection(title = stringResource(R.string.account_section)) {
            if (signedIn?.hasProfile == true) {
                SettingsItem(
                    icon = Icons.Default.Edit,
                    title = stringResource(R.string.name_title),
                    subtitle = signedIn.displayName.ifEmpty { stringResource(R.string.name_missing) },
                    onClick = { isEditingName = true }
                )
            }
            if (signedIn != null) {
                SyncItem(
                    isIncluded = signedIn.tier.hasCloudSync,
                    progress = syncProgress,
                    onSyncClick = viewModel::syncNow,
                    onUpgradeClick = onUpgradeClick,
                    onSignInClick = onSignInClick
                )
            }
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
        SettingsSection(title = stringResource(R.string.subscription_section)) {
            val tier = signedIn?.tier ?: SubscriptionTier.FREE
            val isFree = tier == SubscriptionTier.FREE
            SettingsItem(
                icon = Icons.Default.Star,
                title = stringResource(if (isFree) R.string.plan_upgrade else R.string.plan_manage),
                subtitle = if (isFree) {
                    stringResource(R.string.plan_upgrade_subtitle)
                } else {
                    stringResource(tier.label)
                },
                onClick = onUpgradeClick
            )
        }

        // US-327: what the user can do depends on whether they are in a household.
        SettingsSection(title = stringResource(R.string.household_title)) {
            val current = household
            if (current != null) {
                SettingsItem(
                    icon = Icons.Default.Group,
                    title = current.name,
                    subtitle = stringResource(R.string.household_manage),
                    onClick = onHouseholdMembersClick
                )
            } else {
                SettingsItem(
                    icon = Icons.Default.Group,
                    title = stringResource(R.string.household_create),
                    subtitle = stringResource(R.string.household_create_subtitle),
                    onClick = onCreateHouseholdClick
                )
                HorizontalDivider()
                SettingsItem(
                    icon = Icons.Default.GroupAdd,
                    title = stringResource(R.string.household_join),
                    subtitle = stringResource(R.string.household_join_subtitle),
                    onClick = onJoinHouseholdClick
                )
            }
        }

        // Notifications Section
        SettingsSection(title = stringResource(R.string.notifications_section)) {
            val canRemind by viewModel.canRemind.collectAsState()
            val alerts by viewModel.alerts.collectAsState()
            val quiet = alerts.quietHours
            val context = LocalContext.current
            SettingsItem(
                icon = Icons.Default.Notifications,
                title = stringResource(R.string.reminders_title),
                subtitle = when {
                    !canRemind -> stringResource(R.string.reminders_settings_off)
                    !alerts.isEnabled -> stringResource(R.string.alerts_settings_off)
                    quiet.isEnabled -> stringResource(
                        R.string.alerts_settings_quiet,
                        formatTimeOfDay(context, quiet.startMinute),
                        formatTimeOfDay(context, quiet.endMinute)
                    )
                    else -> stringResource(R.string.reminders_settings_on)
                },
                onClick = onRemindersClick
            )
            if (signedIn?.hasProfile == true) {
                SettingsToggle(
                    icon = Icons.Default.DateRange,
                    title = stringResource(R.string.digest_title),
                    subtitle = stringResource(R.string.digest_subtitle),
                    checked = signedIn.isDigestEnabled,
                    enabled = true,
                    onCheckedChange = viewModel::setDigestEnabled
                )
            }
        }

        // Security Section
        SettingsSection(title = stringResource(R.string.security_section)) {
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
        SettingsSection(title = stringResource(R.string.data_section)) {
            SettingsItem(
                icon = Icons.Default.Archive,
                title = stringResource(R.string.archived_title),
                subtitle = stringResource(R.string.archived_subtitle),
                onClick = onArchivedClick
            )
            SettingsItem(
                icon = Icons.Default.Storage,
                title = stringResource(R.string.data_title),
                subtitle = stringResource(
                    if (signedIn != null) R.string.data_subtitle else R.string.data_subtitle_signed_out
                ),
                onClick = onDataClick
            )
        }

        // About Section
        SettingsSection(title = stringResource(R.string.about_section)) {
            val links = LocalUriHandler.current
            listOf(
                R.string.help_support to AppConstants.SUPPORT_URL,
                R.string.privacy_policy to AppConstants.PRIVACY_URL,
                R.string.terms_of_service to AppConstants.TERMS_URL
            ).forEach { (title, url) ->
                SettingsItem(
                    icon = Icons.Default.Info,
                    title = stringResource(title),
                    subtitle = url.removePrefix("https://"),
                    onClick = { links.openLink(url) }
                )
            }
            SettingsItem(
                icon = Icons.Default.Info,
                title = stringResource(R.string.licenses_title),
                subtitle = stringResource(R.string.licenses_subtitle),
                onClick = onLicensesClick
            )
        }
        Text(
            text = stringResource(R.string.app_version, BuildConfig.VERSION_NAME),
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp)
        )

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
                    text = stringResource(signedIn.tier.label),
                    style = MaterialTheme.typography.labelLarge,
                    color = MaterialTheme.colorScheme.onPrimaryContainer
                )
            }
        }
    }
}

private val SubscriptionTier.label: Int
    get() = when (this) {
        SubscriptionTier.FREE -> R.string.free_tier
        SubscriptionTier.PREMIUM -> R.string.premium_tier
        SubscriptionTier.FAMILY -> R.string.family_tier
    }

/** US-325: whether the notes are backed up, and if not, what to do about it. */
@Composable
private fun SyncItem(
    isIncluded: Boolean,
    progress: SyncProgress,
    onSyncClick: () -> Unit,
    onUpgradeClick: () -> Unit,
    onSignInClick: () -> Unit
) {
    val context = LocalContext.current
    val lastSyncedAt = progress.lastSyncedAt
    val subtitle = when {
        progress.isRunning && isIncluded -> stringResource(R.string.sync_running)
        progress.problem == SyncProblem.OFFLINE -> stringResource(R.string.sync_problem_offline)
        progress.problem == SyncProblem.SESSION_ENDED ->
            stringResource(R.string.sync_problem_session)
        progress.problem == SyncProblem.TIER_LIMIT -> stringResource(R.string.sync_problem_limit)
        progress.problem == SyncProblem.PLAN_PENDING -> stringResource(R.string.sync_problem_plan)
        progress.problem == SyncProblem.SERVER -> stringResource(R.string.sync_problem_server)
        !isIncluded -> stringResource(R.string.sync_locked)
        lastSyncedAt == null -> stringResource(R.string.sync_never)
        else -> stringResource(
            R.string.sync_last,
            DateUtils.getRelativeDateTimeString(
                context,
                lastSyncedAt,
                DateUtils.MINUTE_IN_MILLIS,
                DateUtils.WEEK_IN_MILLIS,
                0
            ).toString()
        )
    }
    SettingsItem(
        icon = Icons.Default.CloudUpload,
        title = stringResource(R.string.sync_title),
        subtitle = subtitle,
        onClick = when {
            progress.problem == SyncProblem.SESSION_ENDED -> onSignInClick
            progress.problem == SyncProblem.TIER_LIMIT -> onUpgradeClick
            isIncluded || progress.problem != null -> onSyncClick
            else -> onUpgradeClick
        }
    )
}

/** US-239 */
@Composable
private fun NameDialog(current: String, onSave: (String) -> Unit, onDismiss: () -> Unit) {
    var name by rememberSaveable { mutableStateOf(current) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(stringResource(R.string.name_title)) },
        text = {
            OutlinedTextField(
                value = name,
                onValueChange = { name = it.take(InputSanitizer.MAX_DISPLAY_NAME_LENGTH) },
                label = { Text(stringResource(R.string.display_name_label)) },
                singleLine = true,
                keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Words)
            )
        },
        confirmButton = {
            TextButton(onClick = { onSave(name) }, enabled = name.isNotBlank()) {
                Text(stringResource(R.string.save))
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) { Text(stringResource(R.string.cancel)) }
        }
    )
}
