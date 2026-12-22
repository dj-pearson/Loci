package app.lociate.android

import android.app.Application
import android.app.NotificationChannel
import android.app.NotificationManager
import androidx.hilt.work.HiltWorkerFactory
import androidx.work.Configuration
import app.lociate.android.data.remote.api.AuthRepository
import app.lociate.android.data.repository.EntitlementRepository
import app.lociate.android.di.ApplicationScope
import app.lociate.android.service.GeofenceRegistrationWorker
import app.lociate.android.service.GeofenceRegistry
import app.lociate.android.service.PushRegistrationService
import app.lociate.android.service.RecordingDraftStore
import app.lociate.android.service.SyncWorker
import app.lociate.android.util.CrashReporting
import app.lociate.android.util.SecurePreferences
import dagger.hilt.android.HiltAndroidApp
import javax.inject.Inject
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch
import timber.log.Timber

@HiltAndroidApp
class LociateApplication : Application(), Configuration.Provider {

    @Inject
    lateinit var workerFactory: HiltWorkerFactory

    @Inject
    lateinit var pushRegistrationService: PushRegistrationService

    @Inject
    lateinit var authRepository: AuthRepository

    @Inject
    lateinit var entitlements: EntitlementRepository

    @Inject
    lateinit var securePreferences: SecurePreferences

    @Inject
    lateinit var geofenceRegistry: GeofenceRegistry

    @Inject
    lateinit var recordingDraftStore: RecordingDraftStore

    @Inject
    @ApplicationScope
    lateinit var applicationScope: CoroutineScope

    /**
     * US-311: WorkManager reads this on first use. Without the Hilt factory it looks for
     * a (Context, WorkerParameters) constructor, which neither worker has, and every sync
     * and geofence job failed. The manifest removes the default initializer, which would
     * otherwise run before this is available.
     */
    override val workManagerConfiguration: Configuration
        get() = Configuration.Builder().setWorkerFactory(workerFactory).build()

    override fun onCreate() {
        super.onCreate()

        if (BuildConfig.DEBUG) {
            Timber.plant(Timber.DebugTree())
        }

        // US-199: first, so a crash anywhere in the rest of startup is reported.
        CrashReporting.initialize(this)
        reportSecureStorageFailure()

        createNotificationChannels()

        // US-312: off the main thread because it reads the encrypted session.
        applicationScope.launch { authRepository.restoreAndObserveSession() }

        // US-328: which plan the account has. It used to be read only by the paywall.
        applicationScope.launch { entitlements.follow(authRepository.authState) }

        // US-197: request the FCM token and flush anything queued from a previous
        // session that could not reach the server. Off the main thread — this does
        // network I/O and must not delay first frame.
        if (BuildConfig.FCM_ENABLED) {
            applicationScope.launch {
                pushRegistrationService.registerForPush()
                pushRegistrationService.syncPendingToken()
            }
        } else {
            Timber.i("FCM disabled in this build — no google-services.json")
        }

        // US-219: Android drops geofences on a reboot, a force stop or a permission change
        // and does not say so, so every cold start registers them again.
        geofenceRegistry.assumeLost()
        GeofenceRegistrationWorker.enqueue(this)

        // US-318: a process that died while recording left a file nothing can play.
        applicationScope.launch { recordingDraftStore.deleteOrphans() }

        // US-194: the sync worker was never scheduled either, so even a working
        // upload would only have run on an explicit pull-to-refresh.
        SyncWorker.schedulePeriodicSync(this)
    }

    /** US-313: the store opens during injection, too early to report anything itself. */
    private fun reportSecureStorageFailure() {
        val failure = securePreferences.openFailure ?: return
        CrashReporting.captureException(
            failure,
            mapOf("secure_storage" to securePreferences.storageState.name)
        )
    }

    private fun createNotificationChannels() {
        val manager = getSystemService(NotificationManager::class.java)

        val geofenceChannel = NotificationChannel(
            CHANNEL_GEOFENCE,
            "Nearby Loci",
            NotificationManager.IMPORTANCE_HIGH
        ).apply {
            description = "Notifications when you return to a saved location"
            enableVibration(true)
        }

        val syncChannel = NotificationChannel(
            CHANNEL_SYNC,
            "Sync Status",
            NotificationManager.IMPORTANCE_LOW
        ).apply {
            description = "Background sync progress"
        }

        val recordingChannel = NotificationChannel(
            CHANNEL_RECORDING,
            "Recording",
            NotificationManager.IMPORTANCE_LOW
        ).apply {
            description = "Active voice recording indicator"
        }

        manager.createNotificationChannels(
            listOf(geofenceChannel, syncChannel, recordingChannel)
        )
    }

    companion object {
        const val CHANNEL_GEOFENCE = "geofence_notifications"
        const val CHANNEL_SYNC = "sync_notifications"
        const val CHANNEL_RECORDING = "recording_notifications"
    }
}
