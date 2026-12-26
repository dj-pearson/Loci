package app.lociate.android.ui.screen.map

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.windowInsetsTopHeight
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Layers
import androidx.compose.material.icons.filled.MyLocation
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.RadioButton
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.core.app.ActivityCompat
import androidx.hilt.navigation.compose.hiltViewModel
import androidx.lifecycle.compose.LifecycleResumeEffect
import app.lociate.android.R
import app.lociate.android.domain.model.LocusCategory
import app.lociate.android.ui.component.CategoryBadge
import app.lociate.android.ui.component.CategoryFilterChips
import app.lociate.android.ui.component.EmptyStateView
import app.lociate.android.ui.component.LociateMapView
import app.lociate.android.ui.component.OfflineBanner
import app.lociate.android.ui.component.PermissionDialog
import app.lociate.android.ui.component.RecordButton
import app.lociate.android.ui.component.bounds
import app.lociate.android.ui.component.findActivity
import app.lociate.android.ui.component.isOneSpot
import app.lociate.android.ui.component.openAppSettings
import app.lociate.android.ui.component.padSides
import app.lociate.android.util.AppPermissions
import app.lociate.android.util.toNoteTime
import com.google.android.gms.maps.CameraUpdateFactory
import com.google.android.gms.maps.model.CameraPosition
import com.google.android.gms.maps.model.LatLng
import com.google.maps.android.compose.CameraPositionState
import com.google.maps.android.compose.MapType
import com.google.maps.android.compose.rememberCameraPositionState
import kotlinx.coroutines.launch

@Composable
fun MapScreen(
    onRecordClick: () -> Unit,
    onLocusClick: (String) -> Unit,
    onSearchClick: () -> Unit,
    viewModel: MapViewModel = hiltViewModel()
) {
    val state by viewModel.state.collectAsState()
    val isOnline by viewModel.isOnline.collectAsState()
    val snackbars = remember { SnackbarHostState() }

    LifecycleResumeEffect(Unit) {
        viewModel.refreshPermission()
        onPauseOrDispose { }
    }

    Box(modifier = Modifier.fillMaxSize()) {
        when (val current = state) {
            MapState.Loading -> {
                val loading = stringResource(R.string.loading)
                CircularProgressIndicator(
                    modifier = Modifier
                        .align(Alignment.Center)
                        .semantics { contentDescription = loading }
                )
            }
            MapState.Empty -> EmptyStateView(
                title = stringResource(R.string.notes_empty_title),
                description = stringResource(R.string.notes_empty_body),
                modifier = Modifier
                    .align(Alignment.Center)
                    .verticalScroll(rememberScrollState())
                    .safeDrawingPadding()
                    .padding(top = TOP_ROW, bottom = BOTTOM_ROW)
            )
            is MapState.Content -> NotesMap(current.notes, viewModel, snackbars, onLocusClick)
        }

        Column(modifier = Modifier.fillMaxWidth()) {
            StatusBarScrim()
            if (!isOnline) OfflineBanner()
            MapTopRow(
                category = (state as? MapState.Content)?.category,
                showsFilter = state is MapState.Content,
                onCategorySelected = viewModel::selectCategory,
                onSearchClick = onSearchClick,
                modifier = Modifier.padSides()
            )
        }
        RecordButton(
            onClick = onRecordClick,
            elevation = 4.dp,
            modifier = Modifier.align(Alignment.BottomCenter).padding(bottom = 16.dp)
        )
        SnackbarHost(
            snackbars,
            modifier = Modifier.align(Alignment.BottomCenter).padding(bottom = BOTTOM_ROW)
        )
    }
}

/** Keeps the clock readable over a map of any colour. */
@Composable
private fun StatusBarScrim() {
    Spacer(
        modifier = Modifier
            .fillMaxWidth()
            .windowInsetsTopHeight(WindowInsets.statusBars)
            .background(MaterialTheme.colorScheme.surface.copy(alpha = 0.8f))
    )
}

