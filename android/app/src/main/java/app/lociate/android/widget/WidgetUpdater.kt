package app.lociate.android.widget

import android.content.Context
import androidx.glance.appwidget.updateAll
import app.lociate.android.util.SecurePreferences
import dagger.hilt.android.qualifiers.ApplicationContext
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import timber.log.Timber

/**
 * Feeds the widget (US-213).
 *
 * Two responsibilities, kept together because they always happen as a pair: store
 * the coordinate the widget reads, and ask Glance to recompose. The iOS widget gets
 * the equivalent through the App Group plus
 * `WidgetCenter.shared.reloadAllTimelines()`.
 */
@Singleton
class WidgetUpdater @Inject constructor(
    @ApplicationContext private val context: Context,
    private val securePreferences: SecurePreferences,
) {
    private val _location = MutableStateFlow<Pair<Double, Double>?>(null)

    /** The latest coordinate recorded by this process. */
    val location: StateFlow<Pair<Double, Double>?> = _location.asStateFlow()

    private val _version = MutableStateFlow(0)

    /**
     * Goes up with every update. A widget that is still composed since the last one is not
     * asked for its content again, so it watches this instead.
     */
    val version: StateFlow<Int> = _version.asStateFlow()

    /**
     * Records the device's latest coordinate.
     *
     * Stored as a string because [SecurePreferences] has no double accessor, and
     * kept in encrypted preferences rather than a plain file — a coordinate is
     * location data, and any app that could read it would learn where the user is.
     */
    fun recordLocation(latitude: Double, longitude: Double) {
        securePreferences.putString(WidgetDataSource.KEY_LAST_LATITUDE, latitude.toString())
        securePreferences.putString(WidgetDataSource.KEY_LAST_LONGITUDE, longitude.toString())
        _location.value = latitude to longitude
    }

    /** The coordinate last recorded, or null if there has never been one. */
    fun lastRecordedLocation(): Pair<Double, Double>? {
        val latitude = securePreferences.getString(WidgetDataSource.KEY_LAST_LATITUDE)
        val longitude = securePreferences.getString(WidgetDataSource.KEY_LAST_LONGITUDE)
        return (latitude?.toDoubleOrNull() ?: return null) to
            (longitude?.toDoubleOrNull() ?: return null)
    }

    /**
     * Asks every placed widget to recompose.
     *
     * Suspending and failure-tolerant: a widget refresh must never take down the
     * caller, which is usually a save flow the user is waiting on.
     */
    suspend fun requestUpdate() {
        _version.update { it + 1 }
        try {
            NearbyLociWidget().updateAll(context)
        } catch (e: Exception) {
            Timber.w(e, "Widget update failed")
        }
    }

    /** Convenience for the common case: new coordinate, then refresh. */
    suspend fun onLocationChanged(latitude: Double, longitude: Double) {
        recordLocation(latitude, longitude)
        requestUpdate()
    }
}
