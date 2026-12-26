package app.lociate.android.service

import app.lociate.android.domain.model.Locus
import app.lociate.android.util.AppConstants
import app.lociate.android.util.HaversineDistance
import java.util.Locale

/** One region to monitor. */
data class GeofenceTarget(
    val id: String,
    val latitude: Double,
    val longitude: Double,
    val radiusMeters: Float
) {
    val isRefreshArea: Boolean get() = id == REFRESH_AREA_ID

    /** Changes whenever the region does, so a moved note is registered again. */
    val signature: String
        get() = "%.5f,%.5f,%.0f".format(Locale.ROOT, latitude, longitude, radiusMeters)

    companion object {
        /** Not a UUID, so it can never be mistaken for a note. */
        const val REFRESH_AREA_ID = "refresh-area"
    }
}

/** What has to change to get from the registered geofences to the wanted ones. */
data class GeofencePlan(val remove: Set<String>, val add: List<GeofenceTarget>)

/** The decisions behind geofence registration, free of Play Services (US-320). */
object GeofenceReconciler {

    /**
     * The regions to monitor from a position: the nearest notes and, when there are more
     * notes than slots, an area around the user. Leaving that area means a note that was
     * left out may now be closer than one that is monitored.
     */
    fun targets(
        loci: List<Locus>,
        fromLatitude: Double?,
        fromLongitude: Double?
    ): List<GeofenceTarget> {
        val nearest = GeofenceSelection.select(
            loci,
            fromLatitude,
            fromLongitude,
            AppConstants.MAX_NOTE_GEOFENCES
        )
        val notes = nearest.map {
            GeofenceTarget(
                it.id.toString(),
                it.latitude,
                it.longitude,
                AppConstants.GEOFENCE_RADIUS_METERS
            )
        }
        val someLeftOut = loci.count { !it.isArchived } > nearest.size
        if (!someLeftOut || fromLatitude == null || fromLongitude == null) return notes

        // Halfway to the farthest monitored note: until then every note left out is still
        // at least that far away.
        val farthest = nearest.maxOf {
            HaversineDistance.calculate(fromLatitude, fromLongitude, it.latitude, it.longitude)
        }
        val radius = (farthest / 2).coerceIn(MIN_REFRESH_RADIUS, MAX_REFRESH_RADIUS)
        return notes + GeofenceTarget(
            GeofenceTarget.REFRESH_AREA_ID,
            fromLatitude,
            fromLongitude,
            radius.toFloat()
        )
    }

    /** @param registered id to signature; a blank signature means it may not be active. */
    fun plan(registered: Map<String, String>, wanted: List<GeofenceTarget>) = GeofencePlan(
        remove = registered.keys - wanted.map { it.id }.toSet(),
        add = wanted.filter { registered[it.id] != it.signature }
    )

    private const val MIN_REFRESH_RADIUS = 300.0
    private const val MAX_REFRESH_RADIUS = 10_000.0
}

/** Whether entering a note's area is worth a notification (US-320). */
object ReminderRule {

    /** @param locus null when the note was deleted. */
    fun shouldNotify(locus: Locus?, lastNotifiedAt: Long?, now: Long): Boolean {
        if (locus == null || locus.isArchived || locus.deletedAt != null) return false
        if (now - locus.createdAt.toEpochMilli() < AppConstants.NEW_NOTE_QUIET_MS) return false
        return lastNotifiedAt == null || now - lastNotifiedAt >= AppConstants.REMINDER_COOLDOWN_MS
    }
}