/** The chips scroll in what the search button leaves, so neither can cover the other. */
@Composable
internal fun MapTopRow(
    category: LocusCategory?,
    showsFilter: Boolean,
    onCategorySelected: (LocusCategory?) -> Unit,
    onSearchClick: () -> Unit,
    modifier: Modifier = Modifier
) {
    Row(
        modifier = modifier.fillMaxWidth().heightIn(min = TOP_ROW).padding(end = 16.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Box(modifier = Modifier.weight(1f)) {
            if (showsFilter) CategoryFilterChips(category, onCategorySelected)
        }
        MapButton(onClick = onSearchClick) {
            Icon(
                Icons.Default.Search,
                contentDescription = stringResource(R.string.search_title)
            )
        }
    }
}

@Composable
private fun NotesMap(
    notes: List<ListedNote>,
    viewModel: MapViewModel,
    snackbars: SnackbarHostState,
    onLocusClick: (String) -> Unit
) {
    val showsUser by viewModel.hasLocationPermission.collectAsState()
    val camera = rememberCameraPositionState()
    var isLoaded by remember { mutableStateOf(false) }
    var mapType by rememberSaveable { mutableStateOf(MapType.NORMAL) }
    var choice by remember { mutableStateOf<List<ListedNote>?>(null) }
    val scope = rememberCoroutineScope()
    val padding = with(LocalDensity.current) { 72.dp.roundToPx() }
    val top = TOP_ROW + WindowInsets.statusBars.asPaddingValues().calculateTopPadding()

    OpenOnTheRightPlace(notes, camera, isLoaded, padding, viewModel::startPosition)
    FollowMoves(viewModel, camera, isLoaded, snackbars)

    Box(modifier = Modifier.fillMaxSize()) {
        LociateMapView(
            notes = notes,
            camera = camera,
            showsUser = showsUser,
            mapType = mapType,
            onNoteClick = onLocusClick,
            onClusterClick = { members ->
                val bounds = members.bounds()
                if (bounds.isOneSpot()) {
                    choice = members
                } else {
                    scope.launch {
                        camera.animate(CameraUpdateFactory.newLatLngBounds(bounds, padding))
                    }
                }
            },
            onMapLoaded = { isLoaded = true },
            contentPadding = PaddingValues(top = top),
            modifier = Modifier.fillMaxSize()
        )
        if (notes.isEmpty()) {
            Surface(
                shape = MaterialTheme.shapes.medium,
                color = MaterialTheme.colorScheme.surfaceContainerLow,
                shadowElevation = 2.dp,
                modifier = Modifier.align(Alignment.TopCenter).padding(16.dp).padding(top = top)
            ) {
                Text(
                    text = stringResource(R.string.notes_none_in_category),
                    style = MaterialTheme.typography.bodyMedium,
                    modifier = Modifier.padding(16.dp)
                )
            }
        }
        Column(
            modifier = Modifier.align(Alignment.BottomEnd).padSides().padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            MapTypeButton(mapType, onChange = { mapType = it })
            RecentreButton(viewModel, hasPermission = showsUser)
        }
    }

    choice?.let { members ->
        ChooseNoteDialog(
            notes = members,
            onChoose = {
                choice = null
                onLocusClick(it)
            },
            onDismiss = { choice = null }
        )
    }
}

/**
 * Opens on the user, else on all the notes. Once: after that the camera is the user's, also
 * across a rotation or a visit to another tab.
 */
@Composable
private fun OpenOnTheRightPlace(
    notes: List<ListedNote>,
    camera: CameraPositionState,
    isLoaded: Boolean,
    padding: Int,
    startPosition: suspend () -> Pair<Double, Double>?
) {
    var isPlaced by rememberSaveable { mutableStateOf(false) }
    LaunchedEffect(isLoaded) {
        if (isPlaced) return@LaunchedEffect
        val user = startPosition()
        when {
            user != null -> {
                val here = LatLng(user.first, user.second)
                camera.position = CameraPosition.fromLatLngZoom(here, STREET_ZOOM)
            }
            // An area can only be fitted once the map knows its own size.
            !isLoaded || notes.isEmpty() -> return@LaunchedEffect
            else -> {
                val bounds = notes.bounds()
                if (bounds.isOneSpot()) {
                    camera.position = CameraPosition.fromLatLngZoom(bounds.center, STREET_ZOOM)
                } else {
                    camera.move(CameraUpdateFactory.newLatLngBounds(bounds, padding))
                }
            }
        }
        isPlaced = true
    }
}

@Composable
private fun FollowMoves(
    viewModel: MapViewModel,
    camera: CameraPositionState,
    isLoaded: Boolean,
    snackbars: SnackbarHostState
) {
    val context = LocalContext.current
    val move by viewModel.move.collectAsState()
    LaunchedEffect(move, isLoaded) {
        when (val target = move) {
            null -> return@LaunchedEffect
            is MapMove.To -> {
                if (!isLoaded) return@LaunchedEffect
                camera.animate(
                    CameraUpdateFactory.newLatLngZoom(
                        LatLng(target.latitude, target.longitude),
                        STREET_ZOOM
                    )
                )
            }
            MapMove.Unknown -> snackbars.showSnackbar(context.getString(R.string.location_unknown))
        }
        viewModel.onMoved()
    }
}

@Composable
private fun RecentreButton(viewModel: MapViewModel, hasPermission: Boolean) {
    val context = LocalContext.current
    val isLocating by viewModel.isLocating.collectAsState()
    var isBlocked by rememberSaveable { mutableStateOf(false) }
    val askPermission = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestMultiplePermissions()
    ) { granted ->
        viewModel.refreshPermission()
        if (granted.values.any { it }) {
            viewModel.recentre()
        } else {
            isBlocked = context.findActivity()?.let {
                ActivityCompat.shouldShowRequestPermissionRationale(
                    it,
                    AppPermissions.LOCATION.first()
                )
            } == false
        }
    }

    MapButton(
        onClick = {
            if (hasPermission) {
                viewModel.recentre()
            } else {
                askPermission.launch(AppPermissions.LOCATION.toTypedArray())
            }
        }
    ) {
        if (isLocating) {
            val locating = stringResource(R.string.place_finding)
            CircularProgressIndicator(
                strokeWidth = 2.dp,
                modifier = Modifier.size(24.dp).semantics { contentDescription = locating }
            )
        } else {
            Icon(
                Icons.Default.MyLocation,
                contentDescription = stringResource(R.string.map_recentre)
            )
        }
    }

    if (isBlocked) {
        PermissionDialog(
            title = stringResource(R.string.location_blocked_title),
            body = stringResource(R.string.map_location_blocked_body),
            confirmLabel = stringResource(R.string.open_settings),
            onConfirm = {
                isBlocked = false
                context.openAppSettings()
            },
            onDismiss = { isBlocked = false }
        )
    }
}

