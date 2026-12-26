package app.lociate.android.data.repository

import android.content.Context
import androidx.room.withTransaction
import app.lociate.android.data.local.LociateDatabase
import app.lociate.android.data.remote.api.SyncRepository
import app.lociate.android.service.AlertSettings
import app.lociate.android.service.AudioRecorderService
import app.lociate.android.service.GeofenceRegistry
import app.lociate.android.service.GeofenceService
import app.lociate.android.service.PushRegistrationService
import app.lociate.android.service.SyncWorker
import app.lociate.android.util.SecurePreferences
import app.lociate.android.widget.WidgetUpdater
import dagger.hilt.android.qualifiers.ApplicationContext
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** Takes a deleted account off this phone (US-330). */
@Singleton
class LocalDataEraser @Inject constructor(
    @ApplicationContext private val context: Context,
    private val database: LociateDatabase,
    private val geofences: GeofenceService,
    private val geofenceRegistry: GeofenceRegistry,
    private val syncRepository: SyncRepository,
    private val securePreferences: SecurePreferences,
    private val widgetUpdater: WidgetUpdater,
    private val alertSettings: AlertSettings
) {
    /**
     * Removes the account's notes, those without an owner, those its household brought here,
     * and everything else the app remembers. Notes that another account recorded on this phone
     * stay, with their recordings, their place alerts and whatever they still have to send.
     *
     * Each step works from what is left, so a run that was cut short can be repeated.
     *
     * @param userId `public.users.id` of the deleted account. Null when it never had one here:
     *   then no note on this phone is known to be its own.
     * @param deletedAt a note without an owner that is newer than this came afterwards, and stays.
     */
    suspend fun erase(userId: String?, deletedAt: Long) = withContext(Dispatchers.IO) {
        SyncWorker.cancelSync(context)
        // A pass still running would write notes back.
        syncRepository.resetWith {
            val loci = database.locusDao()
            val known = loci.getAllIds().toSet()
            database.withTransaction {
                loci.deleteForAccount(userId, deletedAt)
                database.householdDao().replaceHousehold(null)
                database.householdDao().clearUserProfile()
                database.auditLogDao().clear()
            }
            val kept = loci.getAllIncludingDeleted()
            // Also gives the space back, so that nothing can be read from the file.
            if (kept.isEmpty()) database.clearAllTables()

            val keptIds = kept.map { it.id }.toSet()
            for (id in known + geofenceRegistry.registered().keys - keptIds) {
                geofences.removeGeofence(id)
            }
            val recordings = kept.map { it.audioFilePath }.toSet()
            AudioRecorderService.audioDirectory(context).listFiles()
                ?.filter { it.path !in recordings }
                ?.forEach { it.deleteRecursively() }
            context.cacheDir.listFiles()?.forEach { it.deleteRecursively() }

            geofenceRegistry.forgetAllBut(keptIds)
            erasePreferences(keptOwners = kept.mapNotNull { it.ownerUserId }.toSet())
        }
        geofences.requestReconcile()
        widgetUpdater.requestUpdate()
    }

    /** All but what belongs to the phone, or to the accounts whose notes stay. */
    private fun erasePreferences(keptOwners: Set<String>) {
        val kept = mutableSetOf(
            // Only somebody who can open the lock may take it away.
            SecurePreferences.KEY_BIOMETRIC_ENABLED,
            SecurePreferences.KEY_ONBOARDING_COMPLETED,
            // Until all of this is done.
            AccountRepository.KEY_PENDING_ERASURE
        )
        if (keptOwners.isNotEmpty()) {
            kept += GeofenceRegistry.KEYS
            // How the remaining alerts ring was somebody's choice.
            kept += AlertSettings.KEYS
            // An account that signed out offline may still be sending to this phone.
            kept += PushRegistrationService.KEY_IS_TOKEN_STALE
            // Names the recordings of deleted notes that the server still has.
            if (syncRepository.stateOwner() in keptOwners) kept += SyncRepository.KEY_STATE
        }
        securePreferences.clearExcept(kept)
        alertSettings.reload()
    }
}
