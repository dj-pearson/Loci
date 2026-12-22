package app.lociate.android.ui.component

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Icon
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.unit.Dp
import app.lociate.android.domain.model.LocusCategory

/** The category's symbol on its colour. The symbol is what tells two similar colours apart. */
@Composable
fun CategoryBadge(
    category: LocusCategory,
    size: Dp,
    shape: Shape,
    modifier: Modifier = Modifier,
    /** Null where the category is named in text next to it. */
    contentDescription: String? = category.displayName
) {
    Box(
        modifier = modifier
            .size(size)
            .clip(shape)
            .background(category.color),
        contentAlignment = Alignment.Center
    ) {
        Icon(
            imageVector = category.icon,
            contentDescription = contentDescription,
            tint = category.onColor,
            modifier = Modifier.size(size / 2)
        )
    }
}

/** White on the dark category colours and near-black on the light ones. */
internal val LocusCategory.onColor: Color
    get() = if (contrast(Color.White, color) >= contrast(INK, color)) Color.White else INK

private val INK = Color(0xFF0F1B33)

private fun contrast(a: Color, b: Color): Float {
    val (light, dark) = listOf(a.luminance(), b.luminance()).sortedDescending()
    return (light + 0.05f) / (dark + 0.05f)
}
