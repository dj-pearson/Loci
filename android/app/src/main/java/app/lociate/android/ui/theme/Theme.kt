package app.lociate.android.ui.theme

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.ColorScheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Shapes
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.unit.dp

/**
 * The identity, shared with the icon and lociate.app: ink on map paper, one brand blue, and
 * a red that only ever means "recording" or "this is destructive".
 *
 * These are the only colours in the app apart from the ten in LocusCategory. Everything else
 * comes from [MaterialTheme.colorScheme]. The wallpaper is not used: it would replace the one
 * colour people know the app by. `res/values/colors.xml` repeats the two that Android needs
 * before Compose has started.
 */
internal object Palette {
    val Ink = Color(0xFF0F1B33)
    val InkSoft = Color(0xFF44546F)
    val Paper = Color(0xFFF3F6FA)
    val Line = Color(0xFFCCD6E4)
    val Water = Color(0xFFD5E3F7)
    val Blue = Color(0xFF2563EB)
    val BlueNight = Color(0xFF7AA2FF)
    val Signal = Color(0xFFC9341F)
    val SignalNight = Color(0xFFFF8F7A)

    val Night = Color(0xFF0B1426)
}

internal val LightColors = lightColorScheme(
    primary = Palette.Blue,
    onPrimary = Color.White,
    primaryContainer = Palette.Water,
    onPrimaryContainer = Palette.Ink,
    inversePrimary = Palette.BlueNight,
    secondary = Palette.InkSoft,
    onSecondary = Color.White,
    secondaryContainer = Palette.Water,
    onSecondaryContainer = Palette.Ink,
    tertiary = Palette.InkSoft,
    onTertiary = Color.White,
    tertiaryContainer = Palette.Water,
    onTertiaryContainer = Palette.Ink,
    background = Palette.Paper,
    onBackground = Palette.Ink,
    surface = Palette.Paper,
    onSurface = Palette.Ink,
    surfaceVariant = Color(0xFFE3EAF3),
    onSurfaceVariant = Palette.InkSoft,
    surfaceTint = Palette.Blue,
    surfaceBright = Color.White,
    surfaceDim = Color(0xFFDDE5EF),
    surfaceContainerLowest = Color.White,
    surfaceContainerLow = Color.White,
    surfaceContainer = Color.White,
    surfaceContainerHigh = Color.White,
    surfaceContainerHighest = Color(0xFFE3EAF3),
    inverseSurface = Palette.Ink,
    inverseOnSurface = Palette.Paper,
    error = Palette.Signal,
    onError = Color.White,
    errorContainer = Color(0xFFFBE3DE),
    onErrorContainer = Color(0xFF6E1A0D),
    outline = Color(0xFF6B7A94),
    outlineVariant = Palette.Line
)

internal val DarkColors = darkColorScheme(
    primary = Palette.BlueNight,
    onPrimary = Palette.Ink,
    primaryContainer = Color(0xFF223B6E),
    onPrimaryContainer = Color(0xFFE4ECFB),
    inversePrimary = Palette.Blue,
    secondary = Color(0xFFAAB8CF),
    onSecondary = Palette.Ink,
    secondaryContainer = Color(0xFF223B6E),
    onSecondaryContainer = Color(0xFFE4ECFB),
    tertiary = Color(0xFFAAB8CF),
    onTertiary = Palette.Ink,
    tertiaryContainer = Color(0xFF223B6E),
    onTertiaryContainer = Color(0xFFE4ECFB),
    background = Palette.Night,
    onBackground = Color(0xFFE8EEF8),
    surface = Palette.Night,
    onSurface = Color(0xFFE8EEF8),
    surfaceVariant = Color(0xFF293A59),
    onSurfaceVariant = Color(0xFFAAB8CF),
    surfaceTint = Palette.BlueNight,
    surfaceBright = Color(0xFF293A59),
    surfaceDim = Palette.Night,
    surfaceContainerLowest = Color(0xFF070E1C),
    surfaceContainerLow = Color(0xFF14203A),
    surfaceContainer = Color(0xFF14203A),
    surfaceContainerHigh = Color(0xFF1B2946),
    surfaceContainerHighest = Color(0xFF293A59),
    inverseSurface = Palette.Paper,
    inverseOnSurface = Palette.Ink,
    error = Palette.SignalNight,
    onError = Color(0xFF3B0C04),
    errorContainer = Color(0xFF5E1B0F),
    onErrorContainer = Color(0xFFFFDDD6),
    outline = Color(0xFF7D8DA9),
    outlineVariant = Color(0xFF2E3F5F)
)

/** Small for things inside a card, medium for a card, extra large for sheets and dialogs. */
private val LociateShapes = Shapes(
    extraSmall = RoundedCornerShape(8.dp),
    small = RoundedCornerShape(10.dp),
    medium = RoundedCornerShape(14.dp),
    large = RoundedCornerShape(16.dp),
    extraLarge = RoundedCornerShape(24.dp)
)

@Composable
fun LociateTheme(
    darkTheme: Boolean = isSystemInDarkTheme(),
    content: @Composable () -> Unit
) {
    MaterialTheme(
        colorScheme = if (darkTheme) DarkColors else LightColors,
        typography = LociateTypography,
        shapes = LociateShapes,
        content = content
    )
}

/** For the few colours that have a light and a dark version outside the scheme. */
internal val ColorScheme.isDark: Boolean get() = surface.luminance() < 0.5f
