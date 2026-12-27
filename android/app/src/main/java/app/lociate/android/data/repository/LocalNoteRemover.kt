package app.lociate.android.data.repository

import android.content.Context
import app.lociate.android.data.local.dao.LocusDao
import app.lociate.android.data.local.entity.LocusEntity
import app.lociate.android.service.AudioRecorderService
import app.lociate.android.service.GeofenceService
import app.lociate.android.widget.WidgetUpdater
import dagger.hilt.android.qualifiers.ApplicationContext
import java.io.File
import javax.inject.Inject
import javax.inject.Singleton

/** Removes notes from this phone completely: the row, the recording and the reminder. */
@Singleton
class LocalNoteRemover @Inject constructor(
    @ApplicationContext private val context: Context,
    private val locusDao: LocusDao,
    private val geofenceService: GeofenceService,
    private val widgetUpdater: WidgetUpdater
) {
    suspend fun remove(notes: List<LocusEntity>) {
        if (notes.isEmpty()) return
        for (note in notes) {
            locusDao.deleteById(note.id)
            deleteRecording(note)
            geofenceService.removeGeofence(note.id)
        }
        geofenceService.requestReconcile()
        widgetUpdater.requestUpdate()
    }

    /** Only in the app's own folder: the path came out of a database, not from here. */
    fun deleteRecording(note: LocusEntity) {
        val file = File(note.audioFilePath)
        if (file.parentFile == AudioRecorderService.audioDirectory(context)) file.delete()
    }

    /**
     * Removes what other people shared with the user, once it is no longer theirs to see
     * (US-234). Call it whenever the household is known to have changed.
     *
     * @param userId `public.users.id` of the user whose phone this is.
     * @param householdId the household they are in now, if any.
     */
    suspend fun applyMembership(userId: String, householdId: String?) {
        remove(locusDao.getSharedByOthers(userId).filter { it.householdId != householdId })
        locusDao.stopSharingOutside(userId, householdId)
    }

    /** Signing out: other people's notes go, and the user's own stay as they are. */
    suspend fun removeSharedByOthers(userId: String) =
        remove(locusDao.getSharedByOthers(userId))
}
