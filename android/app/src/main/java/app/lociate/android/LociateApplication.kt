package app.lociate.android

import android.app.Application
import android.app.NotificationChannel
import android.app.NotificationManager
import androidx.hilt.work.HiltWorkerFactory
import androidx.work.Configuration
import app.lociate.android.data.remote.api.AuthRepository
import app.lociate.android.data.remote.api.AuthState
import app.lociate.android.data.repository.AccountRepository
import app.lociate.android.data.repository.EntitlementRepository
import app.lociate.android.di.ApplicationScope
import app.lociate.android.service.GeofenceRegistrationWorker
import app.lociate.android.service.GeofenceRegistry
import app.lociate.android.service.PushRegistrationService
import app.lociate.android.service.RecordingDraftStore
import app.lociate.android.service.SyncScheduler
import app.lociate.android.service.SyncWorker
import app.lociate.android.util.CrashReporting
import app.lociate.android.util.SecurePreferences
import app.lociate.android.widget.WidgetRefresher
import dagger.hilt.android.HiltAndroidApp
import javax.inject.Inject
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.filter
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
    lateinit var accountRepository: AccountRepository

    @Inject
    lateinit var syncScheduler: SyncScheduler

    @Inject
    lateinit var entitlements: EntitlementRepository

    @Inject
    lateinit var securePreferences: SecurePreferences

    @Inject
    lateinit var geofenceRegistry: GeofenceRegistry

    @Inject
    lateinit var widgetRefresher: WidgetRefresher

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
        applicationScope.launch {
            // US-330: a deletion that was cut short comes first, or its session would return.
            accountRepository.finishErasure()
            authRepository.restoreAndObserveSession()
        }

        // US-328: which plan the account has. It used to be read only by the paywall.
        applicationScope.launch { entitlements.follow(authRepository.authState) }

        // US-331: gives the signed-in account this phone's push token, or finishes a
        // sign-out that was offline. Waits for a connection.
        pushRegistrationService.requestReconcile()

        // US-219: Android drops geofences on a reboot, a force stop or a permission change
        // and does not say so, so every cold start registers them again.
        geofenceRegistry.assumeLost()
        GeofenceRegistrationWorker.enqueue(this)

        // US-338: notes, the app lock and the position all change what the widget shows.
        applicationScope.launch { widgetRefresher.run() }

        // US-318: a process that died while recording left a file nothing can play.
        applicationScope.launch { recordingDraftStore.deleteOrphans() }

        // US-325: a sign-in or a new plan is the moment to bring the notes together.
        applicationScope.launch {
            combine(authRepository.authState, entitlements.tier, ::Pair)
                .distinctUntilChanged()
                .filter { (auth, _) -> auth is AuthState.Authenticated }
                .collect { syncScheduler.requestSync() }
        }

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

    /** Also renames them after a change of language, which is why it runs every time. */
    private fun createNotificationChannels() {
        fun channel(id: String, name: Int, description: Int, importance: Int) =
            NotificationChannel(id, getString(name), importance).also {
                it.description = getString(description)
            }

        getSystemService(NotificationManager::class.java).createNotificationChannels(
            listOf(
                channel(
                    CHANNEL_GEOFENCE,
                    R.string.channel_nearby,
                    R.string.channel_nearby_description,
                    NotificationManager.IMPORTANCE_HIGH
                ).apply { enableVibration(true) },
                channel(
                    CHANNEL_SHARED,
                    R.string.channel_shared,
                    R.string.channel_shared_description,
                    NotificationManager.IMPORTANCE_DEFAULT
                ),
                channel(
                    CHANNEL_DIGEST,
                    R.string.digest_title,
                    R.string.digest_subtitle,
                    NotificationManager.IMPORTANCE_LOW
                ),
                channel(
                    CHANNEL_RECORDING,
                    R.string.channel_recording,
                    R.string.channel_recording_description,
                    NotificationManager.IMPORTANCE_LOW
                )
            )
        )
    }

    companion object {
        const val CHANNEL_GEOFENCE = "geofence_notifications"
        const val CHANNEL_SHARED = "shared_note_notifications"
        const val CHANNEL_DIGEST = "weekly_summary_notifications"
        const val CHANNEL_RECORDING = "recording_notifications"
    }
}
