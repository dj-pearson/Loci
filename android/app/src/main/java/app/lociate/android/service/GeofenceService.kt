package app.lociate.android.service

import android.annotation.SuppressLint
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import app.lociate.android.domain.model.Locus
import app.lociate.android.util.AppPermissions
import com.google.android.gms.location.Geofence
import com.google.android.gms.location.GeofencingClient
import com.google.android.gms.location.GeofencingRequest
import dagger.hilt.android.qualifiers.ApplicationContext
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.tasks.await
import timber.log.Timber

@Singleton
class GeofenceService @Inject constructor(
    @ApplicationContext private val context: Context,
    private val geofencingClient: GeofencingClient,
    private val appPermissions: AppPermissions,
    private val registry: GeofenceRegistry
) {
    private val geofencePendingIntent: PendingIntent by lazy {
        val intent = Intent(context, GeofenceBroadcastReceiver::class.java).apply {
            action = "app.lociate.android.GEOFENCE_EVENT"
        }
        PendingIntent.getBroadcast(
            context,
            0,
            intent,
            // Mutable because Play Services adds the event to it. The intent names its
            // component, so nothing else can receive it.
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE
        )
    }

    /** Queues [reconcile]. Cheap to call after anything that changes which notes should ring. */
    fun requestReconcile() = GeofenceRegistrationWorker.enqueue(context)

    /**
     * Makes the registered geofences match [loci]: removes what is no longer wanted, then
     * adds what is missing (US-320).
     *
     * Waits for Play Services and throws when it refuses, so the caller can retry.
     *
     * @param fromLatitude / [fromLongitude] the device's position, for nearest-first
     *   selection. See [GeofenceSelection].
     */
    @SuppressLint("MissingPermission") // canRegister checks it.
    suspend fun reconcile(loci: List<Locus>, fromLatitude: Double?, fromLongitude: Double?) {
        if (!canRegister) {
            // Android dropped them along with the permission.
            Timber.w("Geofences need precise and background location")
            registry.assumeLost()
            return
        }

        val plan = GeofenceReconciler.plan(
            registered = registry.registered(),
            wanted = GeofenceReconciler.targets(loci, fromLatitude, fromLongitude)
        )

        // First, or the additions could go over the platform's limit.
        if (plan.remove.isNotEmpty()) {
            geofencingClient.removeGeofences(plan.remove.toList()).await()
            registry.markRemoved(plan.remove)
        }
        if (plan.add.isNotEmpty()) {
            registry.markPending(plan.add.map { it.id })
            geofencingClient.addGeofences(requestFor(plan.add), geofencePendingIntent).await()
            registry.markRegistered(plan.add)
        }
        Timber.d("Geofences: ${plan.add.size} added, ${plan.remove.size} removed")
    }

    /** Best effort: an id that stays registered is removed by the next [reconcile]. */
    suspend fun removeGeofence(locusId: String) {
        if (locusId !in registry.registered()) return
        try {
            geofencingClient.removeGeofences(listOf(locusId)).await()
            registry.markRemoved(listOf(locusId))
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            Timber.w(e, "Could not remove a geofence")
        }
    }

    private val canRegister: Boolean
        get() = appPermissions.hasPreciseLocation && appPermissions.hasBackgroundLocation

    companion object {
        /**
         * No initial trigger: registering must not ring for a note the user is already
         * standing at, which is every note they have just recorded.
         */
        internal fun requestFor(targets: List<GeofenceTarget>): GeofencingRequest =
            GeofencingRequest.Builder()
                .setInitialTrigger(0)
                .addGeofences(targets.map(::geofenceFor))
                .build()

        private fun geofenceFor(target: GeofenceTarget): Geofence = Geofence.Builder()
            .setRequestId(target.id)
            .setCircularRegion(target.latitude, target.longitude, target.radiusMeters)
            .setExpirationDuration(Geofence.NEVER_EXPIRE)
            .setTransitionTypes(
                if (target.isRefreshArea) {
                    Geofence.GEOFENCE_TRANSITION_EXIT
                } else {
                    Geofence.GEOFENCE_TRANSITION_ENTER
                }
            )
            .build()
    }
}
