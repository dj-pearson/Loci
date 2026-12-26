package app.lociate.android.ui.screen.record

import android.Manifest
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material3.Button
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.core.app.ActivityCompat
import androidx.hilt.navigation.compose.hiltViewModel
import app.lociate.android.R
import app.lociate.android.domain.model.SubscriptionTier
import app.lociate.android.service.SpeechRecognitionService
import app.lociate.android.ui.component.AudioWaveform
import app.lociate.android.ui.component.PermissionDialog
import app.lociate.android.ui.component.RecordButtonWithWaves
import app.lociate.android.ui.component.findActivity
import app.lociate.android.ui.component.openAppSettings
import app.lociate.android.ui.component.readableWidth
import app.lociate.android.ui.theme.NoteTextStyle
import app.lociate.android.util.AppConstants
import app.lociate.android.util.AppPermissions
import app.lociate.android.util.formatDuration

/**
 * Records a note, then reviews it on the same screen.
 *
 * The review is a page rather than a bottom sheet (US-317): a sheet closes on a stray swipe,
 * and here closing means losing what was said.
 */
@Composable
fun RecordingScreen(
    onDismiss: () -> Unit,
    onSaved: () -> Unit,
    onUpgradeClick: () -> Unit,
    viewModel: RecordingViewModel = hiltViewModel()
) {
    val isRecording by viewModel.isRecording.collectAsState()
    val draft by viewModel.draft.collectAsState()
    var dialog by rememberSaveable { mutableStateOf(RecordDialog.NONE) }
    var isPickingPlace by rememberSaveable { mutableStateOf(false) }

    val activity = LocalContext.current.findActivity()

    /** After a refusal, no rationale means the system will not ask again. */
    fun canAskAgain(permission: String): Boolean = activity?.let {
        ActivityCompat.shouldShowRequestPermissionRationale(it, permission)
    } == true

    val permissionLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestMultiplePermissions()
    ) { results ->
        if (AppPermissions.LOCATION.any { results[it] == true }) viewModel.onLocationGranted()

        if (viewModel.hasMicrophonePermission) {
            // Recording works without a location; only the pin needs one.
            viewModel.startRecording()
        } else {
            dialog = if (canAskAgain(Manifest.permission.RECORD_AUDIO)) {
                RecordDialog.NONE
            } else {
                RecordDialog.MIC_BLOCKED
            }
        }
    }

    val locationLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestMultiplePermissions()
    ) {
        if (viewModel.hasLocationPermission) {
            viewModel.onLocationGranted()
            viewModel.findLocation()
        } else if (!canAskAgain(Manifest.permission.ACCESS_COARSE_LOCATION)) {
            dialog = RecordDialog.LOCATION_BLOCKED
        }
    }

    fun requestPermissions() {
        permissionLauncher.launch(
            buildList {
                if (!viewModel.hasMicrophonePermission) add(Manifest.permission.RECORD_AUDIO)
                if (!viewModel.hasLocationPermission) addAll(AppPermissions.LOCATION)
            }.toTypedArray()
        )
    }

    fun onRecordTapped() {
        val micGranted = viewModel.hasMicrophonePermission
        when {
            micGranted && viewModel.hasLocationPermission -> viewModel.startRecording()
            !micGranted && canAskAgain(Manifest.permission.RECORD_AUDIO) ->
                dialog = RecordDialog.MIC_RATIONALE
            else -> requestPermissions()
        }
    }

    fun leave() {
        if (isRecording || draft != null) dialog = RecordDialog.DISCARD else onDismiss()
    }

    BackHandler(enabled = isRecording || draft != null) {
        if (isPickingPlace) isPickingPlace = false else leave()
    }

    // A recording can end by itself, at the limit or for a call, while the question is up.
    LaunchedEffect(isRecording, draft) {
        if (!isRecording && draft == null && dialog == RecordDialog.DISCARD) {
            dialog = RecordDialog.NONE
        }
        if (draft == null) isPickingPlace = false
    }

    RecordDialogs(
        dialog = dialog,
        onClose = { dialog = RecordDialog.NONE },
        onRequestPermissions = ::requestPermissions,
        onOpenSettings = { activity?.openAppSettings() },
        onDiscard = {
            viewModel.discardRecording()
            onDismiss()
        }
    )

    when {
        draft == null -> CaptureContent(
            viewModel = viewModel,
            onRecordClick = {
                if (isRecording) viewModel.stopRecording() else onRecordTapped()
            },
            onClose = ::leave,
            onUpgradeClick = onUpgradeClick
        )
        isPickingPlace -> PlacePicker(
            start = viewModel.mapStart(),
            onPicked = { latitude, longitude ->
                viewModel.pinTo(latitude, longitude)
                isPickingPlace = false
            },
            onCancel = { isPickingPlace = false }
        )
        else -> ReviewScreen(
            viewModel = viewModel,
            onFindLocation = {
                if (viewModel.hasLocationPermission) {
                    viewModel.findLocation()
                } else {
                    locationLauncher.launch(AppPermissions.LOCATION.toTypedArray())
                }
            },
            onPickPlace = { isPickingPlace = true },
            onSave = { viewModel.saveLocus(onSaved) },
            onDiscard = ::leave,
            onUpgradeClick = onUpgradeClick
        )
    }
}

