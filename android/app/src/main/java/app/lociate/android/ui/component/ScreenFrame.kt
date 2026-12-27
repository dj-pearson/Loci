package app.lociate.android.ui.component

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp

/**
 * A screen with a way back (US-341). The app draws behind the system bars, and each screen
 * pads its own content: the bar for the status bar, the body for the sides.
 */
@Composable
fun ScreenFrame(title: String, onBack: () -> Unit, content: @Composable ColumnScope.() -> Unit) {
    Column(modifier = Modifier.fillMaxSize()) {
        BackTopBar(title = title, onBack = onBack)
        Column(modifier = Modifier.fillMaxSize().padSides(), content = content)
    }
}

/** Lines a text button's label up with the text above it, past the button's own padding. */
internal fun Modifier.alignTextButton() = offset(x = (-12).dp)

/** A [ScreenFrame] to read or fill in. Scrolls clear of the keyboard and the system bar. */
@Composable
fun ScrollingScreen(
    title: String,
    onBack: () -> Unit,
    spacing: Dp = 16.dp,
    content: @Composable ColumnScope.() -> Unit
) {
    ScreenFrame(title, onBack) {
        Column(
            modifier = Modifier
                .align(Alignment.CenterHorizontally)
                .readableWidth()
                .imePadding()
                .verticalScroll(rememberScrollState())
                .navigationBarsPadding()
                .padding(start = 24.dp, end = 24.dp, top = 8.dp, bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(spacing),
            content = content
        )
    }
}

/** Around a list that fills the screen, so its last row can be scrolled above the system bar. */
@Composable
fun listPadding(all: Dp = 8.dp): PaddingValues = PaddingValues(
    top = all,
    bottom = all + WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()
)

/** Past a navigation bar or a camera at the side of a phone held sideways. */
@Composable
fun Modifier.padSides(): Modifier =
    windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal))

/** Lines stay readable on a tablet or an unfolded phone. */
fun Modifier.readableWidth(): Modifier = widthIn(max = 600.dp).fillMaxWidth()
