package app.lociate.android.ui.component

import androidx.compose.ui.platform.UriHandler
import timber.log.Timber

/** Opens a web page. A phone without a browser is no reason to crash. */
fun UriHandler.openLink(url: String) {
    try {
        openUri(url)
    } catch (e: IllegalArgumentException) {
        Timber.w(e, "Nothing can open this link")
    }
}
