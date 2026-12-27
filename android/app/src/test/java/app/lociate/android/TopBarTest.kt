package app.lociate.android

import android.app.Application
import androidx.activity.ComponentActivity
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.unit.Density
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.lociate.android.ui.component.BackTopBar
import app.lociate.android.ui.theme.LociateTheme
import com.google.common.truth.Truth.assertWithMessage
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** US-341: Material's bar has a fixed height and sliced the second line of a title. */
@RunWith(AndroidJUnit4::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(application = Application::class, qualifiers = "w320dp-h568dp-xhdpi")
class TopBarTest {

    @get:Rule
    val compose = createAndroidComposeRule<ComponentActivity>()

    @Test
    fun aTitleIsShownWholeAtTwiceTheTextSize() {
        val titles = listOf(
            R.string.sign_in_title, R.string.sign_up_title, R.string.reset_password_title,
            R.string.new_password_title, R.string.reminders_title, R.string.household_create,
            R.string.household_join, R.string.security_audit_log, R.string.licenses_title,
            R.string.archived_title, R.string.data_title, R.string.paywall_title,
            R.string.search_title, R.string.review_title, R.string.note_title,
            R.string.place_picker_title
        ).map { compose.activity.getString(it) } + "The Montgomery-Richardson family home"
        var title by mutableStateOf("")
        compose.setContent {
            val density = LocalDensity.current
            CompositionLocalProvider(LocalDensity provides Density(density.density, 2f)) {
                LociateTheme { BackTopBar(title, onBack = {}) }
            }
        }
        for (text in titles) {
            title = text
            compose.waitForIdle()
            val node = compose.onNodeWithText(text).fetchSemanticsNode()
            val layouts = mutableListOf<TextLayoutResult>()
            node.config.getOrNull(SemanticsActions.GetTextLayoutResult)!!.action!!(layouts)
            val layout = layouts.single()
            assertWithMessage("$text: cut off").that(layout.hasVisualOverflow).isFalse()
            // What is left of the text inside the bar and the screen.
            assertWithMessage("$text: visible height").that(node.boundsInWindow.height)
                .isAtLeast(layout.size.height.toFloat())
        }
    }
}
