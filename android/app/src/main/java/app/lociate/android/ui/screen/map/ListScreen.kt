package app.lociate.android.ui.screen.map

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyItemScope
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.Sort
import androidx.compose.material.icons.filled.Archive
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.Checkbox
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarDuration
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.SnackbarResult
import androidx.compose.material3.SwipeToDismissBox
import androidx.compose.material3.SwipeToDismissBoxDefaults
import androidx.compose.material3.SwipeToDismissBoxState
import androidx.compose.material3.SwipeToDismissBoxValue
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.hilt.navigation.compose.hiltViewModel
import androidx.lifecycle.compose.LifecycleResumeEffect
import app.lociate.android.R
import app.lociate.android.service.SyncProblem
import app.lociate.android.ui.component.CategoryFilterChips
import app.lociate.android.ui.component.DeleteNotesDialog
import app.lociate.android.ui.component.EmptyStateView
import app.lociate.android.ui.component.ErrorBanner
import app.lociate.android.ui.component.NoteRow
import app.lociate.android.ui.component.OfflineBanner
import app.lociate.android.ui.component.SkeletonLocusList
import app.lociate.android.ui.component.padSides
import kotlinx.coroutines.flow.first

@Composable
fun ListScreen(
    onLocusClick: (String) -> Unit,
    onSearchClick: () -> Unit,
    onArchivedClick: () -> Unit,
    viewModel: LocusListViewModel = hiltViewModel()
) {
    val state by viewModel.state.collectAsState()
    val snackbars = remember { SnackbarHostState() }
    var deleting by rememberSaveable { mutableStateOf(emptyList<String>()) }

    LifecycleResumeEffect(Unit) {
        viewModel.refreshPosition()
        onPauseOrDispose { }
    }
    BackHandler(enabled = state.isSelecting, onBack = viewModel::stopSelecting)
    ListMessages(viewModel, snackbars)

    if (deleting.isNotEmpty()) {
        DeleteNotesDialog(
            count = deleting.size,
            onConfirm = {
                viewModel.delete(deleting)
                deleting = emptyList()
            },
            onDismiss = { deleting = emptyList() }
        )
    }

    Scaffold(
        topBar = {
            if (state.isSelecting) {
                SelectionBar(
                    count = state.selected.size,
                    onClose = viewModel::stopSelecting,
                    onArchive = { viewModel.archive(state.selected) },
                    onDelete = { deleting = state.selected.toList() }
                )
            } else {
                ListBar(
                    sort = state.sort,
                    canSelect = !state.isEmpty && !state.isLoading,
                    onSortChange = viewModel::setSort,
                    onSearchClick = onSearchClick,
                    onSelectClick = { viewModel.startSelecting() },
                    onArchivedClick = onArchivedClick
                )
            }
        },
        snackbarHost = { SnackbarHost(snackbars) }
    ) { padding ->
        Column(modifier = Modifier.fillMaxSize().padding(padding).padSides()) {
            SyncStatus(viewModel)
            if (!state.isLoading && !state.isEmpty) {
                CategoryFilterChips(
                    selectedCategory = state.category,
                    onCategorySelected = viewModel::selectCategory,
                    modifier = Modifier.fillMaxWidth()
                )
            }
            Refreshable(viewModel) {
                when {
                    state.isLoading -> SkeletonLocusList()
                    state.isEmpty -> CenteredMessage {
                        EmptyStateView(
                            title = stringResource(R.string.notes_empty_title),
                            description = stringResource(R.string.notes_empty_body)
                        )
                    }
                    state.sections.isEmpty() -> CenteredMessage {
                        Text(
                            text = stringResource(R.string.notes_none_in_category),
                            style = MaterialTheme.typography.bodyLarge,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.padding(horizontal = 24.dp)
                        )
                    }
                    else -> NoteList(
                        state = state,
                        onOpen = onLocusClick,
                        onToggle = viewModel::toggleSelected,
                        onStartSelecting = { viewModel.startSelecting(it) },
                        onArchive = { viewModel.archive(listOf(it)) },
                        onDelete = { deleting = listOf(it) }
                    )
                }
            }
        }
    }
}

/** The snackbars. One at a time: archiving again replaces the message about the last time. */
@Composable
private fun ListMessages(viewModel: LocusListViewModel, snackbars: SnackbarHostState) {
    val context = LocalContext.current
    val archived by viewModel.archived.collectAsState()
    LaunchedEffect(archived) {
        val ids = archived ?: return@LaunchedEffect
        val result = snackbars.showSnackbar(
            message = context.resources.getQuantityString(
                R.plurals.notes_archived,
                ids.size,
                ids.size
            ),
            actionLabel = context.getString(R.string.undo),
            duration = SnackbarDuration.Long
        )
        if (result == SnackbarResult.ActionPerformed) {
            viewModel.undoArchive()
        } else {
            viewModel.onArchivedShown()
        }
    }

    val isLocationUnknown by viewModel.isLocationUnknown.collectAsState()
    LaunchedEffect(isLocationUnknown) {
        if (isLocationUnknown) {
            snackbars.showSnackbar(context.getString(R.string.location_unknown))
            viewModel.onLocationUnknownShown()
        }
    }
}

