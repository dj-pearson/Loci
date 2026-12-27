package app.lociate.android.ui.theme

import androidx.compose.material3.Typography
import androidx.compose.ui.text.ExperimentalTextApi
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontVariation
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.em
import androidx.compose.ui.unit.sp
import app.lociate.android.R

@OptIn(ExperimentalTextApi::class)
private fun overpass(weight: FontWeight) = Font(
    R.font.overpass,
    weight,
    variationSettings = FontVariation.Settings(FontVariation.weight(weight.weight))
)

/**
 * Overpass descends from the lettering on US road signs, and lociate.app is set in it. Here
 * it carries the titles. Text to read and to tap stays in the phone's own font, which the
 * user may have chosen, and which has every script.
 */
private val Overpass = FontFamily(
    overpass(FontWeight.SemiBold),
    overpass(FontWeight.Bold),
    overpass(FontWeight.ExtraBold)
)

private fun title(size: Int, line: Int, weight: FontWeight = FontWeight.Bold) = TextStyle(
    fontFamily = Overpass,
    fontWeight = weight,
    fontSize = size.sp,
    lineHeight = line.sp,
    letterSpacing = (-0.01).em
)

private fun text(size: Int, line: Int, weight: FontWeight = FontWeight.Normal) = TextStyle(
    fontWeight = weight,
    fontSize = size.sp,
    lineHeight = line.sp
)

val LociateTypography = Typography(
    displayLarge = title(40, 46, FontWeight.ExtraBold),
    displayMedium = title(36, 42, FontWeight.ExtraBold),
    displaySmall = title(34, 40, FontWeight.ExtraBold),
    headlineLarge = title(32, 38, FontWeight.ExtraBold),
    headlineMedium = title(26, 32, FontWeight.ExtraBold),
    headlineSmall = title(24, 30),
    titleLarge = title(21, 28),
    titleMedium = text(17, 23, FontWeight.Medium),
    titleSmall = text(15, 20, FontWeight.Medium),
    bodyLarge = text(17, 25),
    bodyMedium = text(15, 21),
    bodySmall = text(13, 18),
    labelLarge = text(15, 20, FontWeight.Medium),
    labelMedium = text(13, 17, FontWeight.Medium),
    labelSmall = text(12, 16, FontWeight.Medium)
)

/** The words of one note, on the two screens that are about them. */
val NoteTextStyle = text(20, 29)
