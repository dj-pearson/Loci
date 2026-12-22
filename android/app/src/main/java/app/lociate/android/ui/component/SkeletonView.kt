package app.lociate.android.ui.component

import android.animation.ValueAnimator
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import app.lociate.android.R

/** Rows the shape of [NoteRow] while the notes are being read. */
@Composable
fun SkeletonLocusList(count: Int = 5) {
    val animates = remember { ValueAnimator.areAnimatorsEnabled() }
    val pulse by rememberInfiniteTransition(label = "skeleton").animateFloat(
        initialValue = 1f,
        targetValue = if (animates) 0.5f else 1f,
        animationSpec = infiniteRepeatable(tween(durationMillis = 900), RepeatMode.Reverse),
        label = "skeleton"
    )
    val loading = stringResource(R.string.loading)
    Column(
        modifier = Modifier
            .semantics { contentDescription = loading }
            .graphicsLayer { alpha = pulse }
    ) {
        repeat(count) { SkeletonRow() }
    }
}

@Composable
private fun SkeletonRow() {
    Surface(
        shape = MaterialTheme.shapes.medium,
        color = MaterialTheme.colorScheme.surfaceContainerLow,
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp, vertical = 4.dp)
    ) {
        Row(
            modifier = Modifier.padding(16.dp),
            horizontalArrangement = Arrangement.spacedBy(12.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Block(Modifier.size(44.dp))
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Line(fraction = 0.7f, height = 16.dp)
                Line(fraction = 0.9f, height = 12.dp)
                Line(fraction = 0.4f, height = 12.dp)
            }
        }
    }
}

@Composable
private fun Line(fraction: Float, height: Dp) = Block(Modifier.fillMaxWidth(fraction).height(height))

@Composable
private fun Block(modifier: Modifier) {
    Column(
        modifier
            .clip(MaterialTheme.shapes.extraSmall)
            .background(MaterialTheme.colorScheme.surfaceContainerHighest)
    ) {}
}
