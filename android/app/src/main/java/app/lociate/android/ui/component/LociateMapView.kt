package app.lociate.android.ui.component

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import app.lociate.android.R
import app.lociate.android.domain.model.LocusCategory
import app.lociate.android.ui.screen.map.ListedNote
import com.google.android.gms.maps.model.LatLng
import com.google.android.gms.maps.model.LatLngBounds
import com.google.maps.android.clustering.ClusterItem
import com.google.maps.android.compose.CameraPositionState
import com.google.maps.android.compose.ComposeMapColorScheme
import com.google.maps.android.compose.GoogleMap
import com.google.maps.android.compose.MapProperties
import com.google.maps.android.compose.MapType
import com.google.maps.android.compose.MapUiSettings
import com.google.maps.android.compose.MapsComposeExperimentalApi
import com.google.maps.android.compose.clustering.Clustering

/** The notes on a map, grouped where they would overlap (US-336). */
@OptIn(MapsComposeExperimentalApi::class)
@Composable
fun LociateMapView(
    notes: List<ListedNote>,
    camera: CameraPositionState,
    /** Only with the location permission: the map throws without it. */
    showsUser: Boolean,
    mapType: MapType,
    onNoteClick: (String) -> Unit,
    onClusterClick: (List<ListedNote>) -> Unit,
    onMapLoaded: () -> Unit,
    modifier: Modifier = Modifier,
    /** What the screen draws over the map's edges, so the logo and the camera avoid it. */
    contentPadding: PaddingValues = PaddingValues()
) {
    val settings = remember {
        MapUiSettings(
            compassEnabled = true,
            // The screen has its own, which also asks for the permission.
            myLocationButtonEnabled = false,
            mapToolbarEnabled = false,
            zoomControlsEnabled = false
        )
    }
    val sharedBy = stringResource(R.string.note_shared_by)
    val names = LocusCategory.entries.associateWith { stringResource(it.label) }
    val markers = remember(notes, sharedBy, names) {
        notes.map { NoteMarker(it, names.getValue(it.note.category), sharedBy) }
    }

    GoogleMap(
        modifier = modifier,
        cameraPositionState = camera,
        properties = MapProperties(
            mapType = mapType,
            isIndoorEnabled = false,
            isMyLocationEnabled = showsUser
        ),
        uiSettings = settings,
        mapColorScheme = ComposeMapColorScheme.FOLLOW_SYSTEM,
        contentPadding = contentPadding,
        onMapLoaded = onMapLoaded
    ) {
        Clustering(
            items = markers,
            onClusterClick = { cluster ->
                onClusterClick(cluster.items.map { it.item })
                true
            },
            onClusterItemClick = {
                onNoteClick(it.item.id)
                true
            },
            clusterContent = { ClusterBadge(it.size) },
            clusterItemContent = { marker ->
                Surface(
                    shape = CircleShape,
                    border = BorderStroke(2.dp, MaterialTheme.colorScheme.surface),
                    shadowElevation = 2.dp
                ) {
                    CategoryBadge(marker.item.note.category, size = 40.dp, shape = CircleShape)
                }
            }
        )
    }
}

@Composable
private fun ClusterBadge(count: Int) {
    Surface(
        shape = CircleShape,
        color = MaterialTheme.colorScheme.primary,
        border = BorderStroke(2.dp, MaterialTheme.colorScheme.surface),
        shadowElevation = 2.dp,
        modifier = Modifier.size(48.dp)
    ) {
        Box(contentAlignment = Alignment.Center) {
            Text(text = count.toString(), style = MaterialTheme.typography.titleMedium)
        }
    }
}

/** What the clusterer reads; TalkBack reads the title and the snippet. */
private data class NoteMarker(
    val item: ListedNote,
    private val category: String,
    private val sharedBy: String
) : ClusterItem {
    override fun getPosition() = LatLng(item.note.latitude, item.note.longitude)
    override fun getTitle(): String =
        item.note.locationName?.takeIf { it.isNotBlank() } ?: category
    override fun getSnippet(): String? =
        item.note.createdByName?.takeIf { !item.isMine }?.let { sharedBy.format(it) }
    override fun getZIndex(): Float? = null
}

/** The smallest area that holds all of them. */
internal fun List<ListedNote>.bounds(): LatLngBounds = LatLngBounds.builder()
    .also { builder -> forEach { builder.include(LatLng(it.note.latitude, it.note.longitude)) } }
    .build()

/** True when no zoom level would pull these apart, so tapping has to offer a choice. */
internal fun LatLngBounds.isOneSpot(): Boolean =
    northeast.latitude - southwest.latitude < ONE_SPOT_DEGREES &&
        northeast.longitude - southwest.longitude < ONE_SPOT_DEGREES

/** About 10 metres. */
private const val ONE_SPOT_DEGREES = 0.0001
