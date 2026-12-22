package app.lociate.android.ui.screen.search

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Clear
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.dp
import androidx.hilt.navigation.compose.hiltViewModel
import app.lociate.android.R
import app.lociate.android.ui.component.BackTopBar
import app.lociate.android.ui.component.NoteRow
import app.lociate.android.ui.component.UpgradePrompt

@Composable
fun SearchScreen(
    onLocusClick: (String) -> Unit,
    onBack: () -> Unit,
    onUpgradeClick: () -> Unit,
    viewModel: SearchViewModel = hiltViewModel()
) {
    val canSearch by viewModel.canSearch.collectAsState()
    Column(modifier = Modifier.fillMaxSize()) {
        BackTopBar(stringResource(R.string.search_title), onBack)
        if (canSearch) {
            val query by viewModel.query.collectAsState()
            val state by viewModel.state.collectAsState()
            SearchContent(query, state, onQueryChange = viewModel::search, onLocusClick)
        } else {
            UpgradePrompt(
                title = stringResource(R.string.search_locked_title),
                message = stringResource(R.string.search_locked_body),
                onUpgradeClick = onUpgradeClick
            )
        }
    }
}

@Composable
internal fun SearchContent(
    query: String,
    state: SearchState,
    onQueryChange: (String) -> Unit,
    onLocusClick: (String) -> Unit
) {
    Column(modifier = Modifier.fillMaxSize().imePadding()) {
        SearchField(query, onQueryChange)
        when (state) {
            SearchState.Idle -> Hint(stringResource(R.string.search_locked_body))
            is SearchState.NoResults ->
                Hint(stringResource(R.string.search_no_results, state.query))
            is SearchState.Results -> LazyColumn(
                contentPadding = PaddingValues(bottom = 16.dp)
            ) {
                items(state.notes, key = { it.id }) { item ->
                    NoteRow(
                        note = item.note,
                        sharedBy = item.note.createdByName?.takeIf { !item.isMine },
                        modifier = Modifier.clickable { onLocusClick(item.id) }
                    )
                }
            }
        }
    }
}

@Composable
private fun SearchField(query: String, onQueryChange: (String) -> Unit) {
    val keyboard = LocalSoftwareKeyboardController.current
    val focus = remember { FocusRequester() }
    // Once: coming back from a note should show the results, not the keyboard over them.
    var wasFocused by rememberSaveable { mutableStateOf(false) }
    LaunchedEffect(Unit) {
        if (!wasFocused) {
            focus.requestFocus()
            wasFocused = true
        }
    }

    OutlinedTextField(
        value = query,
        onValueChange = onQueryChange,
        placeholder = { Text(stringResource(R.string.search_placeholder)) },
        leadingIcon = { Icon(Icons.Default.Search, contentDescription = null) },
        trailingIcon = {
            if (query.isNotEmpty()) {
                IconButton(onClick = { onQueryChange("") }) {
                    Icon(
                        Icons.Default.Clear,
                        contentDescription = stringResource(R.string.search_clear)
                    )
                }
            }
        },
        singleLine = true,
        keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
        // The results are there already; this only makes room for them.
        keyboardActions = KeyboardActions(onSearch = { keyboard?.hide() }),
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp, vertical = 8.dp)
            .focusRequester(focus)
    )
}

@Composable
private fun Hint(text: String) {
    Text(
        text = text,
        style = MaterialTheme.typography.bodyLarge,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
        modifier = Modifier
            .padding(horizontal = 16.dp, vertical = 16.dp)
            .semantics { liveRegion = LiveRegionMode.Polite }
    )
}
