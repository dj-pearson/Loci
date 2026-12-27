package app.lociate.android.util

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.content.ContextCompat
import dagger.hilt.android.qualifiers.ApplicationContext
import javax.inject.Inject
import javax.inject.Singleton

/** The one place that answers "is this granted", with the per-version rules applied. */
@Singleton
class AppPermissions @Inject constructor(@ApplicationContext private val context: Context) {

    val hasMicrophone: Boolean get() = isGranted(Manifest.permission.RECORD_AUDIO)

    /** Precise location. Geofences need it; pinning a note does not. */
    val hasPreciseLocation: Boolean get() = isGranted(Manifest.permission.ACCESS_FINE_LOCATION)

    /** Precise or approximate. */
    val hasLocation: Boolean
        get() = hasPreciseLocation || isGranted(Manifest.permission.ACCESS_COARSE_LOCATION)

    /** Before Android 10 there was no separate permission: foreground access covered it. */
    val hasBackgroundLocation: Boolean
        get() = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            isGranted(Manifest.permission.ACCESS_BACKGROUND_LOCATION)
        } else {
            hasLocation
        }

    /** Before Android 13 notifications needed no runtime permission. */
    val hasNotifications: Boolean
        get() = Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU ||
            isGranted(Manifest.permission.POST_NOTIFICATIONS)

    /** Everything a "you're near a note" reminder depends on. */
    val canDeliverReminders: Boolean
        get() = hasPreciseLocation && hasBackgroundLocation && hasNotifications

    private fun isGranted(permission: String): Boolean =
        ContextCompat.checkSelfPermission(context, permission) == PackageManager.PERMISSION_GRANTED

    companion object {
        /** Android 12+ ignores a fine request that does not ask for coarse as well. */
        val LOCATION = listOf(
            Manifest.permission.ACCESS_FINE_LOCATION,
            Manifest.permission.ACCESS_COARSE_LOCATION
        )
    }
}
