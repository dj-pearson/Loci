package app.lociate.android.service

import app.lociate.android.util.SecurePreferences
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json

/**
 * Remembers which geofences are registered and when each note last rang (US-320).
 *
 * Play Services cannot list an app's geofences, so without this a stale one could never be
 * found and removed. Encrypted, because the signatures are places the user saved.
 */
@Singleton
class GeofenceRegistry @Inject constructor(private val securePreferences: SecurePreferences) {

    /** Id to signature. A blank signature means the geofence may or may not be active. */
    @Synchronized
    fun registered(): Map<String, String> = read(KEY_REGISTERED)

    /**
     * Records ids about to be registered. Written first, so a process that dies between
     * the request and its result still knows there may be something to remove.
     */
    @Synchronized
    fun markPending(ids: Collection<String>) =
        write(KEY_REGISTERED, registered() + ids.associateWith { "" })

    @Synchronized
    fun markRegistered(targets: Collection<GeofenceTarget>) =
        write(KEY_REGISTERED, registered() + targets.associate { it.id to it.signature })

    @Synchronized
    fun markRemoved(ids: Collection<String>) {
        write(KEY_REGISTERED, registered() - ids.toSet())
        write(KEY_NOTIFIED, read<Long>(KEY_NOTIFIED) - ids.toSet())
    }

    /**
     * Forgets where the other notes were and when they rang. An id whose removal failed stays
     * without its place, so that the next reconcile can still remove it.
     */
    @Synchronized
    fun forgetAllBut(ids: Set<String>) {
        write(KEY_REGISTERED, registered().mapValues { (id, place) -> if (id in ids) place else "" })
        write(KEY_NOTIFIED, read<Long>(KEY_NOTIFIED).filterKeys { it in ids })
        write(KEY_HELD, held().filterKeys { it in ids })
    }

    /** Notes the user came back to during quiet hours, with the time of the visit. */
    @Synchronized
    fun held(): Map<String, Long> = read(KEY_HELD)

    @Synchronized
    fun hold(id: String, now: Long) = write(KEY_HELD, held() + (id to now))

    @Synchronized
    fun release(ids: Collection<String>) = write(KEY_HELD, held() - ids.toSet())

    /**
     * Android may have dropped every registration (a reboot, a force stop, location turned
     * off). The next reconcile registers them all again.
     */
    @Synchronized
    fun assumeLost() = markPending(registered().keys)

    @Synchronized
    fun lastNotifiedAt(id: String): Long? = read<Long>(KEY_NOTIFIED)[id]

    @Synchronized
    fun markNotified(id: String, now: Long) =
        write(KEY_NOTIFIED, read<Long>(KEY_NOTIFIED) + (id to now))

    private inline fun <reified V> read(key: String): Map<String, V> =
        securePreferences.getString(key)?.let { stored ->
            try {
                Json.decodeFromString<Map<String, V>>(stored)
            } catch (e: IllegalArgumentException) {
                null
            }
        }.orEmpty()

    private inline fun <reified V> write(key: String, value: Map<String, V>) =
        securePreferences.putString(key, Json.encodeToString(value))

    companion object {
        private const val KEY_REGISTERED = "geofences_registered"
        private const val KEY_NOTIFIED = "geofences_notified"
        private const val KEY_HELD = "geofences_held"

        /** Everything this stores. */
        val KEYS = setOf(KEY_REGISTERED, KEY_NOTIFIED, KEY_HELD)
    }
}
