package app.lociate.android.ui.screen.detail

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.SheetValue
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import app.lociate.android.R
import app.lociate.android.domain.model.Locus
import app.lociate.android.domain.model.LocusCategory
import app.lociate.android.ui.component.CategorySelector

/** Changes the words, the category and the name of the place (US-334). */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun EditNoteSheet(
    note: Locus,
    onSave: (category: LocusCategory, transcription: String, locationName: String) -> Unit,
    onClose: () -> Unit
) {
    // Null until the user touches a field: the place name may still be looked up meanwhile.
    var newCategory by rememberSaveable { mutableStateOf<LocusCategory?>(null) }
    var newTranscription by rememberSaveable { mutableStateOf<String?>(null) }
    var newPlace by rememberSaveable { mutableStateOf<String?>(null) }
    val category = newCategory ?: note.category
    val transcription = newTranscription ?: note.transcription
    val place = newPlace ?: note.locationName.orEmpty()
    var isAskingToDiscard by rememberSaveable { mutableStateOf(false) }

    val hasChanges = category != note.category ||
        transcription != note.transcription ||
        place != note.locationName.orEmpty()

    // Swiping the sheet away must not throw typed text away without a question. The state
    // keeps the first lambda it is given, so that one has to read the current value.
    val mustAsk by rememberUpdatedState(hasChanges)
    val confirmChange = remember {
        { target: SheetValue ->
            val isRefused = target == SheetValue.Hidden && mustAsk
            if (isRefused) isAskingToDiscard = true
            !isRefused
        }
    }

    ModalBottomSheet(
        onDismissRequest = onClose,
        sheetState = rememberModalBottomSheetState(
            skipPartiallyExpanded = true,
            confirmValueChange = confirmChange
        )
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .imePadding()
                .verticalScroll(rememberScrollState())
                .padding(start = 24.dp, end = 24.dp, bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp)
        ) {
            Text(
                text = stringResource(R.string.edit_note_title),
                style = MaterialTheme.typography.titleLarge,
                modifier = Modifier.semantics { heading() }
            )
            OutlinedTextField(
                value = transcription,
                onValueChange = { newTranscription = it },
                label = { Text(stringResource(R.string.transcript_label)) },
                minLines = 3,
                shape = MaterialTheme.shapes.medium,
                modifier = Modifier.fillMaxWidth()
            )
            OutlinedTextField(
                value = place,
                onValueChange = { newPlace = it },
                label = { Text(stringResource(R.string.place_name_label)) },
                singleLine = true,
                shape = MaterialTheme.shapes.medium,
                modifier = Modifier.fillMaxWidth()
            )
            Text(
                text = stringResource(R.string.category_label),
                style = MaterialTheme.typography.titleMedium,
                modifier = Modifier.semantics { heading() }
            )
            CategorySelector(selectedCategory = category, onCategorySelected = { newCategory = it })
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                TextButton(
                    onClick = { if (hasChanges) isAskingToDiscard = true else onClose() },
                    modifier = Modifier.weight(1f)
                ) {
                    Text(stringResource(R.string.cancel))
                }
                Button(
                    onClick = {
                        onSave(category, transcription, place)
                        onClose()
                    },
                    enabled = hasChanges,
                    modifier = Modifier.weight(1f)
                ) {
                    Text(stringResource(R.string.save))
                }
            }
        }
    }

    if (isAskingToDiscard) {
        AlertDialog(
            onDismissRequest = { isAskingToDiscard = false },
            title = { Text(stringResource(R.string.discard_edit_title)) },
            confirmButton = {
                TextButton(onClick = onClose) { Text(stringResource(R.string.discard)) }
            },
            dismissButton = {
                TextButton(onClick = { isAskingToDiscard = false }) {
                    Text(stringResource(R.string.keep_editing))
                }
            }
        )
    }
}
