package app.lociate.android.data.repository

import android.content.Context
import app.lociate.android.data.local.LociateDatabase
import app.lociate.android.data.remote.api.SyncRepository
import app.lociate.android.service.AlertSettings
import app.lociate.android.service.AudioRecorderService
import app.lociate.android.service.GeofenceService
import app.lociate.android.service.SyncWorker
import app.lociate.android.util.SecurePreferences
import app.lociate.android.widget.WidgetUpdater
import dagger.hilt.android.qualifiers.ApplicationContext
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** Empties the app after the account has been deleted (US-330). */
@Singleton
class LocalDataEraser @Inject constructor(
    @ApplicationContext private val context: Context,
    private val database: LociateDatabase,
    private val geofences: GeofenceService,
    private val syncRepository: SyncRepository,
    private val securePreferences: SecurePreferences,
    private val widgetUpdater: WidgetUpdater,
    private val alertSettings: AlertSettings
) {
    suspend fun erase() = withContext(Dispatchers.IO) {
        SyncWorker.cancelSync(context)
        // A pass still running would write notes back.
        syncRepository.resetWith {
            for (id in database.locusDao().getAllIds()) geofences.removeGeofence(id)
            database.clearAllTables()
            AudioRecorderService.audioDirectory(context).deleteRecursively()
            context.cacheDir.listFiles()?.forEach { it.deleteRecursively() }
            erasePreferences()
        }
        geofences.requestReconcile()
        widgetUpdater.requestUpdate()
    }

    /** All but what belongs to the phone rather than to the account. */
    private fun erasePreferences() {
        val kept = listOf(
            // Only somebody who can open the lock may take it away.
            SecurePreferences.KEY_BIOMETRIC_ENABLED,
            SecurePreferences.KEY_ONBOARDING_COMPLETED
        ).filter { securePreferences.getBoolean(it) }
        securePreferences.clear()
        kept.forEach { securePreferences.putBoolean(it, true) }
        alertSettings.reload()
    }
}
