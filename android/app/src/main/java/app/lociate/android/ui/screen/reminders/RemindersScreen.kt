package app.lociate.android.ui.screen.reminders

import android.Manifest
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.RadioButtonUnchecked
import androidx.compose.material3.Button
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.core.app.ActivityCompat
import androidx.hilt.navigation.compose.hiltViewModel
import androidx.lifecycle.compose.LifecycleResumeEffect
import app.lociate.android.R
import app.lociate.android.service.AlertPreferences
import app.lociate.android.ui.component.BackTopBar
import app.lociate.android.ui.component.findActivity
import app.lociate.android.ui.component.openAppSettings
import app.lociate.android.util.AppPermissions

/**
 * Turns on proximity reminders one permission at a time (US-314).
 *
 * The disclosure stays on screen for the whole flow, so it always precedes the
 * background location request, which Google Play requires.
 */
@Composable
fun RemindersScreen(
    onBack: () -> Unit,
    viewModel: RemindersViewModel = hiltViewModel()
) {
    val state by viewModel.state.collectAsState()
    val alerts by viewModel.alerts.collectAsState()
    val context = LocalContext.current

    /** The step the system refused without offering to ask again. */
    var blockedStep by rememberSaveable { mutableStateOf<ReminderStep?>(null) }

    LifecycleResumeEffect(Unit) {
        viewModel.refresh()
        onPauseOrDispose { }
    }

    val launcher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestMultiplePermissions()
    ) {
        val asked = viewModel.state.value.nextStep
        viewModel.refresh()
        val stillMissing = asked != null && viewModel.state.value.nextStep == asked
        val canAskAgain = asked != null && context.findActivity()?.let {
            ActivityCompat.shouldShowRequestPermissionRationale(it, asked.permissions.first())
        } == true
        blockedStep = if (stillMissing && !canAskAgain) asked else null
    }

    RemindersContent(
        state = state,
        alerts = alerts,
        onAlertsChange = viewModel::setAlerts,
        blockedStep = blockedStep,
        onRequest = { launcher.launch(it.permissions.toTypedArray()) },
        onOpenSettings = { context.openAppSettings() },
        onBack = onBack
    )
}

private val ReminderStep.permissions: List<String>
    get() = when (this) {
        ReminderStep.LOCATION -> AppPermissions.LOCATION
        ReminderStep.BACKGROUND -> listOf(Manifest.permission.ACCESS_BACKGROUND_LOCATION)
        ReminderStep.NOTIFICATIONS -> listOf(Manifest.permission.POST_NOTIFICATIONS)
    }

@Composable
internal fun RemindersContent(
    state: RemindersState,
    alerts: AlertPreferences,
    onAlertsChange: (AlertPreferences) -> Unit,
    blockedStep: ReminderStep?,
    onRequest: (ReminderStep) -> Unit,
    onOpenSettings: () -> Unit,
    onBack: () -> Unit
) {
    Column(modifier = Modifier.fillMaxSize()) {
        BackTopBar(title = stringResource(R.string.reminders_title), onBack = onBack)

        Column(
            modifier = Modifier
                .fillMaxSize()
                .verticalScroll(rememberScrollState())
                .padding(24.dp),
            verticalArrangement = Arrangement.spacedBy(20.dp)
        ) {
            Text(
                text = stringResource(R.string.reminders_body),
                style = MaterialTheme.typography.bodyLarge
            )

            Surface(
                shape = RoundedCornerShape(12.dp),
                color = MaterialTheme.colorScheme.primaryContainer,
                modifier = Modifier.fillMaxWidth()
            ) {
                Column(
                    modifier = Modifier.padding(16.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Text(
                        text = stringResource(R.string.reminders_disclosure_title),
                        style = MaterialTheme.typography.titleMedium,
                        color = MaterialTheme.colorScheme.onPrimaryContainer
                    )
                    Text(
                        text = stringResource(R.string.reminders_disclosure),
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onPrimaryContainer
                    )
                }
            }

            StepRow(
                title = stringResource(R.string.reminders_step_location),
                body = stringResource(R.string.reminders_step_location_body),
                isDone = state.hasPreciseLocation
            )
            StepRow(
                title = stringResource(R.string.reminders_step_background),
                body = stringResource(R.string.reminders_step_background_body),
                isDone = state.hasBackgroundLocation
            )
            StepRow(
                title = stringResource(R.string.reminders_step_notifications),
                body = stringResource(R.string.reminders_step_notifications_body),
                isDone = state.hasNotifications
            )

            val next = state.nextStep
            if (next == null) {
                AlertControls(alerts, onAlertsChange)
                Button(onClick = onBack, modifier = Modifier.fillMaxWidth()) {
                    Text(stringResource(R.string.done))
                }
            } else {
                val isBlocked = blockedStep == next
                Button(
                    onClick = { if (isBlocked) onOpenSettings() else onRequest(next) },
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Text(
                        stringResource(
                            when {
                                isBlocked -> R.string.open_settings
                                next == ReminderStep.LOCATION -> R.string.reminders_allow_location
                                next == ReminderStep.BACKGROUND ->
                                    R.string.reminders_allow_background
                                else -> R.string.reminders_allow_notifications
                            }
                        )
                    )
                }
                TextButton(onClick = onBack, modifier = Modifier.fillMaxWidth()) {
                    Text(stringResource(R.string.not_now))
                }
            }
        }
    }
}

@Composable
private fun StepRow(title: String, body: String, isDone: Boolean) {
    val status = stringResource(
        if (isDone) R.string.reminders_step_done else R.string.reminders_step_needed,
        title
    )
    Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        Icon(
            imageVector = if (isDone) {
                Icons.Default.CheckCircle
            } else {
                Icons.Default.RadioButtonUnchecked
            },
            contentDescription = null,
            tint = if (isDone) {
                MaterialTheme.colorScheme.primary
            } else {
                MaterialTheme.colorScheme.onSurfaceVariant
            }
        )
        Column {
            Text(
                text = title,
                style = MaterialTheme.typography.titleMedium,
                modifier = Modifier.semantics { contentDescription = status }
            )
            if (!isDone) {
                Text(
                    text = body,
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant
                )
            }
        }
    }
}
