package app.lociate.android.service

import android.app.Notification
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import androidx.lifecycle.LifecycleService
import androidx.lifecycle.lifecycleScope
import app.lociate.android.LociateApplication
import app.lociate.android.R
import app.lociate.android.ui.MainActivity
import dagger.hilt.android.AndroidEntryPoint
import javax.inject.Inject
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import timber.log.Timber

/**
 * Keeps the microphone alive while the app is in the background (US-318).
 *
 * Android silences a background app's microphone unless a visible service of this type is
 * running. The service does not record: it shows the notification for as long as
 * [AudioRecorderService.isRecording] is true and then ends itself, so no code path can
 * stop the recording and leave the notification behind.
 */
@AndroidEntryPoint
class RecordingForegroundService : LifecycleService() {

    @Inject
    lateinit var audioRecorder: AudioRecorderService

    private var watcher: Job? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        super.onStartCommand(intent, flags, startId)

        if (intent?.action == ACTION_STOP) {
            audioRecorder.requestStop()
            return START_NOT_STICKY
        }

        try {
            ServiceCompat.startForeground(
                this,
                NOTIFICATION_ID,
                buildNotification(),
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
                } else {
                    0
                }
            )
        } catch (e: Exception) {
            // Refused when the app left the screen in the same instant. The recording
            // continues for as long as Android allows without the service.
            Timber.w(e, "Could not enter the foreground")
            stopSelf()
            return START_NOT_STICKY
        }

        if (watcher == null) {
            watcher = lifecycleScope.launch {
                audioRecorder.isRecording.first { !it }
                ServiceCompat.stopForeground(
                    this@RecordingForegroundService,
                    ServiceCompat.STOP_FOREGROUND_REMOVE
                )
                stopSelf()
            }
        }
        return START_NOT_STICKY
    }

    private fun buildNotification(): Notification {
        val open = PendingIntent.getActivity(
            this,
            0,
            Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val stop = PendingIntent.getService(
            this,
            0,
            Intent(this, RecordingForegroundService::class.java).setAction(ACTION_STOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        return NotificationCompat.Builder(this, LociateApplication.CHANNEL_RECORDING)
            .setSmallIcon(R.drawable.ic_notification)
            .setColor(ContextCompat.getColor(this, R.color.brand))
            .setContentTitle(getString(R.string.recording_notification_title))
            .setContentText(getString(R.string.recording_notification_body))
            .setContentIntent(open)
            .addAction(0, getString(R.string.stop_recording), stop)
            .setUsesChronometer(true)
            .setOngoing(true)
            .setSilent(true)
            .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
            .build()
    }

    companion object {
        const val ACTION_STOP = "app.lociate.android.STOP_RECORDING"
        const val NOTIFICATION_ID = 2

        /** Call right after recording starts, while the screen is still visible. */
        fun start(context: Context) {
            try {
                ContextCompat.startForegroundService(
                    context,
                    Intent(context, RecordingForegroundService::class.java)
                )
            } catch (e: IllegalStateException) {
                Timber.w(e, "Recording without a foreground service")
            }
        }
    }
}