@Composable
private fun SyncStatus(viewModel: LocusListViewModel) {
    val isOnline by viewModel.isOnline.collectAsState()
    val problem by viewModel.syncProblem.collectAsState()
    if (!isOnline) {
        OfflineBanner()
        return
    }
    ErrorBanner(
        message = stringResource(
            if (problem == SyncProblem.SESSION_ENDED) {
                R.string.sync_problem_session
            } else {
                R.string.sync_problem_server_short
            }
        ),
        isVisible = problem != null,
        onRetry = viewModel::refresh.takeIf { problem == SyncProblem.SERVER }
    )
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun Refreshable(viewModel: LocusListViewModel, content: @Composable () -> Unit) {
    val canRefresh by viewModel.canRefresh.collectAsState()
    val isRefreshing by viewModel.isRefreshing.collectAsState()
    if (canRefresh) {
        PullToRefreshBox(
            isRefreshing = isRefreshing,
            onRefresh = viewModel::refresh,
            modifier = Modifier.fillMaxSize()
        ) {
            content()
        }
    } else {
        content()
    }
}

/** Scrolls, so that it fits in landscape and can be pulled down to refresh. */
@Composable
private fun CenteredMessage(content: @Composable () -> Unit) {
    Column(
        modifier = Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(vertical = 24.dp),
        horizontalAlignment = Alignment.CenterHorizontally
    ) {
        content()
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun ListBar(
    sort: NoteSort,
    canSelect: Boolean,
    onSortChange: (NoteSort) -> Unit,
    onSearchClick: () -> Unit,
    onSelectClick: () -> Unit,
    onArchivedClick: () -> Unit
) {
    var isSortOpen by remember { mutableStateOf(false) }
    var isMenuOpen by remember { mutableStateOf(false) }
    TopAppBar(
        title = {
            Text(
                text = stringResource(R.string.notes_title),
                style = MaterialTheme.typography.headlineMedium
            )
        },
        actions = {
            IconButton(onClick = onSearchClick) {
                Icon(
                    Icons.Default.Search,
                    contentDescription = stringResource(R.string.search_title)
                )
            }
            Box {
                IconButton(onClick = { isSortOpen = true }) {
                    Icon(
                        Icons.AutoMirrored.Filled.Sort,
                        contentDescription = stringResource(R.string.sort_notes)
                    )
                }
                DropdownMenu(expanded = isSortOpen, onDismissRequest = { isSortOpen = false }) {
                    NoteSort.entries.forEach { option ->
                        DropdownMenuItem(
                            text = { Text(stringResource(option.label)) },
                            leadingIcon = {
                                RadioButton(selected = option == sort, onClick = null)
                            },
                            modifier = Modifier.semantics { selected = option == sort },
                            onClick = {
                                isSortOpen = false
                                onSortChange(option)
                            }
                        )
                    }
                }
            }
            Box {
                IconButton(onClick = { isMenuOpen = true }) {
                    Icon(
                        Icons.Default.MoreVert,
                        contentDescription = stringResource(R.string.more_options)
                    )
                }
                DropdownMenu(expanded = isMenuOpen, onDismissRequest = { isMenuOpen = false }) {
                    DropdownMenuItem(
                        text = { Text(stringResource(R.string.select_notes)) },
                        enabled = canSelect,
                        onClick = {
                            isMenuOpen = false
                            onSelectClick()
                        }
                    )
                    DropdownMenuItem(
                        text = { Text(stringResource(R.string.archived_title)) },
                        onClick = {
                            isMenuOpen = false
                            onArchivedClick()
                        }
                    )
                }
            }
        }
    )
}

private val NoteSort.label: Int
    get() = when (this) {
        NoteSort.NEAREST -> R.string.sort_nearest
        NoteSort.NEWEST -> R.string.sort_newest
        NoteSort.OLDEST -> R.string.sort_oldest
    }

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun SelectionBar(
    count: Int,
    onClose: () -> Unit,
    onArchive: () -> Unit,
    onDelete: () -> Unit
) {
    TopAppBar(
        title = { Text(pluralStringResource(R.plurals.notes_selected, count, count)) },
        navigationIcon = {
            IconButton(onClick = onClose) {
                Icon(
                    Icons.Default.Close,
                    contentDescription = stringResource(R.string.stop_selecting)
                )
            }
        },
        actions = {
            IconButton(onClick = onArchive, enabled = count > 0) {
                Icon(
                    Icons.Default.Archive,
                    contentDescription = stringResource(R.string.archive_locus)
                )
            }
            IconButton(onClick = onDelete, enabled = count > 0) {
                Icon(
                    Icons.Default.Delete,
                    contentDescription = stringResource(R.string.delete_locus)
                )
            }
        }
    )
}

@Composable
private fun NoteList(
    state: NoteListState,
    onOpen: (String) -> Unit,
    onToggle: (String) -> Unit,
    onStartSelecting: (String) -> Unit,
    onArchive: (String) -> Unit,
    onDelete: (String) -> Unit
) {
    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(bottom = 16.dp)
    ) {
        for (section in state.sections) {
            if (section.period != null) {
                item(key = section.period.name) { PeriodHeader(section.period) }
            }
            items(section.notes, key = { it.id }) { item ->
                Item(item, state, onOpen, onToggle, onStartSelecting, onArchive, onDelete)
            }
        }
    }
}

@Composable
private fun PeriodHeader(period: NotePeriod) {
    Text(
        text = stringResource(
            when (period) {
                NotePeriod.TODAY -> R.string.period_today
                NotePeriod.THIS_WEEK -> R.string.period_this_week
                NotePeriod.EARLIER -> R.string.period_earlier
            }
        ),
        style = MaterialTheme.typography.titleSmall,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
        modifier = Modifier
            .padding(start = 20.dp, end = 20.dp, top = 16.dp, bottom = 4.dp)
            .semantics { heading() }
    )
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun LazyItemScope.Item(
    item: ListedNote,
    state: NoteListState,
    onOpen: (String) -> Unit,
    onToggle: (String) -> Unit,
    onStartSelecting: (String) -> Unit,
    onArchive: (String) -> Unit,
    onDelete: (String) -> Unit
) {
    val isSelected = item.id in state.selected
    val sharedBy = item.note.createdByName?.takeIf { !item.isMine }
    if (state.isSelecting) {
        NoteRow(
            note = item.note,
            sharedBy = sharedBy,
            distanceMeters = item.distanceMeters,
            isSelected = isSelected,
            leading = {
                Checkbox(
                    checked = isSelected,
                    onCheckedChange = null,
                    enabled = item.isMine,
                    modifier = Modifier.size(44.dp)
                )
            },
            modifier = Modifier.toggleable(
                value = isSelected,
                enabled = item.isMine,
                role = Role.Checkbox,
                onValueChange = { onToggle(item.id) }
            )
        )
        return
    }

    val archive = stringResource(R.string.archive_locus)
    val delete = stringResource(R.string.delete_locus)
    ArchiveOnSwipe(
        isEnabled = item.isMine,
        onArchive = { onArchive(item.id) },
        modifier = Modifier.animateItem()
    ) {
        NoteRow(
            note = item.note,
            sharedBy = sharedBy,
            distanceMeters = item.distanceMeters,
            modifier = Modifier
                .combinedClickable(
                    onClick = { onOpen(item.id) },
                    onLongClick = { onStartSelecting(item.id) }.takeIf { item.isMine },
                    onLongClickLabel = stringResource(R.string.select_notes)
                )
                .semantics {
                    if (item.isMine) {
                        customActions = listOf(
                            CustomAccessibilityAction(archive) {
                                onArchive(item.id)
                                true
                            },
                            CustomAccessibilityAction(delete) {
                                onDelete(item.id)
                                true
                            }
                        )
                    }
                }
        )
    }
}

@Composable
private fun ArchiveOnSwipe(
    isEnabled: Boolean,
    onArchive: () -> Unit,
    modifier: Modifier = Modifier,
    content: @Composable () -> Unit
) {
    val density = LocalDensity.current
    val threshold = SwipeToDismissBoxDefaults.positionalThreshold
    // Not rememberSwipeToDismissBoxState: that one is saved with the row's key, so a row that
    // Undo brings back would come back already swiped away.
    val state = remember {
        SwipeToDismissBoxState(
            initialValue = SwipeToDismissBoxValue.Settled,
            density = density,
            positionalThreshold = threshold
        )
    }
    val archive by rememberUpdatedState(onArchive)
    LaunchedEffect(state) {
        snapshotFlow { state.currentValue }.first { it == SwipeToDismissBoxValue.EndToStart }
        archive()
    }

    SwipeToDismissBox(
        state = state,
        modifier = modifier,
        enableDismissFromStartToEnd = false,
        gesturesEnabled = isEnabled,
        backgroundContent = {
            if (state.dismissDirection == SwipeToDismissBoxValue.EndToStart) {
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .padding(horizontal = 16.dp, vertical = 4.dp)
                        .clip(MaterialTheme.shapes.medium)
                        .background(MaterialTheme.colorScheme.primary)
                        .padding(horizontal = 24.dp),
                    contentAlignment = Alignment.CenterEnd
                ) {
                    // The row's own accessibility action says the same.
                    Icon(
                        Icons.Default.Archive,
                        contentDescription = null,
                        tint = MaterialTheme.colorScheme.onPrimary
                    )
                }
            }
        }
    ) {
        content()
    }
}