@Composable
private fun MapTypeButton(current: MapType, onChange: (MapType) -> Unit) {
    var isOpen by remember { mutableStateOf(false) }
    Box {
        MapButton(onClick = { isOpen = true }) {
            Icon(Icons.Default.Layers, contentDescription = stringResource(R.string.map_type))
        }
        DropdownMenu(expanded = isOpen, onDismissRequest = { isOpen = false }) {
            listOf(
                MapType.NORMAL to R.string.map_type_standard,
                MapType.HYBRID to R.string.map_type_satellite,
                MapType.TERRAIN to R.string.map_type_terrain
            ).forEach { (type, label) ->
                DropdownMenuItem(
                    text = { Text(stringResource(label)) },
                    leadingIcon = { RadioButton(selected = type == current, onClick = null) },
                    modifier = Modifier.semantics { selected = type == current },
                    onClick = {
                        isOpen = false
                        onChange(type)
                    }
                )
            }
        }
    }
}

@Composable
private fun MapButton(onClick: () -> Unit, content: @Composable () -> Unit) {
    Surface(
        onClick = onClick,
        shape = CircleShape,
        color = MaterialTheme.colorScheme.surfaceContainerLow,
        shadowElevation = 2.dp,
        modifier = Modifier.size(48.dp)
    ) {
        Box(contentAlignment = Alignment.Center) { content() }
    }
}

/** For notes left on the same spot, which no zoom level separates. */
@Composable
internal fun ChooseNoteDialog(
    notes: List<ListedNote>,
    onChoose: (String) -> Unit,
    onDismiss: () -> Unit
) {
    val context = LocalContext.current
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(stringResource(R.string.notes_here_title)) },
        text = {
            LazyColumn {
                items(notes, key = { it.id }) { item ->
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clickable(role = Role.Button) { onChoose(item.id) }
                            .heightIn(min = 56.dp)
                            .padding(vertical = 8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(12.dp)
                    ) {
                        CategoryBadge(item.note.category, size = 32.dp, shape = CircleShape)
                        Column {
                            Text(
                                text = item.note.transcription.ifBlank {
                                    stringResource(R.string.note_untitled)
                                },
                                style = MaterialTheme.typography.bodyLarge,
                                maxLines = 2
                            )
                            val author = item.note.createdByName?.takeIf { !item.isMine }
                            Text(
                                text = author?.let { stringResource(R.string.note_shared_by, it) }
                                    ?: item.note.createdAt.toNoteTime(context),
                                style = MaterialTheme.typography.bodyMedium,
                                color = MaterialTheme.colorScheme.onSurfaceVariant
                            )
                        }
                    }
                }
            }
        },
        confirmButton = {
            TextButton(onClick = onDismiss) { Text(stringResource(R.string.close)) }
        }
    )
}

private const val STREET_ZOOM = 15f

/** What the chips and the record button take from the top and the bottom of the map. */
private val TOP_ROW = 56.dp
private val BOTTOM_ROW = 104.dp