internal enum class RecordDialog { NONE, MIC_RATIONALE, MIC_BLOCKED, LOCATION_BLOCKED, DISCARD }

@Composable
private fun RecordDialogs(
    dialog: RecordDialog,
    onClose: () -> Unit,
    onRequestPermissions: () -> Unit,
    onOpenSettings: () -> Unit,
    onDiscard: () -> Unit
) {
    when (dialog) {
        RecordDialog.NONE -> Unit
        RecordDialog.MIC_RATIONALE -> PermissionDialog(
            title = stringResource(R.string.mic_rationale_title),
            body = stringResource(R.string.mic_rationale_body),
            confirmLabel = stringResource(R.string.continue_label),
            onConfirm = {
                onClose()
                onRequestPermissions()
            },
            onDismiss = onClose
        )
        RecordDialog.MIC_BLOCKED -> PermissionDialog(
            title = stringResource(R.string.mic_blocked_title),
            body = stringResource(R.string.mic_blocked_body),
            confirmLabel = stringResource(R.string.open_settings),
            onConfirm = {
                onClose()
                onOpenSettings()
            },
            onDismiss = onClose
        )
        RecordDialog.LOCATION_BLOCKED -> PermissionDialog(
            title = stringResource(R.string.location_blocked_title),
            body = stringResource(R.string.location_blocked_body),
            confirmLabel = stringResource(R.string.open_settings),
            onConfirm = {
                onClose()
                onOpenSettings()
            },
            onDismiss = onClose
        )
        RecordDialog.DISCARD -> PermissionDialog(
            title = stringResource(R.string.discard_recording_title),
            body = stringResource(R.string.discard_recording_body),
            confirmLabel = stringResource(R.string.discard),
            dismissLabel = stringResource(R.string.keep_recording),
            onConfirm = {
                onClose()
                onDiscard()
            },
            onDismiss = onClose
        )
    }
}

