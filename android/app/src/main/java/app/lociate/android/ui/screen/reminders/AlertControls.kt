package app.lociate.android.ui.screen.reminders

import android.text.format.DateFormat
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TimePicker
import androidx.compose.material3.rememberTimePickerState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import app.lociate.android.R
import app.lociate.android.service.AlertPreferences
import app.lociate.android.util.formatTimeOfDay

private enum class QuietEdge { START, END }

/** Place alerts on or off, and the hours in which they wait (US-335). */
@Composable
internal fun AlertControls(preferences: AlertPreferences, onChange: (AlertPreferences) -> Unit) {
    val quiet = preferences.quietHours
    var editing by rememberSaveable { mutableStateOf<QuietEdge?>(null) }

    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        SwitchRow(
            title = stringResource(R.string.alerts_title),
            body = stringResource(
                if (preferences.isEnabled) R.string.reminders_ready else R.string.alerts_off_body
            ),
            isOn = preferences.isEnabled,
            onChange = { onChange(preferences.copy(isEnabled = it)) }
        )
        if (preferences.isEnabled) {
            SwitchRow(
                title = stringResource(R.string.quiet_hours),
                body = stringResource(R.string.quiet_hours_body),
                isOn = quiet.isEnabled,
                onChange = { onChange(preferences.copy(quietHours = quiet.copy(isEnabled = it))) }
            )
            if (quiet.isEnabled) {
                TimeRow(R.string.quiet_hours_start, quiet.startMinute) { editing = QuietEdge.START }
                TimeRow(R.string.quiet_hours_end, quiet.endMinute) { editing = QuietEdge.END }
            }
        }
    }

    editing?.let { edge ->
        val isStart = edge == QuietEdge.START
        TimeDialog(
            title = if (isStart) R.string.quiet_hours_start else R.string.quiet_hours_end,
            minuteOfDay = if (isStart) quiet.startMinute else quiet.endMinute,
            onSave = { minute ->
                editing = null
                val changed =
                    if (isStart) quiet.copy(startMinute = minute) else quiet.copy(endMinute = minute)
                onChange(preferences.copy(quietHours = changed))
            },
            onDismiss = { editing = null }
        )
    }
}

@Composable
private fun SwitchRow(title: String, body: String, isOn: Boolean, onChange: (Boolean) -> Unit) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .toggleable(value = isOn, role = Role.Switch, onValueChange = onChange)
            .padding(vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(16.dp)
    ) {
        Column(modifier = Modifier.weight(1f)) {
            Text(text = title, style = MaterialTheme.typography.titleMedium)
            Text(
                text = body,
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
        }
        Switch(checked = isOn, onCheckedChange = null)
    }
}

@Composable
private fun TimeRow(title: Int, minuteOfDay: Int, onClick: () -> Unit) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onClick)
            .heightIn(min = 48.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(
            text = stringResource(title),
            style = MaterialTheme.typography.bodyLarge,
            modifier = Modifier.weight(1f)
        )
        Text(
            text = formatTimeOfDay(LocalContext.current, minuteOfDay),
            style = MaterialTheme.typography.bodyLarge,
            color = MaterialTheme.colorScheme.primary
        )
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun TimeDialog(
    title: Int,
    minuteOfDay: Int,
    onSave: (Int) -> Unit,
    onDismiss: () -> Unit
) {
    val state = rememberTimePickerState(
        initialHour = minuteOfDay / 60,
        initialMinute = minuteOfDay % 60,
        is24Hour = DateFormat.is24HourFormat(LocalContext.current)
    )
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(stringResource(title)) },
        text = {
            Column(modifier = Modifier.verticalScroll(rememberScrollState())) {
                TimePicker(state)
            }
        },
        confirmButton = {
            TextButton(onClick = { onSave(state.hour * 60 + state.minute) }) {
                Text(stringResource(R.string.save))
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) { Text(stringResource(R.string.cancel)) }
        }
    )
}
