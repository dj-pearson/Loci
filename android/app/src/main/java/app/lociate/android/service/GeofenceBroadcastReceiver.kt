package app.lociate.android.service

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import com.google.android.gms.location.Geofence
import com.google.android.gms.location.GeofencingEvent
import dagger.hilt.android.EntryPointAccessors
import kotlinx.coroutines.launch
import timber.log.Timber

/** Unpacks a geofence event and hands it to [GeofenceEventHandler]. */
class GeofenceBroadcastReceiver : BroadcastReceiver() {

    override fun onReceive(context: Context, intent: Intent) {
        val event = GeofencingEvent.fromIntent(intent) ?: return
        val dependencies = EntryPointAccessors.fromApplication(
            context.applicationContext,
            GeofenceEntryPoint::class.java
        )
        val handler = dependencies.geofenceEventHandler()

        if (event.hasError()) {
            handler.onError(event.errorCode)
            return
        }

        val ids = event.triggeringGeofences.orEmpty().map { it.requestId }
        val location = event.triggeringLocation
        // Reading the notes takes longer than onReceive may, so the broadcast is held open.
        // Null only when called outside a real broadcast.
        val pending: PendingResult? = goAsync()
        dependencies.applicationScope().launch {
            try {
                when (event.geofenceTransition) {
                    Geofence.GEOFENCE_TRANSITION_ENTER -> handler.onEntered(ids)
                    Geofence.GEOFENCE_TRANSITION_EXIT ->
                        if (GeofenceTarget.REFRESH_AREA_ID in ids) {
                            handler.onLeftRefreshArea(location?.latitude, location?.longitude)
                        }
                }
            } catch (e: Exception) {
                Timber.e(e, "Could not handle a geofence event")
            } finally {
                pending?.finish()
            }
        }
    }
}
