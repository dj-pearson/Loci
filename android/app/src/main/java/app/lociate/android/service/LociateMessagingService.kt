package app.lociate.android.service

import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Intent
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import app.lociate.android.LociateApplication
import app.lociate.android.R
import app.lociate.android.ui.MainActivity
import app.lociate.android.util.DeepLinkValidator
import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage
import dagger.hilt.android.AndroidEntryPoint
import javax.inject.Inject
import timber.log.Timber

/**
 * Receives Firebase Cloud Messaging payloads (US-197).
 *
 * Android had no push transport at all before this, so household-share
 * notifications and the weekly digest reached iOS devices only.
 */
@AndroidEntryPoint
class LociateMessagingService : FirebaseMessagingService() {

    @Inject
    lateinit var pushRegistrationService: PushRegistrationService

    @Inject
    lateinit var syncScheduler: SyncScheduler

    override fun onNewToken(token: String) {
        // FCM rotates tokens (app restore, data clear, reinstall). Without this the
        // server keeps a token that silently stops delivering.
        Timber.d("FCM token rotated")
        pushRegistrationService.requestReconcile()
    }

    override fun onMessageReceived(message: RemoteMessage) {
        // Data-only payloads let the client build the notification, so the channel,
        // deep link, and copy match the local geofence notifications exactly.
        val data = message.data
        val title = data["title"] ?: message.notification?.title ?: return
        val body = data["body"] ?: message.notification?.body ?: ""
        val locusId = data["locus_id"]

        // Gets the shared note, so it is usually here before the notification is tapped.
        if (locusId != null) syncScheduler.requestSync()

        sendNotification(title = title, body = body, locusId = locusId)
    }

    private fun sendNotification(title: String, body: String, locusId: String?) {
        // Validate before trusting: a push payload is remote input, and an
        // unvalidated id would flow straight into an Intent extra.
        val safeLocusId = locusId?.let { candidate ->
            val uri = android.net.Uri.parse("lociate://locus/$candidate")
            DeepLinkValidator.extractLocusIdFromUri(uri)
        }

        val intent = Intent(this, MainActivity::class.java).apply {
            action = Intent.ACTION_VIEW
            if (safeLocusId != null) putExtra(DeepLinkValidator.EXTRA_LOCUS_ID, safeLocusId)
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }

        val pendingIntent = PendingIntent.getActivity(
            this,
            safeLocusId?.hashCode() ?: 0,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        // The payload has no type. A share always names its note, the summary never does.
        val isSummary = locusId == null
        val channel = if (isSummary) {
            LociateApplication.CHANNEL_DIGEST
        } else {
            LociateApplication.CHANNEL_SHARED
        }
        val notification = NotificationCompat.Builder(this, channel)
            .setSmallIcon(R.drawable.ic_notification)
            .setColor(ContextCompat.getColor(this, R.color.brand))
            .setContentTitle(title)
            .setContentText(body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(body))
            .setPriority(
                if (isSummary) {
                    NotificationCompat.PRIORITY_LOW
                } else {
                    NotificationCompat.PRIORITY_DEFAULT
                }
            )
            .setAutoCancel(true)
            .setContentIntent(pendingIntent)
            .build()

        getSystemService(NotificationManager::class.java)
            .notify(safeLocusId?.hashCode() ?: NOTIFICATION_ID_DIGEST, notification)
    }

    companion object {
        /** Fixed id so successive digests replace rather than stack. */
        private const val NOTIFICATION_ID_DIGEST = 1
    }
}
