package app.lociate.android

import android.content.Context
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import app.lociate.android.data.local.LociateDatabase
import app.lociate.android.data.local.entity.LocusEntity
import app.lociate.android.data.local.entity.UserProfileEntity
import app.lociate.android.data.repository.ArchivedNotes
import app.lociate.android.data.repository.EntitlementRepository
import app.lociate.android.data.repository.LocalNoteRemover
import app.lociate.android.data.repository.LocusRepositoryImpl
import app.lociate.android.domain.model.SubscriptionTier
import app.lociate.android.service.GeofenceService
import app.lociate.android.service.SyncScheduler
import io.mockk.every
import io.mockk.mockk
import java.util.UUID
import kotlinx.coroutines.flow.MutableStateFlow

/** The real notes repository on a database in memory, for the screens on top of it. */
internal class NoteFixture {
    val context: Context = ApplicationProvider.getApplicationContext()
    val database = Room.inMemoryDatabaseBuilder(context, LociateDatabase::class.java)
        .allowMainThreadQueries()
        .setQueryExecutor { it.run() }
        .setTransactionExecutor { it.run() }
        .build()
    val dao = database.locusDao()
    val geofences = mockk<GeofenceService>(relaxed = true)
    val syncScheduler = mockk<SyncScheduler>(relaxed = true)
    val repository = LocusRepositoryImpl(
        dao,
        geofences,
        LocalNoteRemover(context, dao, geofences, mockk(relaxed = true)),
        syncScheduler
    )
    val tier = MutableStateFlow(SubscriptionTier.FREE)
    val entitlements = mockk<EntitlementRepository> { every { tier } returns this@NoteFixture.tier }
    val archivedNotes = ArchivedNotes(repository, entitlements)

    suspend fun signInAs(userId: String) =
        database.householdDao().insertUserProfile(UserProfileEntity(userId, "auth", "Ana"))

    /** This user and [OTHER] are in one household. */
    suspend fun joinHousehold() = with(household(ownerId = OTHER)) {
        database.householdDao().replaceHousehold(household, members)
    }

    /**
     * @param isRecordedHere false for a shared note that the household brought here.
     * @return the id.
     */
    suspend fun add(
        text: String = "text",
        createdAt: Long = System.currentTimeMillis(),
        latitude: Double = 1.0,
        category: String = "GENERAL",
        audio: String = "/missing.m4a",
        isArchived: Boolean = false,
        sharedBy: String? = null,
        owner: String? = sharedBy?.let { OTHER },
        remoteAudio: String? = null,
        isRecordedHere: Boolean = sharedBy == null
    ): String {
        val note = LocusEntity(
            id = UUID.randomUUID().toString(),
            latitude = latitude,
            longitude = 1.0,
            audioFilePath = audio,
            transcription = text,
            category = category,
            createdAt = createdAt,
            isArchived = isArchived,
            isShared = sharedBy != null,
            ownerUserId = owner,
            householdId = HOME.takeIf { sharedBy != null },
            isFromHousehold = !isRecordedHere,
            createdByName = sharedBy,
            serverUpdatedAt = 1,
            remoteAudioPath = remoteAudio,
            syncStatus = "SYNCED",
            needsSync = false
        )
        dao.insert(note)
        return note.id
    }

    fun close() = database.close()
}
