package app.lociate.android.ui.screen.detail

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Archive
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Unarchive
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.FilledIconButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Slider
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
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
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.unit.dp
import androidx.hilt.navigation.compose.hiltViewModel
import app.lociate.android.R
import app.lociate.android.data.local.entity.HouseholdEntity
import app.lociate.android.domain.model.Locus
import app.lociate.android.domain.model.SubscriptionTier
import app.lociate.android.ui.component.BackTopBar
import app.lociate.android.ui.component.CategoryBadge
import app.lociate.android.ui.component.DeleteNotesDialog
import app.lociate.android.ui.component.NoteLimitDialog
import app.lociate.android.ui.component.SwitchRow
import app.lociate.android.ui.component.padSides
import app.lociate.android.ui.component.readableWidth
import app.lociate.android.ui.theme.NoteTextStyle
import app.lociate.android.util.formatDuration
import app.lociate.android.util.toNoteTime

@Composable
fun LocusDetailScreen(
    onBack: () -> Unit,
    onUpgradeClick: () -> Unit,
    viewModel: LocusDetailViewModel = hiltViewModel()
) {
    val note by viewModel.locus.collectAsState()
    val lookup by viewModel.lookup.collectAsState()
    val canEdit by viewModel.canEdit.collectAsState()
    val isFromAnotherAccount by viewModel.isFromAnotherAccount.collectAsState()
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
            BackTopBar(
                title = stringResource(R.string.note_title),
                onBack = onBack,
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
                }
            )
        }
    ) { padding ->
        val current = note
        Box(modifier = Modifier.fillMaxSize().padding(padding).padSides()) {
            when {
                lookup == NoteLookup.SEARCHING -> Searching()
                lookup == NoteLookup.MISSING -> NoNote(
                    title = R.string.note_not_found_title,
                    body = R.string.note_not_found_body,
                    button = R.string.back,
                    onClick = onBack
                )
                lookup == NoteLookup.FAILED -> NoNote(
                    title = R.string.note_unreachable_title,
                    body = R.string.note_unreachable_body,
                    button = R.string.try_again,
                    onClick = viewModel::searchAgain
                )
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
                    isFromAnotherAccount = isFromAnotherAccount,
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
private fun Searching() {
    Column(
        modifier = Modifier
            .fillMaxSize()
            .padding(24.dp)
            .semantics(mergeDescendants = true) { liveRegion = LiveRegionMode.Polite },
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(16.dp, Alignment.CenterVertically)
    ) {
        CircularProgressIndicator()
        Text(
            text = stringResource(R.string.note_searching),
            style = MaterialTheme.typography.bodyLarge,
            color = MaterialTheme.colorScheme.onSurfaceVariant
        )
    }
}

@Composable
private fun NoNote(title: Int, body: Int, button: Int, onClick: () -> Unit) {
    Column(
        modifier = Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(24.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        Text(
            text = stringResource(title),
            style = MaterialTheme.typography.headlineSmall,
            modifier = Modifier.semantics { heading() }
        )
        Text(
            text = stringResource(body),
            style = MaterialTheme.typography.bodyLarge,
            color = MaterialTheme.colorScheme.onSurfaceVariant
        )
        Button(onClick = onClick) { Text(stringResource(button)) }
    }
}

@Composable
private fun NoteContent(
    note: Locus,
    playback: Playback,
    canEdit: Boolean,
    isFromAnotherAccount: Boolean,
    household: HouseholdEntity?,
    onPlayPause: () -> Unit,
    onSeek: (Int) -> Unit,
    onSharedChange: (Boolean) -> Unit
) {
    val context = LocalContext.current
    Column(
        modifier = Modifier
            .readableWidth()
            .verticalScroll(rememberScrollState())
            .padding(start = 24.dp, end = 24.dp, top = 8.dp, bottom = 24.dp),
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
                size = 44.dp,
                shape = MaterialTheme.shapes.small,
                contentDescription = null
            )
            Column {
                Text(
                    text = stringResource(note.category.label),
                    style = MaterialTheme.typography.titleMedium
                )
                Fact(note.createdAt.toNoteTime(context))
            }
        }

        // What was said is why the note exists, so it comes first and is set largest.
        Text(
            text = note.transcription.ifBlank { stringResource(R.string.no_transcript) },
            style = NoteTextStyle,
            color = if (note.transcription.isBlank()) {
                MaterialTheme.colorScheme.onSurfaceVariant
            } else {
                MaterialTheme.colorScheme.onSurface
            }
        )

        Player(playback, onPlayPause, onSeek)

        Section(R.string.place_label) {
            note.locationName?.takeIf { it.isNotBlank() }?.let {
                Text(text = it, style = MaterialTheme.typography.bodyLarge)
            }
            Fact(stringResource(R.string.place_coordinates, note.latitude, note.longitude))
        }

        if (!canEdit) {
            note.createdByName?.let { Fact(stringResource(R.string.note_shared_by, it)) }
        }
        if (canEdit && isFromAnotherAccount) {
            Fact(stringResource(R.string.note_from_another_account))
        } else if (canEdit && household != null) {
            SwitchRow(
                title = stringResource(R.string.note_share_with, household.name),
                checked = note.isShared,
                onCheckedChange = onSharedChange
            )
        }
    }
}

@Composable
private fun Section(title: Int, content: @Composable () -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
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
        shape = MaterialTheme.shapes.medium,
        color = MaterialTheme.colorScheme.surfaceContainerLow,
        modifier = Modifier.fillMaxWidth()
    ) {
        Column(
            modifier = Modifier.padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(4.dp)
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp)
            ) {
                FilledIconButton(
                    onClick = onPlayPause,
                    modifier = Modifier.size(48.dp),
                    // Without the file there is nothing to try again; the text below says why.
                    enabled = playback.problem == null || playback.problem == PlaybackProblem.UNPLAYABLE
                ) {
                    Icon(
                        if (playback.isPlaying) Icons.Default.Pause else Icons.Default.PlayArrow,
                        contentDescription = stringResource(
                            if (playback.isPlaying) R.string.pause_preview else R.string.play_preview
                        ),
                        modifier = Modifier.size(28.dp)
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
