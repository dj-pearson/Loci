package app.lociate.android.data.repository

import app.lociate.android.data.local.converter.toDomain
import app.lociate.android.data.local.converter.toEntity
import app.lociate.android.data.local.dao.LocusDao
import app.lociate.android.domain.model.Locus
import app.lociate.android.domain.model.LocusCategory
import app.lociate.android.domain.model.SyncStatus
import app.lociate.android.domain.repository.LocusRepository
import app.lociate.android.service.GeofenceService
import app.lociate.android.service.SyncScheduler
import java.time.Instant
import java.time.temporal.ChronoUnit
import java.util.UUID
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map

@Singleton
class LocusRepositoryImpl @Inject constructor(
    private val locusDao: LocusDao,
    private val geofenceService: GeofenceService,
    private val remover: LocalNoteRemover,
    private val syncScheduler: SyncScheduler
) : LocusRepository {

    override fun observeAllActive(): Flow<List<Locus>> =
        locusDao.observeAllActive().map { entities -> entities.map { it.toDomain() } }

    override fun observeByCategory(category: LocusCategory): Flow<List<Locus>> =
        locusDao.observeByCategory(category.name).map { entities -> entities.map { it.toDomain() } }

    override fun observeById(id: String): Flow<Locus?> =
        locusDao.observeById(id).map { it?.toDomain() }

    override suspend fun getById(id: String): Locus? =
        locusDao.getById(id)?.toDomain()

    override fun search(query: String): Flow<List<Locus>> =
        locusDao.search(query).map { entities -> entities.map { it.toDomain() } }

    override suspend fun getNearby(lat: Double, lng: Double, limit: Int): List<Locus> =
        locusDao.getNearby(lat, lng, limit).map { it.toDomain() }

    override suspend fun getUnsynced(): List<Locus> =
        locusDao.getUnsynced().map { it.toDomain() }

    override fun observeOwnActiveCount(): Flow<Int> =
        locusDao.observeOwnActiveCount()

    override suspend fun save(locus: Locus) {
        locusDao.insert(locus.toEntity())
        geofenceService.requestReconcile()
        syncScheduler.requestSync()
    }

    /** Only screens call this, so it is always a change the server has not seen. */
    override suspend fun update(locus: Locus) {
        val status = if (locus.syncStatus == SyncStatus.SYNCED) {
            SyncStatus.MODIFIED
        } else {
            locus.syncStatus
        }
        if (locusDao.isSharedByOther(locus.id.toString())) return
        // Later than the version it is based on even when this phone's clock is behind.
        // Otherwise the server would take the edit for an old one and discard it.
        val version = maxOf(
            Instant.now().truncatedTo(ChronoUnit.MILLIS),
            locus.updatedAt.plusMillis(1)
        )
        locusDao.update(
            locus.copy(syncStatus = status, needsSync = true, updatedAt = version).toEntity()
        )
        syncScheduler.requestSync()
    }

    override suspend fun edit(
        id: String,
        category: LocusCategory,
        transcription: String,
        locationName: String?
    ) {
        if (locusDao.isSharedByOther(id)) return
        locusDao.edit(
            id,
            category.name,
            transcription.trim(),
            locationName?.trim()?.ifEmpty { null }
        )
        syncScheduler.requestSync()
    }

    override fun observeArchived(): Flow<List<Locus>> =
        locusDao.observeArchived().map { entities -> entities.map { it.toDomain() } }

    override suspend fun fillLocationName(id: String, name: String) {
        if (locusDao.isSharedByOther(id)) return
        locusDao.fillLocationName(id, name)
        syncScheduler.requestSync()
    }

    // US-320: a note that is gone from the list must not ring any more, so its geofence
    // goes at once. The reconcile then gives the slot to the next nearest note.
    override suspend fun archive(id: String) {
        if (locusDao.isSharedByOther(id)) return
        locusDao.archive(id)
        geofenceService.removeGeofence(id)
        geofenceService.requestReconcile()
        syncScheduler.requestSync()
    }

    override suspend fun unarchive(id: String) {
        if (locusDao.isSharedByOther(id)) return
        locusDao.unarchive(id)
        geofenceService.requestReconcile()
        syncScheduler.requestSync()
    }

    /**
     * US-325: a note the server has is only hidden here until the server has deleted it too.
     * Without that record the next download would bring it back.
     */
    override suspend fun delete(id: String) {
        if (locusDao.isSharedByOther(id)) return
        val note = locusDao.getById(id) ?: return
        val isOnServer = note.serverUpdatedAt != null || note.remoteAudioPath != null
        if (!isOnServer) {
            remover.remove(listOf(note))
            return
        }
        locusDao.markDeleted(id)
        remover.deleteRecording(note)
        geofenceService.removeGeofence(id)
        geofenceService.requestReconcile()
        syncScheduler.requestSync()
    }

    override fun observeIsSharedByOther(id: String): Flow<Boolean> =
        locusDao.observeIsSharedByOther(id)

    override fun observeIsFromAnotherAccount(id: String): Flow<Boolean> =
        locusDao.observeIsFromAnotherAccount(id)

    override fun observeIdsSharedByOthers(): Flow<Set<String>> =
        locusDao.observeIdsSharedByOthers().map { it.toSet() }

    override suspend fun setShared(id: String, householdId: String?) {
        // Sync sends only the user's own notes, so this would say shared when it never is.
        if (locusDao.observeIsFromAnotherAccount(id).first()) return
        val note = locusDao.getById(id)?.toDomain() ?: return
        update(
            note.copy(
                isShared = householdId != null,
                householdId = householdId?.let(UUID::fromString)
            )
        )
    }

    override suspend fun updateSyncStatus(id: String, status: String) {
        locusDao.updateSyncStatus(id, status)
    }
}
