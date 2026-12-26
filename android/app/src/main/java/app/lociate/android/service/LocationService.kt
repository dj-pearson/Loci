package app.lociate.android.service

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.location.Address
import android.location.Geocoder
import android.location.Location
import android.os.SystemClock
import androidx.core.content.ContextCompat
import com.google.android.gms.location.CurrentLocationRequest
import com.google.android.gms.location.FusedLocationProviderClient
import com.google.android.gms.location.Priority
import com.google.android.gms.tasks.CancellationTokenSource
import java.util.Locale
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.tasks.await
import kotlinx.coroutines.withTimeoutOrNull
import timber.log.Timber

class LocationService(
    private val context: Context,
    private val fusedLocationClient: FusedLocationProviderClient,
    private val ioDispatcher: CoroutineDispatcher = Dispatchers.IO,
    /** Called with every position found, so the widget measures from there (US-338). */
    private val onFix: (latitude: Double, longitude: Double) -> Unit = { _, _ -> }
) {
    private val hasPreciseLocation: Boolean
        get() = isGranted(Manifest.permission.ACCESS_FINE_LOCATION)

    /** Approximate location is enough to pin a note, so either grant counts. */
    val hasLocationPermission: Boolean
        get() = hasPreciseLocation || isGranted(Manifest.permission.ACCESS_COARSE_LOCATION)

    /**
     * Where the device is now, or null when that cannot be established (US-317).
     *
     * A cached fix is used only while it is recent, and precise if precision was
     * granted. Otherwise a new one is requested. If that times out, a cached fix from the
     * last couple of minutes is still better than nothing; anything older is not where
     * the user is standing.
     */
    suspend fun currentLocation(timeoutMs: Long = FIX_TIMEOUT_MS): Location? =
        findCurrent(timeoutMs)?.also { onFix(it.latitude, it.longitude) }

    @SuppressLint("MissingPermission") // Checked first; the catch covers a revoke in between.
    private suspend fun findCurrent(timeoutMs: Long): Location? {
        if (!hasLocationPermission) return null
        return try {
            val cached = fusedLocationClient.lastLocation.await()
            if (cached != null && cached.ageMs() <= MAX_CACHED_AGE_MS && cached.isPreciseEnough()) {
                return cached
            }
            requestFix(timeoutMs) ?: cached?.takeIf { it.ageMs() <= MAX_FALLBACK_AGE_MS }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            Timber.w(e, "Could not get the current location")
            null
        }
    }

    /** The last fix the system has, however old. Good enough to rank places by distance. */
    @SuppressLint("MissingPermission")
    suspend fun lastKnownLocation(): Location? {
        if (!hasLocationPermission) return null
        return try {
            fusedLocationClient.lastLocation.await()
                ?.also { onFix(it.latitude, it.longitude) }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            Timber.w(e, "Could not read the last location")
            null
        }
    }

    /**
     * Street and town for a coordinate, or null when unknown or too slow.
     *
     * Geocoder blocks on a network call, so it never runs on the caller's thread, and the
     * timeout abandons the lookup instead of waiting for it.
     */
    suspend fun reverseGeocode(latitude: Double, longitude: Double): String? {
        val lookup = CoroutineScope(ioDispatcher).async {
            try {
                @Suppress("DEPRECATION")
                Geocoder(context, Locale.getDefault())
                    .getFromLocation(latitude, longitude, 1)
                    ?.firstOrNull()
                    ?.let(::placeName)
            } catch (e: Exception) {
                Timber.w(e, "Reverse geocoding failed")
                null
            }
        }
        return withTimeoutOrNull(GEOCODE_TIMEOUT_MS) { lookup.await() }
    }

    @SuppressLint("MissingPermission")
    private suspend fun requestFix(timeoutMs: Long): Location? {
        val request = CurrentLocationRequest.Builder()
            .setPriority(Priority.PRIORITY_HIGH_ACCURACY)
            .setMaxUpdateAgeMillis(MAX_CACHED_AGE_MS)
            .build()
        val cancellation = CancellationTokenSource()
        return try {
            withTimeoutOrNull(timeoutMs) {
                fusedLocationClient.getCurrentLocation(request, cancellation.token).await()
            }
        } finally {
            // Turns the GPS off after a timeout; does nothing once the task has finished.
            cancellation.cancel()
        }
    }

    private fun Location.ageMs(): Long =
        (SystemClock.elapsedRealtimeNanos() - elapsedRealtimeNanos) / 1_000_000

    /** An approximate grant never gets better than a couple of kilometres. */
    private fun Location.isPreciseEnough(): Boolean =
        !hasPreciseLocation || (hasAccuracy() && accuracy <= MAX_CACHED_ACCURACY_METERS)

    private fun isGranted(permission: String): Boolean =
        ContextCompat.checkSelfPermission(context, permission) == PackageManager.PERMISSION_GRANTED

    companion object {
        const val MAX_CACHED_AGE_MS = 30_000L
        const val MAX_FALLBACK_AGE_MS = 120_000L
        const val MAX_CACHED_ACCURACY_METERS = 50f
        const val FIX_TIMEOUT_MS = 20_000L
        const val GEOCODE_TIMEOUT_MS = 8_000L

        /** Never blank: a rural fix can come back with neither street nor town. */
        internal fun placeName(address: Address): String? {
            val town = address.locality ?: address.subAdminArea ?: address.adminArea
            return listOfNotNull(address.thoroughfare, town)
                .filter { it.isNotBlank() }
                .joinToString(", ")
                .ifEmpty { null }
        }
    }
}
