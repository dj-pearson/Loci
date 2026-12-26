package app.lociate.android.ui.component

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Mic
import androidx.compose.material.icons.filled.Stop
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import app.lociate.android.R
import app.lociate.android.ui.theme.Palette

/**
 * The button the app is about: a microphone in brand blue, a stop sign in red.
 *
 * @param elevation only where the button floats over other content.
 */
@Composable
fun RecordButton(
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    isRecording: Boolean = false,
    size: Dp = 72.dp,
    elevation: Dp = 0.dp
) {
    val scheme = MaterialTheme.colorScheme
    val fill by animateColorAsState(
        targetValue = if (isRecording) Palette.Signal else scheme.primary,
        label = "record fill"
    )
    Surface(
        onClick = onClick,
        shape = CircleShape,
        color = fill,
        contentColor = if (isRecording) Color.White else scheme.onPrimary,
        shadowElevation = elevation,
        modifier = modifier.size(size).semantics { role = Role.Button }
    ) {
        Box(contentAlignment = Alignment.Center) {
            Icon(
                imageVector = if (isRecording) Icons.Default.Stop else Icons.Default.Mic,
                contentDescription = stringResource(
                    if (isRecording) R.string.stop_recording else R.string.record_button_label
                ),
                modifier = Modifier.size(size * 0.44f)
            )
        }
    }
}

/**
 * [RecordButton] with the sound waves of the app icon beside it. While recording they move
 * outwards with the voice, so it is clear at a glance that something is being heard.
 */
@Composable
fun RecordButtonWithWaves(
    isRecording: Boolean,
    amplitude: Float,
    onClick: () -> Unit,
    modifier: Modifier = Modifier
) {
    // Follows the voice, so it is short and has no rhythm of its own.
    val level by animateFloatAsState(
        targetValue = if (isRecording) amplitude.coerceIn(0f, 1f) else 0f,
        animationSpec = tween(durationMillis = 90),
        label = "record level"
    )
    val waves by animateColorAsState(
        targetValue = if (isRecording) {
            MaterialTheme.colorScheme.error
        } else {
            MaterialTheme.colorScheme.primary
        },
        label = "record waves"
    )
    Box(modifier = modifier.size(width = 224.dp, height = 120.dp), Alignment.Center) {
        Canvas(Modifier.fillMaxSize()) {
            wave(radius = 62.dp + 10.dp * level, color = waves.copy(alpha = 0.75f))
            wave(radius = 82.dp + 22.dp * level, color = waves.copy(alpha = 0.4f))
        }
        RecordButton(onClick = onClick, isRecording = isRecording, size = 96.dp)
    }
}

/** The same arc on both sides of the centre. */
private fun DrawScope.wave(radius: Dp, color: Color) {
    val r = radius.toPx()
    for (start in listOf(-WAVE_DEGREES / 2, 180 - WAVE_DEGREES / 2)) {
        drawArc(
            color = color,
            startAngle = start,
            sweepAngle = WAVE_DEGREES,
            useCenter = false,
            topLeft = Offset(center.x - r, center.y - r),
            size = Size(r * 2, r * 2),
            style = Stroke(width = 5.dp.toPx(), cap = StrokeCap.Round)
        )
    }
}

private const val WAVE_DEGREES = 56f