@Composable
private fun CaptureContent(
    viewModel: RecordingViewModel,
    onRecordClick: () -> Unit,
    onClose: () -> Unit,
    onUpgradeClick: () -> Unit
) {
    val isRecording by viewModel.isRecording.collectAsState()
    val amplitude by viewModel.amplitude.collectAsState()
    val transcript by viewModel.liveTranscript.collectAsState()
    val transcription by viewModel.transcriptionStatus.collectAsState()
    val elapsedSeconds by viewModel.elapsedSeconds.collectAsState()
    val notice by viewModel.notice.collectAsState()

    val spoken = rememberScrollState()

    // Follows the newest words, which are the ones being checked.
    LaunchedEffect(transcript) { spoken.animateScrollTo(spoken.maxValue) }

    Column(modifier = Modifier.fillMaxSize().safeDrawingPadding()) {
        IconButton(onClick = onClose, modifier = Modifier.padding(8.dp)) {
            Icon(Icons.Default.Close, contentDescription = stringResource(R.string.close))
        }
        BoxWithConstraints(modifier = Modifier.weight(1f).fillMaxWidth()) {
            // The button stays put and the words scroll above it. With very large text or the
            // phone on its side that leaves no room for the words, so then all of it scrolls.
            val hasRoom = maxHeight >= CONTROLS_HEIGHT * LocalDensity.current.fontScale
            val height = if (hasRoom) {
                Modifier.height(maxHeight)
            } else {
                Modifier.verticalScroll(rememberScrollState())
            }
            Column(
                modifier = height
                    .align(Alignment.TopCenter)
                    .readableWidth()
                    .padding(horizontal = 24.dp),
                verticalArrangement = Arrangement.spacedBy(24.dp)
            ) {
                Column(
                    modifier = if (hasRoom) {
                        Modifier.weight(1f).fillMaxWidth().verticalScroll(spoken)
                    } else {
                        Modifier.fillMaxWidth()
                    },
                    verticalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    if (isRecording) {
                        LiveTranscript(transcript, transcription)
                    } else {
                        Text(
                            text = stringResource(R.string.record_title),
                            style = MaterialTheme.typography.displaySmall,
                            modifier = Modifier.semantics { heading() }
                        )
                        Text(
                            text = stringResource(R.string.record_body),
                            style = MaterialTheme.typography.bodyLarge,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                        notice?.let {
                            Spacer(modifier = Modifier.height(4.dp))
                            RecordingNoticeMessage(it, onUpgradeClick)
                        }
                    }
                }
                Column(
                    modifier = Modifier.fillMaxWidth().padding(bottom = 32.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    if (isRecording) {
                        AudioWaveform(
                            amplitude = amplitude,
                            modifier = Modifier.fillMaxWidth().height(56.dp)
                        )
                        RecordingTimer(elapsedSeconds)
                    }
                    RecordButtonWithWaves(
                        isRecording = isRecording,
                        amplitude = amplitude,
                        onClick = onRecordClick
                    )
                    // The button's own description already says this to TalkBack.
                    Text(
                        text = stringResource(
                            if (isRecording) R.string.tap_to_stop else R.string.tap_to_record
                        ),
                        style = MaterialTheme.typography.bodyLarge,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.clearAndSetSemantics { }
                    )
                }
            }
        }
    }
}

/** What has been understood so far. TalkBack reads it when it changes and nobody is talking. */
@Composable
private fun LiveTranscript(transcript: String, status: SpeechRecognitionService.Status) {
    val hint = when {
        transcript.isNotEmpty() -> null
        status == SpeechRecognitionService.Status.UNAVAILABLE -> R.string.transcription_unavailable
        else -> R.string.transcription_placeholder
    }
    Text(
        text = hint?.let { stringResource(it) } ?: transcript,
        style = NoteTextStyle,
        color = if (hint == null) {
            MaterialTheme.colorScheme.onSurface
        } else {
            MaterialTheme.colorScheme.onSurfaceVariant
        },
        modifier = Modifier.fillMaxWidth().semantics { liveRegion = LiveRegionMode.Polite }
    )
}

/** Below this, at normal text size, waveform, timer and button leave no line for the words. */
private val CONTROLS_HEIGHT = 420.dp

@Composable
private fun RecordingTimer(elapsedSeconds: Int) {
    val limit = formatDuration(AppConstants.MAX_RECORDING_MS / 1000)
    val time = formatDuration(elapsedSeconds)
    val description = stringResource(R.string.recording_time_description, time, limit)
    Text(
        text = stringResource(R.string.recording_time, time, limit),
        style = MaterialTheme.typography.titleLarge.copy(fontFeatureSettings = "tnum"),
        modifier = Modifier.semantics { contentDescription = description }
    )
}

/** The notice, with the way out of it when there is one. */
@Composable
internal fun RecordingNoticeMessage(notice: RecordingNotice, onUpgradeClick: () -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        NoticeText(notice)
        if (notice == RecordingNotice.LIMIT_REACHED) {
            Button(onClick = onUpgradeClick) { Text(stringResource(R.string.upgrade)) }
        }
    }
}

@Composable
private fun NoticeText(notice: RecordingNotice, modifier: Modifier = Modifier) {
    val isError = when (notice) {
        RecordingNotice.START_FAILED, RecordingNotice.TOO_SHORT, RecordingNotice.SAVE_FAILED -> true
        RecordingNotice.TIME_LIMIT, RecordingNotice.ENDED_BY_CALL, RecordingNotice.RECOVERED,
        RecordingNotice.LIMIT_REACHED -> false
    }
    Text(
        text = stringResource(
            when (notice) {
                RecordingNotice.START_FAILED -> R.string.recording_start_failed
                RecordingNotice.TOO_SHORT -> R.string.recording_too_short
                RecordingNotice.TIME_LIMIT -> R.string.recording_time_limit
                RecordingNotice.ENDED_BY_CALL -> R.string.recording_ended_by_call
                RecordingNotice.RECOVERED -> R.string.recording_recovered
                RecordingNotice.SAVE_FAILED -> R.string.recording_save_failed
                RecordingNotice.LIMIT_REACHED -> R.string.recording_limit_reached
            },
            SubscriptionTier.FREE.maxLoci
        ),
        style = MaterialTheme.typography.bodyLarge,
        color = if (isError) {
            MaterialTheme.colorScheme.error
        } else {
            MaterialTheme.colorScheme.onSurfaceVariant
        },
        modifier = modifier.semantics { liveRegion = LiveRegionMode.Polite }
    )
}
