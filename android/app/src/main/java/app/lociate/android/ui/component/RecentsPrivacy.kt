package app.lociate.android.ui.component

import android.annotation.SuppressLint
import android.app.Activity
import android.os.Build
import android.view.WindowManager

/**
 * Blanks this activity's preview in the app switcher (US-323), which otherwise shows
 * whatever was on screen before the lock came down.
 *
 * Before Android 13 the only way is FLAG_SECURE, which also blocks the user's own
 * screenshots, so newer versions use the narrower call.
 */
@SuppressLint("NewApi") // Guarded by the parameter, which tests set to an older version.
fun Activity.setHiddenFromRecents(hidden: Boolean, sdk: Int = Build.VERSION.SDK_INT) {
    if (sdk >= Build.VERSION_CODES.TIRAMISU) {
        setRecentsScreenshotEnabled(!hidden)
    } else if (hidden) {
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
    } else {
        window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
    }
}
