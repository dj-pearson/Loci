package app.lociate.android.ui.component

import androidx.compose.foundation.Canvas
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.unit.dp

/** The last few seconds of sound, newest on the right. Red, as everything that records is. */
@Composable
fun AudioWaveform(
    amplitude: Float,
    modifier: Modifier = Modifier
) {
    val color = MaterialTheme.colorScheme.error
    val amplitudes = remember { FloatArray(BARS) }

    amplitudes.copyInto(amplitudes, destinationOffset = 0, startIndex = 1)
    amplitudes[BARS - 1] = amplitude.coerceIn(0f, 1f)

    Canvas(modifier = modifier) {
        val step = size.width / BARS
        val stroke = step * 0.5f
        amplitudes.forEachIndexed { index, level ->
            val height = (level * (size.height - stroke)).coerceAtLeast(1.dp.toPx())
            val x = step * (index + 0.5f)
            drawLine(
                color = color,
                start = Offset(x, center.y - height / 2),
                end = Offset(x, center.y + height / 2),
                strokeWidth = stroke,
                cap = StrokeCap.Round
            )
        }
    }
}

private const val BARS = 48
