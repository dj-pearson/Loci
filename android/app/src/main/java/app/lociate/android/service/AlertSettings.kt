package app.lociate.android.service

import app.lociate.android.util.SecurePreferences
import java.time.Instant
import java.time.ZoneId
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/** The hours in which nothing rings. Minutes of the day; the end is not part of it. */
data class QuietHours(
    val isEnabled: Boolean = true,
    val startMinute: Int = 22 * 60,
    val endMinute: Int = 7 * 60
) {
    /** An evening start and a morning end make a window that crosses midnight. */
    fun contains(now: Instant, zone: ZoneId): Boolean {
        val minute = now.atZone(zone).let { it.hour * 60 + it.minute }
        return isEnabled && if (startMinute <= endMinute) {
            minute in startMinute until endMinute
        } else {
            minute >= startMinute || minute < endMinute
        }
    }

    /** The first end of the window after [now]. */
    fun nextEnd(now: Instant, zone: ZoneId): Instant {
        val local = now.atZone(zone)
        fun endOn(day: Long) = local.toLocalDate().plusDays(day)
            .atTime(endMinute / 60, endMinute % 60)
            .atZone(zone)
            .toInstant()
        return endOn(0).takeIf { it > now } ?: endOn(1)
    }
}

data class AlertPreferences(val isEnabled: Boolean = true, val quietHours: QuietHours = QuietHours())

/** What the user chose about place alerts (US-335). The defaults are the ones on iOS. */
@Singleton
class AlertSettings @Inject constructor(private val securePreferences: SecurePreferences) {

    private val _preferences = MutableStateFlow(read())
    val preferences: StateFlow<AlertPreferences> = _preferences.asStateFlow()

    fun set(preferences: AlertPreferences) {
        with(securePreferences) {
            putBoolean(KEY_ENABLED, preferences.isEnabled)
            putBoolean(KEY_QUIET, preferences.quietHours.isEnabled)
            putInt(KEY_QUIET_START, preferences.quietHours.startMinute)
            putInt(KEY_QUIET_END, preferences.quietHours.endMinute)
        }
        _preferences.value = preferences
    }

    /** Call after the stored preferences were cleared from under this. */
    fun reload() {
        _preferences.value = read()
    }

    private fun read(): AlertPreferences {
        val default = AlertPreferences()
        return AlertPreferences(
            isEnabled = securePreferences.getBoolean(KEY_ENABLED, default.isEnabled),
            quietHours = QuietHours(
                securePreferences.getBoolean(KEY_QUIET, default.quietHours.isEnabled),
                securePreferences.getInt(KEY_QUIET_START, default.quietHours.startMinute),
                securePreferences.getInt(KEY_QUIET_END, default.quietHours.endMinute)
            )
        )
    }

    companion object {
        private const val KEY_ENABLED = "alerts_enabled"
        private const val KEY_QUIET = "alerts_quiet_enabled"
        private const val KEY_QUIET_START = "alerts_quiet_start"
        private const val KEY_QUIET_END = "alerts_quiet_end"

        /** Everything this stores. */
        val KEYS = setOf(KEY_ENABLED, KEY_QUIET, KEY_QUIET_START, KEY_QUIET_END)
    }
}
