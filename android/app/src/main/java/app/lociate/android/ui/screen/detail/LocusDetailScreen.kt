package app.lociate.android.ui.screen.detail

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Archive
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Unarchive
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Slider
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.hilt.navigation.compose.hiltViewModel
import app.lociate.android.R
import app.lociate.android.data.local.entity.HouseholdEntity
import app.lociate.android.domain.model.Locus
import app.lociate.android.domain.model.SubscriptionTier
import app.lociate.android.ui.component.CategoryBadge
import app.lociate.android.ui.component.DeleteNotesDialog
import app.lociate.android.ui.component.NoteLimitDialog
import app.lociate.android.util.formatDuration
import app.lociate.android.util.toNoteTime

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun LocusDetailScreen(
    onBack: () -> Unit,
    onUpgradeClick: () -> Unit,
    viewModel: LocusDetailViewModel = hiltViewModel()
) {
    val note by viewModel.locus.collectAsState()
    val isMissing by viewModel.isMissing.collectAsState()
    val canEdit by viewModel.canEdit.collectAsState()
    val household by viewModel.household.collectAsState()
    val playback by viewModel.playback.collectAsState()
    val isFinished by viewModel.isFinished.collectAsState()
    val isAtNoteLimit by viewModel.isAtNoteLimit.collectAsState()
    var isEditing by rememberSaveable { mutableStateOf(false) }
    var isConfirmingDelete by rememberSaveable { mutableStateOf(false) }

    LaunchedEffect(isFinished) {
        if (isFinished) onBack()
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = {
                    Text(
                        text = note?.locationName ?: stringResource(R.string.note_untitled),
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                },
                navigationIcon = {
                    BarButton(Icons.AutoMirrored.Filled.ArrowBack, R.string.back, onBack)
                },
                actions = {
                    val current = note
                    if (current != null && canEdit) {
                        BarButton(Icons.Default.Edit, R.string.edit_locus) { isEditing = true }
                        if (current.isArchived) {
                            BarButton(
                                Icons.Default.Unarchive,
                                R.string.restore_note,
                                viewModel::restore
                            )
                        } else {
                            BarButton(
                                Icons.Default.Archive,
                                R.string.archive_locus,
                                viewModel::archive
                            )
                        }
                        BarButton(Icons.Default.Delete, R.string.delete_locus) {
                            isConfirmingDelete = true
                        }
                    }
                },
                windowInsets = WindowInsets(0, 0, 0, 0)
            )
        },
        contentWindowInsets = WindowInsets(0, 0, 0, 0)
    ) { padding ->
        val current = note
        Box(modifier = Modifier.fillMaxSize().padding(padding)) {
            when {
                isMissing -> NotFound(onBack)
                current == null -> {
                    val loading = stringResource(R.string.loading)
                    CircularProgressIndicator(
                        modifier = Modifier
                            .align(Alignment.Center)
                            .semantics { contentDescription = loading }
                    )
                }
                else -> NoteContent(
                    note = current,
                    playback = playback,
                    canEdit = canEdit,
                    household = household,
                    onPlayPause = viewModel::playPause,
                    onSeek = viewModel::seekTo,
                    onSharedChange = viewModel::setShared
                )
            }
        }
    }

    note?.takeIf { isEditing && canEdit }?.let {
        EditNoteSheet(it, onSave = viewModel::saveEdit, onClose = { isEditing = false })
    }
    if (isConfirmingDelete) {
        DeleteNotesDialog(
            count = 1,
            onConfirm = {
                isConfirmingDelete = false
                viewModel.delete()
            },
            onDismiss = { isConfirmingDelete = false }
        )
    }
    if (isAtNoteLimit) {
        NoteLimitDialog(SubscriptionTier.FREE.maxLoci, onUpgradeClick, viewModel::onNoteLimitShown)
    }
}

@Composable
private fun BarButton(icon: ImageVector, label: Int, onClick: () -> Unit) {
    IconButton(onClick = onClick) { Icon(icon, contentDescription = stringResource(label)) }
}

