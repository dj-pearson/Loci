package app.lociate.android.ui.component

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.material3.ColorScheme
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.Dp
import app.lociate.android.domain.model.LocusCategory
import app.lociate.android.ui.theme.Palette
import app.lociate.android.ui.theme.isDark

/** The category's symbol on its colour. The symbol is what tells two similar colours apart. */
@Composable
fun CategoryBadge(
    category: LocusCategory,
    size: Dp,
    shape: Shape,
    modifier: Modifier = Modifier,
    /** Null where the category is named in text next to it. */
    contentDescription: String? = stringResource(category.label)
) {
    val scheme = MaterialTheme.colorScheme
    Box(
        modifier = modifier
            .size(size)
            .clip(shape)
            .background(category.tint(scheme)),
        contentAlignment = Alignment.Center
    ) {
        Icon(
            imageVector = category.icon,
            contentDescription = contentDescription,
            tint = category.symbolColor(scheme),
            modifier = Modifier.size(size * 0.55f)
        )
    }
}

/** The category's colour in this theme. For symbols and fills; its name is set in onSurface. */
internal fun LocusCategory.tint(scheme: ColorScheme): Color = if (scheme.isDark) nightColor else color

/** What is drawn on top of [tint]. */
internal fun LocusCategory.symbolColor(scheme: ColorScheme): Color =
    if (scheme.isDark) Palette.Ink else Color.White
