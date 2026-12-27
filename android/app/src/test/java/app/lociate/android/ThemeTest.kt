package app.lociate.android

import android.app.Application
import android.content.Context
import androidx.compose.material3.ColorScheme
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.graphics.toArgb
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.lociate.android.domain.model.LocusCategory
import app.lociate.android.ui.component.symbolColor
import app.lociate.android.ui.component.tint
import app.lociate.android.ui.theme.DarkColors
import app.lociate.android.ui.theme.LightColors
import app.lociate.android.ui.theme.Palette
import app.lociate.android.ui.theme.isDark
import com.google.common.truth.Truth.assertThat
import com.google.common.truth.Truth.assertWithMessage
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/** US-340 and US-341: every colour can be read, and the XML copies match the theme. */
@RunWith(AndroidJUnit4::class)
@Config(application = Application::class)
class ThemeTest {

    private val schemes = mapOf("light" to LightColors, "dark" to DarkColors)

    private fun contrast(a: Color, b: Color): Float {
        val (dark, light) = listOf(a.luminance(), b.luminance()).sorted()
        return (light + 0.05f) / (dark + 0.05f)
    }

    /** Every colour text is set in, with every surface it is set on. */
    private fun ColorScheme.textPairs(): Map<String, Pair<Color, Color>> {
        val plain = mapOf(
            "background" to background,
            "surface" to surface,
            "surfaceContainerLowest" to surfaceContainerLowest,
            "surfaceContainerLow" to surfaceContainerLow,
            "surfaceContainer" to surfaceContainer,
            "surfaceContainerHigh" to surfaceContainerHigh
        )
        val text = mapOf(
            "onSurface" to onSurface,
            "onSurfaceVariant" to onSurfaceVariant,
            "onBackground" to onBackground,
            "primary" to primary,
            "error" to error
        )
        val onPlain = plain.flatMap { (surfaceName, surface) ->
            text.map { (name, color) -> "$name on $surfaceName" to (color to surface) }
        }
        return onPlain.toMap() + mapOf(
            "offline banner" to (onSurfaceVariant to surfaceContainerHighest),
            "surface variant" to (onSurfaceVariant to surfaceVariant),
            "button" to (onPrimary to primary),
            "highlighted" to (onPrimaryContainer to primaryContainer),
            "selected note" to (onSurface to primaryContainer),
            "selected note, details" to (onSurfaceVariant to primaryContainer),
            "secondary" to (onSecondary to secondary),
            "secondary container" to (onSecondaryContainer to secondaryContainer),
            "tertiary" to (onTertiary to tertiary),
            "tertiary container" to (onTertiaryContainer to tertiaryContainer),
            "destructive button" to (onError to error),
            "error card" to (onErrorContainer to errorContainer),
            "snackbar" to (inverseOnSurface to inverseSurface),
            "snackbar action" to (inversePrimary to inverseSurface),
            "stop button" to (Color.White to Palette.Signal)
        )
    }

    @Test
    fun textIsReadableOnEverySurface() {
        for ((theme, scheme) in schemes) {
            for ((name, pair) in scheme.textPairs()) {
                assertWithMessage("$theme: $name").that(contrast(pair.first, pair.second)).isAtLeast(4.5f)
            }
        }
    }

    @Test
    fun allTenCategoriesAreReadableInBothThemes() {
        assertThat(LocusCategory.entries).hasSize(10)
        for ((theme, scheme) in schemes) {
            for (category in LocusCategory.entries) {
                val tint = category.tint(scheme)
                assertWithMessage("$theme: symbol of $category")
                    .that(contrast(category.symbolColor(scheme), tint)).isAtLeast(4.5f)
                // On its own in a chip, where WCAG asks 3:1 of a symbol.
                for (surface in listOf(scheme.surfaceContainerLow, scheme.primaryContainer, scheme.surface)) {
                    assertWithMessage("$theme: $category on a surface")
                        .that(contrast(tint, surface)).isAtLeast(3f)
                }
            }
        }
    }

    @Test
    fun controlsStandOutFromWhatIsBehindThem() {
        for ((theme, scheme) in schemes) {
            assertWithMessage("$theme: outline").that(contrast(scheme.outline, scheme.surface)).isAtLeast(3f)
            assertWithMessage("$theme: button").that(contrast(scheme.primary, scheme.surface)).isAtLeast(3f)
        }
        assertThat(LightColors.isDark).isFalse()
        assertThat(DarkColors.isDark).isTrue()
    }

    @Test
    fun theColoursBeforeComposeStartsAreTheThemes() {
        for ((qualifier, scheme) in mapOf("+notnight" to LightColors, "+night" to DarkColors)) {
            RuntimeEnvironment.setQualifiers(qualifier)
            val context = ApplicationProvider.getApplicationContext<Context>()
            assertThat(context.getColor(R.color.brand)).isEqualTo(scheme.primary.toArgb())
            assertThat(context.getColor(R.color.window_background)).isEqualTo(scheme.background.toArgb())
            assertThat(context.getColor(R.color.window_text)).isEqualTo(scheme.onSurface.toArgb())
        }
    }

    @Test
    fun theWindowIsDarkAtNightAndItsStatusBarIconsAreLight() {
        for ((qualifier, isNight) in mapOf("+notnight" to false, "+night" to true)) {
            RuntimeEnvironment.setQualifiers(qualifier)
            val theme = ApplicationProvider.getApplicationContext<Context>().resources.newTheme()
            theme.applyStyle(R.style.Theme_Lociate, true)
            val values = theme.obtainStyledAttributes(
                intArrayOf(android.R.attr.windowBackground, android.R.attr.windowLightStatusBar)
            )
            assertThat(Color(values.getColor(0, 0)).luminance() < 0.5f).isEqualTo(isNight)
            assertThat(values.getBoolean(1, isNight)).isEqualTo(!isNight)
            values.recycle()
        }
    }
}
