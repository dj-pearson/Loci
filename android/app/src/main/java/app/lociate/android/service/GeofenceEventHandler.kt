package app.lociate.android.service

import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import app.lociate.android.LociateApplication
import app.lociate.android.R
import app.lociate.android.di.ApplicationScope
import app.lociate.android.domain.model.Locus
import app.lociate.android.domain.repository.LocusRepository
import app.lociate.android.ui.MainActivity
import app.lociate.android.util.DeepLinkValidator
import app.lociate.android.widget.WidgetUpdater
import dagger.hilt.EntryPoint
import dagger.hilt.InstallIn
import dagger.hilt.android.qualifiers.ApplicationContext
import dagger.hilt.components.SingletonComponent
import java.time.Instant
import java.time.ZoneId
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.first
import timber.log.Timber

/** Acts on what [GeofenceBroadcastReceiver] receives (US-320). */
@Singleton
class GeofenceEventHandler @Inject constructor(
    @ApplicationContext private val context: Context,
    private val locusRepository: LocusRepository,
    private val geofenceService: GeofenceService,
    private val registry: GeofenceRegistry,
    private val widgetUpdater: WidgetUpdater,
    private val alertSettings: AlertSettings
) {
    /**
     * The user came back to these notes. Each is checked first: it may be gone by now.
     * During quiet hours the reminder waits until they end (US-335).
     */
    suspend fun onEntered(locusIds: List<String>, now: Long = System.currentTimeMillis()) {
        val preferences = alertSettings.preferences.value
        if (!preferences.isEnabled) {
            // One that was still registered. This takes it away.
            geofenceService.requestReconcile()
            return
        }
        val zone = ZoneId.systemDefault()
        val isQuiet = preferences.quietHours.contains(Instant.ofEpochMilli(now), zone)
        var hasHeld = false
        for (id in locusIds) {
            val locus = locusRepository.getById(id)
            if (locus == null || locus.isArchived) {
                geofenceService.removeGeofence(id)
                continue
            }
            if (!ReminderRule.shouldNotify(locus, registry.lastNotifiedAt(id), now)) continue
            if (isQuiet) {
                registry.hold(id, now)
                hasHeld = true
            } else if (notify(locus)) {
                registry.markNotified(id, now)
            }
        }
        if (hasHeld) scheduleRelease(preferences.quietHours, now, zone)
    }

    /** Shows what quiet hours held back, or waits longer if they were extended meanwhile. */
    suspend fun releaseHeld(now: Long = System.currentTimeMillis()) {
        val held = registry.held().keys
        if (held.isEmpty()) return
        val preferences = alertSettings.preferences.value
        val zone = ZoneId.systemDefault()
        if (preferences.isEnabled &&
            preferences.quietHours.contains(Instant.ofEpochMilli(now), zone)
        ) {
            scheduleRelease(preferences.quietHours, now, zone)
            return
        }
        for (id in held) {
            // First, so that a crash cannot make the same reminder ring twice.
            registry.release(listOf(id))
            onEntered(listOf(id), now)
        }
    }

    private fun scheduleRelease(quietHours: QuietHours, now: Long, zone: ZoneId) {
        val end = quietHours.nextEnd(Instant.ofEpochMilli(now), zone)
        HeldAlertsWorker.schedule(context, delayMs = end.toEpochMilli() - now)
    }

    /** Applies a change of [AlertSettings] to what is registered and to what is waiting. */
    fun onSettingsChanged() {
        geofenceService.requestReconcile()
        val held = registry.held().keys
        if (held.isEmpty()) return
        if (alertSettings.preferences.value.isEnabled) {
            HeldAlertsWorker.schedule(context, delayMs = 0)
        } else {
            registry.release(held)
        }
    }

    /** The Archive button on the reminder. */
    suspend fun archive(locusId: String) {
        locusRepository.archive(locusId)
        NotificationManagerCompat.from(context).cancel(locusId.hashCode())
    }

    /** The user moved far enough for a different set of notes to be the nearest. */
    suspend fun onLeftRefreshArea(latitude: Double?, longitude: Double?) {
        if (latitude != null && longitude != null) {
            widgetUpdater.onLocationChanged(latitude, longitude)
        }
        // It only fires on the way out, so it has to be set again around the new spot.
        registry.markPending(listOf(GeofenceTarget.REFRESH_AREA_ID))
        geofenceService.requestReconcile()
    }

    /** Play Services reports an error after dropping the geofences, not before. */
    fun onError(code: Int) {
        Timber.w("Geofences are no longer active: error $code")
        registry.assumeLost()
        geofenceService.requestReconcile()
    }

    /** @return false when notifications are off, so the reminder does not count as given. */
    private suspend fun notify(locus: Locus): Boolean {
        val manager = NotificationManagerCompat.from(context)
        if (!manager.areNotificationsEnabled()) return false

        val id = locus.id.toString()
        val openNote = PendingIntent.getActivity(
            context,
            id.hashCode(),
            Intent(context, MainActivity::class.java).apply {
                action = Intent.ACTION_VIEW
                putExtra(DeepLinkValidator.EXTRA_LOCUS_ID, id)
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
            },
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        // Another member's note is only theirs to archive.
        val archiveNote = NoteActionReceiver.archiveIntent(context, id)
            .takeUnless { locusRepository.observeIsSharedByOther(id).first() }
        fun NotificationCompat.Builder.withActions() = apply {
            addAction(0, context.getString(R.string.nearby_action_view), openNote)
            if (archiveNote != null) {
                addAction(0, context.getString(R.string.archive_locus), archiveNote)
            }
        }

        val generic = builder(context.getString(R.string.nearby_notification_title))
            .withActions()
            .build()
        val place = locus.locationName?.takeIf { it.isNotBlank() }
        val title = place?.let { context.getString(R.string.nearby_notification_title_at, it) }
            ?: context.getString(R.string.nearby_notification_title)

        val notification = builder(title)
            .withActions()
            .setContentIntent(openNote)
            .setAutoCancel(true)
            // The place stays off a locked screen; the public version says only that there
            // is a note.
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
            .setPublicVersion(generic)
            .build()
        return try {
            manager.notify(id.hashCode(), notification)
            true
        } catch (e: SecurityException) {
            Timber.w(e, "Notification permission was revoked")
            false
        }
    }

    private fun builder(title: String) =
        NotificationCompat.Builder(context, LociateApplication.CHANNEL_GEOFENCE)
            .setSmallIcon(R.drawable.ic_notification)
            .setColor(ContextCompat.getColor(context, R.color.brand))
            .setContentTitle(title)
            .setContentText(context.getString(R.string.nearby_notification_body))
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setVibrate(longArrayOf(0, 250, 100, 250))
}

/** A manifest receiver is created by Android, so it looks its dependencies up. */
@EntryPoint
@InstallIn(SingletonComponent::class)
interface GeofenceEntryPoint {
    fun geofenceEventHandler(): GeofenceEventHandler

    @ApplicationScope
    fun applicationScope(): CoroutineScope
}
