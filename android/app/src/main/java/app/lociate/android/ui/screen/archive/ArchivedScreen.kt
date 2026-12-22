package app.lociate.android.ui.screen.archive

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Unarchive
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import androidx.hilt.navigation.compose.hiltViewModel
import app.lociate.android.R
import app.lociate.android.domain.model.SubscriptionTier
import app.lociate.android.ui.component.BackTopBar
import app.lociate.android.ui.component.DeleteNotesDialog
import app.lociate.android.ui.component.NoteLimitDialog
import app.lociate.android.ui.component.NoteRow
import app.lociate.android.ui.component.SkeletonLocusList

@Composable
fun ArchivedScreen(
    onBack: () -> Unit,
    onLocusClick: (String) -> Unit,
    onUpgradeClick: () -> Unit,
    viewModel: ArchivedViewModel = hiltViewModel()
) {
    val notes by viewModel.notes.collectAsState()
    val isAtNoteLimit by viewModel.isAtNoteLimit.collectAsState()
    var deleting by rememberSaveable { mutableStateOf<String?>(null) }

    deleting?.let { id ->
        DeleteNotesDialog(
            count = 1,
            onConfirm = {
                deleting = null
                viewModel.delete(id)
            },
            onDismiss = { deleting = null }
        )
    }
    if (isAtNoteLimit) {
        NoteLimitDialog(SubscriptionTier.FREE.maxLoci, onUpgradeClick, viewModel::onNoteLimitShown)
    }

    Column(modifier = Modifier.fillMaxSize()) {
        BackTopBar(stringResource(R.string.archived_title), onBack)
        val current = notes
        when {
            current == null -> SkeletonLocusList()
            current.isEmpty() -> Text(
                text = stringResource(R.string.archived_empty),
                style = MaterialTheme.typography.bodyLarge,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(24.dp)
            )
            else -> LazyColumn(
                modifier = Modifier.fillMaxSize(),
                contentPadding = PaddingValues(vertical = 8.dp)
            ) {
                items(current, key = { it.id.toString() }) { note ->
                    val id = note.id.toString()
                    NoteRow(
                        note = note,
                        modifier = Modifier.clickable { onLocusClick(id) },
                        trailing = {
                            IconButton(onClick = { viewModel.restore(id) }) {
                                Icon(
                                    Icons.Default.Unarchive,
                                    contentDescription = stringResource(R.string.restore_note)
                                )
                            }
                            IconButton(onClick = { deleting = id }) {
                                Icon(
                                    Icons.Default.Delete,
                                    contentDescription = stringResource(R.string.delete_locus)
                                )
                            }
                        }
                    )
                }
            }
        }
    }
}
