package app.lociate.android.ui.screen.record

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.LocationOn
import androidx.compose.material3.Button
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import app.lociate.android.R
import app.lociate.android.ui.component.BackTopBar
import app.lociate.android.ui.component.padSides
import com.google.android.gms.maps.model.CameraPosition
import com.google.android.gms.maps.model.LatLng
import com.google.maps.android.compose.ComposeMapColorScheme
import com.google.maps.android.compose.GoogleMap
import com.google.maps.android.compose.MapUiSettings
import com.google.maps.android.compose.rememberCameraPositionState

/** Places a note by hand: the map moves under a fixed pin (US-317). */
@Composable
internal fun PlacePicker(
    start: Pair<Double, Double>?,
    onPicked: (latitude: Double, longitude: Double) -> Unit,
    onCancel: () -> Unit
) {
    val camera = rememberCameraPositionState {
        position = if (start != null) {
            CameraPosition.fromLatLngZoom(LatLng(start.first, start.second), STREET_ZOOM)
        } else {
            CameraPosition.fromLatLngZoom(LatLng(0.0, 0.0), WORLD_ZOOM)
        }
    }

    Column(modifier = Modifier.fillMaxSize()) {
        BackTopBar(title = stringResource(R.string.place_picker_title), onBack = onCancel)
        Box(modifier = Modifier.weight(1f)) {
            GoogleMap(
                modifier = Modifier.fillMaxSize(),
                cameraPositionState = camera,
                uiSettings = MapUiSettings(mapToolbarEnabled = false),
                mapColorScheme = ComposeMapColorScheme.FOLLOW_SYSTEM
            )
            Icon(
                imageVector = Icons.Default.LocationOn,
                contentDescription = null,
                tint = MaterialTheme.colorScheme.primary,
                // Raised so the tip of the pin, not its middle, is at the map's centre.
                modifier = Modifier
                    .align(Alignment.Center)
                    .size(PIN_SIZE)
                    .offset(y = -PIN_SIZE * PIN_TIP)
            )
        }
        Column(
            modifier = Modifier.padSides().navigationBarsPadding().padding(24.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            Text(
                text = stringResource(R.string.place_picker_body),
                style = MaterialTheme.typography.bodyLarge
            )
            Button(
                onClick = { camera.position.target.let { onPicked(it.latitude, it.longitude) } },
                // From the opening view of the whole world a pin would be meaningless.
                enabled = camera.position.zoom >= MIN_PICK_ZOOM,
                modifier = Modifier.fillMaxWidth()
            ) {
                Text(stringResource(R.string.place_picker_confirm))
            }
        }
    }
}

private const val STREET_ZOOM = 17f
private const val WORLD_ZOOM = 1f
private const val MIN_PICK_ZOOM = 12f
private val PIN_SIZE = 48.dp

/** The icon's tip is at 22 of 24 units, so 10/24 of its size below the middle. */
private const val PIN_TIP = 10f / 24f