@Composable
private fun NotFound(onBack: () -> Unit) {
    Column(
        modifier = Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(24.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        Text(
            text = stringResource(R.string.note_not_found_title),
            style = MaterialTheme.typography.titleLarge
        )
        Text(
            text = stringResource(R.string.note_not_found_body),
            style = MaterialTheme.typography.bodyLarge,
            color = MaterialTheme.colorScheme.onSurfaceVariant
        )
        Button(onClick = onBack) { Text(stringResource(R.string.back)) }
    }
}

@Composable
private fun NoteContent(
    note: Locus,
    playback: Playback,
    canEdit: Boolean,
    household: HouseholdEntity?,
    onPlayPause: () -> Unit,
    onSeek: (Int) -> Unit,
    onSharedChange: (Boolean) -> Unit
) {
    val context = LocalContext.current
    Column(
        modifier = Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(24.dp)
    ) {
        if (note.isArchived) {
            Text(
                text = stringResource(R.string.note_is_archived),
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
        }
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            CategoryBadge(
                note.category,
                size = 40.dp,
                shape = RoundedCornerShape(10.dp),
                contentDescription = null
            )
            Text(text = note.category.displayName, style = MaterialTheme.typography.labelLarge)
        }

        Player(playback, onPlayPause, onSeek)

        Section(R.string.transcript_label) {
            Text(
                text = note.transcription.ifBlank { stringResource(R.string.no_transcript) },
                style = MaterialTheme.typography.bodyLarge,
                color = if (note.transcription.isBlank()) {
                    MaterialTheme.colorScheme.onSurfaceVariant
                } else {
                    MaterialTheme.colorScheme.onSurface
                }
            )
        }

        Section(R.string.note_details) {
            Fact(stringResource(R.string.note_recorded_at, note.createdAt.toNoteTime(context)))
            Fact(
                note.locationName?.takeIf { it.isNotBlank() } ?: stringResource(
                    R.string.place_coordinates,
                    note.latitude,
                    note.longitude
                )
            )
            if (!canEdit) {
                note.createdByName?.let { Fact(stringResource(R.string.note_shared_by, it)) }
            }
        }

        if (canEdit && household != null) ShareSwitch(note, household, onSharedChange)
    }
}

@Composable
private fun Section(title: Int, content: @Composable () -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(
            text = stringResource(title),
            style = MaterialTheme.typography.titleMedium,
            modifier = Modifier.semantics { heading() }
        )
        content()
    }
}

@Composable
private fun Fact(text: String) {
    Text(
        text = text,
        style = MaterialTheme.typography.bodyMedium,
        color = MaterialTheme.colorScheme.onSurfaceVariant
    )
}

@Composable
internal fun Player(playback: Playback, onPlayPause: () -> Unit, onSeek: (Int) -> Unit) {
    /** Where the thumb is while a finger holds it. */
    var dragged by remember { mutableStateOf<Float?>(null) }
    val position = dragged?.toInt() ?: playback.positionMs
    val elapsed = formatDuration(position / 1000)
    val total = formatDuration(playback.durationMs / 1000)
    val sliderLabel = stringResource(R.string.playback_position)
    val sliderState = stringResource(R.string.playback_position_state, elapsed, total)

    Surface(
        shape = RoundedCornerShape(14.dp),
        color = MaterialTheme.colorScheme.surfaceContainer,
        modifier = Modifier.fillMaxWidth()
    ) {
        Column(modifier = Modifier.padding(16.dp)) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                IconButton(onClick = onPlayPause) {
                    Icon(
                        if (playback.isPlaying) Icons.Default.Pause else Icons.Default.PlayArrow,
                        contentDescription = stringResource(
                            if (playback.isPlaying) R.string.pause_preview else R.string.play_preview
                        ),
                        modifier = Modifier.size(32.dp)
                    )
                }
                Slider(
                    value = position.toFloat(),
                    onValueChange = { dragged = it },
                    onValueChangeFinished = {
                        dragged?.let { onSeek(it.toInt()) }
                        dragged = null
                    },
                    valueRange = 0f..playback.durationMs.coerceAtLeast(1).toFloat(),
                    enabled = playback.durationMs > 0,
                    modifier = Modifier
                        .weight(1f)
                        .semantics {
                            contentDescription = sliderLabel
                            stateDescription = sliderState
                        }
                )
            }
            if (playback.durationMs > 0) {
                Text(
                    text = stringResource(R.string.recording_time, elapsed, total),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.align(Alignment.End)
                )
            }
            playback.problem?.let { problem ->
                Text(
                    text = stringResource(
                        when (problem) {
                            PlaybackProblem.NOT_DOWNLOADED -> R.string.playback_not_downloaded
                            PlaybackProblem.MISSING -> R.string.playback_missing
                            PlaybackProblem.UNPLAYABLE -> R.string.playback_unplayable
                        }
                    ),
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.error,
                    modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite }
                )
            }
        }
    }
}

@Composable
private fun ShareSwitch(note: Locus, household: HouseholdEntity, onChange: (Boolean) -> Unit) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .toggleable(value = note.isShared, role = Role.Switch, onValueChange = onChange)
            .heightIn(min = 56.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(
            text = stringResource(R.string.note_share_with, household.name),
            style = MaterialTheme.typography.bodyLarge,
            modifier = Modifier.weight(1f)
        )
        Switch(checked = note.isShared, onCheckedChange = null)
    }
}
