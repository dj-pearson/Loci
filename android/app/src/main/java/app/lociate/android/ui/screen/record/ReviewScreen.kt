package app.lociate.android.ui.screen.record

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.LocationOff
import androidx.compose.material.icons.filled.LocationOn
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import app.lociate.android.R
import app.lociate.android.domain.model.LocusCategory
import app.lociate.android.ui.component.CategorySelector
import app.lociate.android.util.formatDuration

/** Everything about to be saved, shown before it is (US-321). */
@Composable
internal fun ReviewScreen(
    viewModel: RecordingViewModel,
    onFindLocation: () -> Unit,
    onPickPlace: () -> Unit,
    onSave: () -> Unit,
    onDiscard: () -> Unit,
    onUpgradeClick: () -> Unit
) {
    val notice by viewModel.notice.collectAsState()
    val pin by viewModel.pin.collectAsState()
    val placeName by viewModel.placeName.collectAsState()
    val transcript by viewModel.transcript.collectAsState()
    val isPlaying by viewModel.isPlaying.collectAsState()
    val position by viewModel.playbackPosition.collectAsState()
    val duration by viewModel.playbackDuration.collectAsState()
    val selectedCategory by viewModel.selectedCategory.collectAsState()
    val suggestedCategory by viewModel.suggestedCategory.collectAsState()
    val householdName by viewModel.householdName.collectAsState()
    val isShared by viewModel.isShared.collectAsState()
    val isSaving by viewModel.isSaving.collectAsState()

    Column(
        modifier = Modifier
            .fillMaxSize()
            .imePadding()
            .verticalScroll(rememberScrollState())
            .padding(24.dp),
        verticalArrangement = Arrangement.spacedBy(20.dp)
    ) {
        Text(
            text = stringResource(R.string.review_title),
            style = MaterialTheme.typography.headlineMedium,
            modifier = Modifier.semantics { heading() }
        )

        notice?.let { RecordingNoticeMessage(it, onUpgradeClick) }

        PlaceSection(pin, placeName, onFindLocation, onPickPlace)

        PlaybackButton(
            isPlaying = isPlaying,
            positionSeconds = position / 1000,
            durationSeconds = duration / 1000,
            onClick = viewModel::playPause
        )

        OutlinedTextField(
            value = transcript,
            onValueChange = viewModel::editTranscript,
            label = { Text(stringResource(R.string.transcript_label)) },
            supportingText = if (transcript.isEmpty()) {
                { Text(stringResource(R.string.transcript_empty)) }
            } else {
                null
            },
            minLines = 3,
            modifier = Modifier.fillMaxWidth()
        )

        CategorySection(selectedCategory, suggestedCategory, viewModel::selectCategory)

        householdName?.let { ShareToggle(it, isShared, viewModel::setShared) }

        Column(modifier = Modifier.fillMaxWidth()) {
            Button(onClick = onSave, enabled = !isSaving, modifier = Modifier.fillMaxWidth()) {
                Text(stringResource(if (isSaving) R.string.saving_note else R.string.save_note))
            }
            TextButton(
                onClick = onDiscard,
                enabled = !isSaving,
                colors = ButtonDefaults.textButtonColors(
                    contentColor = MaterialTheme.colorScheme.error
                ),
                modifier = Modifier.fillMaxWidth()
            ) {
                Text(stringResource(R.string.discard))
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun PlaceSection(
    pin: PinState,
    placeName: String?,
    onFindLocation: () -> Unit,
    onPickPlace: () -> Unit
) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Icon(
                imageVector = if (pin == PinState.Unavailable) {
                    Icons.Default.LocationOff
                } else {
                    Icons.Default.LocationOn
                },
                contentDescription = null,
                tint = if (pin == PinState.Unavailable) {
                    MaterialTheme.colorScheme.error
                } else {
                    MaterialTheme.colorScheme.primary
                }
            )
            Column(modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite }) {
                Text(
                    text = when (pin) {
                        PinState.Finding -> stringResource(R.string.place_finding)
                        PinState.Unavailable -> stringResource(R.string.place_unavailable_title)
                        is PinState.Ready -> placeName ?: stringResource(
                            R.string.place_coordinates,
                            pin.latitude,
                            pin.longitude
                        )
                    },
                    style = MaterialTheme.typography.bodyLarge
                )
                val detail = when {
                    pin == PinState.Unavailable -> R.string.place_unavailable_body
                    pin is PinState.Ready && pin.isApproximate -> R.string.place_approximate
                    else -> null
                }
                if (detail != null) {
                    Text(
                        text = stringResource(detail),
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
            }
        }

        if (pin == PinState.Unavailable || (pin as? PinState.Ready)?.isApproximate == true) {
            FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedButton(onClick = onFindLocation) {
                    Text(stringResource(R.string.place_use_current))
                }
                OutlinedButton(onClick = onPickPlace) {
                    Text(stringResource(R.string.place_pick_on_map))
                }
            }
        }
    }
}

@Composable
private fun PlaybackButton(
    isPlaying: Boolean,
    positionSeconds: Int,
    durationSeconds: Int,
    onClick: () -> Unit
) {
    OutlinedButton(onClick = onClick, modifier = Modifier.heightIn(min = 48.dp)) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Icon(
                imageVector = if (isPlaying) Icons.Default.Pause else Icons.Default.PlayArrow,
                contentDescription = null
            )
            Text(
                stringResource(if (isPlaying) R.string.pause_preview else R.string.play_preview)
            )
            // The length is known once playback has started.
            if (durationSeconds > 0) {
                Text(
                    stringResource(
                        R.string.recording_time,
                        formatDuration(positionSeconds),
                        formatDuration(durationSeconds)
                    )
                )
            }
        }
    }
}

@Composable
private fun CategorySection(
    selected: LocusCategory,
    suggested: LocusCategory?,
    onSelected: (LocusCategory) -> Unit
) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(
            text = stringResource(R.string.category_label),
            style = MaterialTheme.typography.titleMedium,
            modifier = Modifier.semantics { heading() }
        )
        if (suggested != null) {
            Text(
                text = stringResource(R.string.category_suggested, suggested.displayName),
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
        }
        CategorySelector(selectedCategory = selected, onCategorySelected = onSelected)
    }
}

@Composable
private fun ShareToggle(
    householdName: String,
    isShared: Boolean,
    onChange: (Boolean) -> Unit
) {
    // One node for TalkBack, and the whole row is the target.
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .toggleable(value = isShared, role = Role.Switch, onValueChange = onChange)
            .padding(vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Column(modifier = Modifier.weight(1f)) {
            Text(
                text = stringResource(R.string.share_with_family),
                style = MaterialTheme.typography.bodyLarge
            )
            Text(
                text = householdName,
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
        }
        Switch(checked = isShared, onCheckedChange = null)
    }
}
