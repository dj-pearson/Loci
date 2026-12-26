package app.lociate.android.ui.screen.reminders

import android.content.Context
import androidx.lifecycle.ViewModel
import app.lociate.android.service.AlertPreferences
import app.lociate.android.service.AlertSettings
import app.lociate.android.service.GeofenceEventHandler
import app.lociate.android.service.GeofenceRegistrationWorker
import app.lociate.android.util.AppPermissions
import dagger.hilt.android.lifecycle.HiltViewModel
import dagger.hilt.android.qualifiers.ApplicationContext
import javax.inject.Inject
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/** What stands between the user and a reminder. */
enum class ReminderStep { LOCATION, BACKGROUND, NOTIFICATIONS }

data class RemindersState(
    val hasPreciseLocation: Boolean,
    val hasBackgroundLocation: Boolean,
    val hasNotifications: Boolean
) {
    /**
     * The next permission to ask for. Background comes after foreground because Android
     * refuses it otherwise, and Play requires the disclosure to be on screen first.
     */
    val nextStep: ReminderStep?
        get() = when {
            !hasPreciseLocation -> ReminderStep.LOCATION
            !hasBackgroundLocation -> ReminderStep.BACKGROUND
            !hasNotifications -> ReminderStep.NOTIFICATIONS
            else -> null
        }

    val canRegisterGeofences: Boolean get() = hasPreciseLocation && hasBackgroundLocation
}

/** Permission setup for proximity reminders (US-314). */
@HiltViewModel
class RemindersViewModel @Inject constructor(
    private val appPermissions: AppPermissions,
    private val alertSettings: AlertSettings,
    private val eventHandler: GeofenceEventHandler,
    @ApplicationContext private val appContext: Context
) : ViewModel() {

    private val _state = MutableStateFlow(read())
    val state: StateFlow<RemindersState> = _state.asStateFlow()

    val alerts: StateFlow<AlertPreferences> = alertSettings.preferences

    fun setAlerts(preferences: AlertPreferences) {
        alertSettings.set(preferences)
        eventHandler.onSettingsChanged()
    }

    /** Call on resume and after each request: the user may have changed it in settings. */
    fun refresh() {
        val previous = _state.value
        val current = read()
        _state.value = current
        // Registration was refused while the permission was missing and is not retried.
        if (current.canRegisterGeofences && !previous.canRegisterGeofences) {
            GeofenceRegistrationWorker.enqueue(appContext)
        }
    }

    private fun read() = RemindersState(
        hasPreciseLocation = appPermissions.hasPreciseLocation,
        hasBackgroundLocation = appPermissions.hasBackgroundLocation,
        hasNotifications = appPermissions.hasNotifications
    )
}
