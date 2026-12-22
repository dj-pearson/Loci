package app.lociate.android.ui.screen.record

import android.Manifest
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.core.app.ActivityCompat
import androidx.hilt.navigation.compose.hiltViewModel
import app.lociate.android.R
import app.lociate.android.domain.model.LocusCategory
import app.lociate.android.ui.component.AudioWaveform
import app.lociate.android.ui.component.CategorySelector
import app.lociate.android.ui.component.HeroRecordButton
import app.lociate.android.ui.component.PermissionDialog
import app.lociate.android.ui.component.findActivity
import app.lociate.android.ui.component.openAppSettings
import app.lociate.android.util.AppPermissions

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun RecordingScreen(
    onDismiss: () -> Unit,
    onSaved: () -> Unit,
    viewModel: RecordingViewModel = hiltViewModel()
) {
    val isRecording by viewModel.isRecording.collectAsState()
    val amplitude by viewModel.amplitude.collectAsState()
    val transcription by viewModel.transcription.collectAsState()
    val partialResult by viewModel.partialResult.collectAsState()
    val showPostRecording by viewModel.showPostRecording.collectAsState()
    val selectedCategory by viewModel.selectedCategory.collectAsState()
    val isSaving by viewModel.isSaving.collectAsState()
    val startFailed by viewModel.startFailed.collectAsState()

    val activity = LocalContext.current.findActivity()
    var dialog by rememberSaveable { mutableStateOf(MicDialog.NONE) }

    val permissionLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestMultiplePermissions()
    ) { results ->
        if (AppPermissions.LOCATION.any { results[it] == true }) viewModel.onLocationGranted()

        if (viewModel.hasMicrophonePermission) {
            // Recording works without a location; only the pin needs one.
            viewModel.startRecording()
        } else {
            // No rationale after a refusal means the system will not ask again.
            val canAskAgain = activity?.let {
                ActivityCompat.shouldShowRequestPermissionRationale(
                    it, Manifest.permission.RECORD_AUDIO
                )
            } == true
            dialog = if (canAskAgain) MicDialog.NONE else MicDialog.BLOCKED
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
            !micGranted && activity != null &&
                ActivityCompat.shouldShowRequestPermissionRationale(
                    activity, Manifest.permission.RECORD_AUDIO
                ) -> dialog = MicDialog.RATIONALE
            else -> requestPermissions()
        }
    }

    when (dialog) {
        MicDialog.NONE -> Unit
        MicDialog.RATIONALE -> PermissionDialog(
            title = stringResource(R.string.mic_rationale_title),
            body = stringResource(R.string.mic_rationale_body),
            confirmLabel = stringResource(R.string.continue_label),
            onConfirm = {
                dialog = MicDialog.NONE
                requestPermissions()
            },
            onDismiss = { dialog = MicDialog.NONE }
        )
        MicDialog.BLOCKED -> PermissionDialog(
            title = stringResource(R.string.mic_blocked_title),
            body = stringResource(R.string.mic_blocked_body),
            confirmLabel = stringResource(R.string.open_settings),
            onConfirm = {
                dialog = MicDialog.NONE
                activity?.openAppSettings()
            },
            onDismiss = { dialog = MicDialog.NONE }
        )
    }

    Box(modifier = Modifier.fillMaxSize()) {
        // Close button
        IconButton(
            onClick = {
                if (isRecording) viewModel.stopRecording()
                viewModel.discardRecording()
                onDismiss()
            },
            modifier = Modifier
                .align(Alignment.TopStart)
                .padding(16.dp)
        ) {
            Icon(Icons.Default.Close, contentDescription = "Close")
        }

        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(32.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.Center
        ) {
            // Transcription display
            Text(
                text = transcription.ifEmpty { partialResult.ifEmpty { "Your words will appear here..." } },
                style = MaterialTheme.typography.bodyLarge,
                textAlign = TextAlign.Center,
                color = if (transcription.isEmpty() && partialResult.isEmpty()) {
                    MaterialTheme.colorScheme.onSurfaceVariant
                } else {
                    MaterialTheme.colorScheme.onSurface
                },
                modifier = Modifier
                    .fillMaxWidth()
                    .height(120.dp)
            )

            Spacer(modifier = Modifier.height(24.dp))

            // Waveform
            if (isRecording) {
                AudioWaveform(
                    amplitude = amplitude,
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(60.dp)
                )
            }

            Spacer(modifier = Modifier.height(48.dp))

            // Premium hero record button (US-166)
            HeroRecordButton(
                isRecording = isRecording,
                amplitude = amplitude,
                onClick = {
                    if (isRecording) {
                        viewModel.stopRecording()
                    } else {
                        onRecordTapped()
                    }
                }
            )

            Spacer(modifier = Modifier.height(16.dp))

            Text(
                text = if (isRecording) "Tap to stop" else "Tap to record",
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )

            if (startFailed && !isRecording) {
                Spacer(modifier = Modifier.height(16.dp))
                Text(
                    text = stringResource(R.string.recording_start_failed),
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.error,
                    textAlign = TextAlign.Center,
                    modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite }
                )
            }
        }

        // Post-recording bottom sheet
        if (showPostRecording) {
            ModalBottomSheet(
                onDismissRequest = {
                    viewModel.discardRecording()
                    onDismiss()
                },
                sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
            ) {
                PostRecordingContent(
                    selectedCategory = selectedCategory,
                    onCategorySelected = { viewModel.selectCategory(it) },
                    isSaving = isSaving,
                    onSave = { viewModel.saveLocus(onSaved) },
                    onDiscard = {
                        viewModel.discardRecording()
                        onDismiss()
                    }
                )
            }
        }
    }
}

private enum class MicDialog { NONE, RATIONALE, BLOCKED }

@Composable
private fun PostRecordingContent(
    selectedCategory: LocusCategory,
    onCategorySelected: (LocusCategory) -> Unit,
    isSaving: Boolean,
    onSave: () -> Unit,
    onDiscard: () -> Unit
) {
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(24.dp),
        horizontalAlignment = Alignment.CenterHorizontally
    ) {
        Text(
            text = "Save Voice Note",
            style = MaterialTheme.typography.headlineMedium
        )

        Spacer(modifier = Modifier.height(24.dp))

        Text(
            text = "Category",
            style = MaterialTheme.typography.titleMedium,
            modifier = Modifier.fillMaxWidth()
        )

        Spacer(modifier = Modifier.height(8.dp))

        CategorySelector(
            selectedCategory = selectedCategory,
            onCategorySelected = onCategorySelected
        )

        Spacer(modifier = Modifier.height(32.dp))

        Button(
            onClick = onSave,
            enabled = !isSaving,
            modifier = Modifier.fillMaxWidth()
        ) {
            Text(if (isSaving) "Saving..." else "Save Locus")
        }

        Spacer(modifier = Modifier.height(8.dp))

        Button(
            onClick = onDiscard,
            colors = ButtonDefaults.buttonColors(
                containerColor = Color.Transparent,
                contentColor = MaterialTheme.colorScheme.error
            ),
            modifier = Modifier.fillMaxWidth()
        ) {
            Text("Discard")
        }

        Spacer(modifier = Modifier.height(16.dp))
    }
}
