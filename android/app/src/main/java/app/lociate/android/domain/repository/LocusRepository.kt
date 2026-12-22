package app.lociate.android.domain.repository

import app.lociate.android.domain.model.Locus
import app.lociate.android.domain.model.LocusCategory
import kotlinx.coroutines.flow.Flow

interface LocusRepository {
    fun observeAllActive(): Flow<List<Locus>>
    fun observeByCategory(category: LocusCategory): Flow<List<Locus>>
    fun observeById(id: String): Flow<Locus?>
    suspend fun getById(id: String): Locus?
    fun search(query: String): Flow<List<Locus>>
    suspend fun getNearby(lat: Double, lng: Double, limit: Int = 20): List<Locus>
    suspend fun getUnsynced(): List<Locus>

    /** The active notes that count towards the free plan's limit. */
    fun observeOwnActiveCount(): Flow<Int>
    suspend fun save(locus: Locus)
    suspend fun update(locus: Locus)

    /** Adds a place name found after the save. Does nothing if the note already has one. */
    suspend fun fillLocationName(id: String, name: String)

    /** Changes what the note says, how it is filed and what its place is called. */
    suspend fun edit(
        id: String,
        category: LocusCategory,
        transcription: String,
        locationName: String?
    )

    /** The user's archived notes, last archived first. */
    fun observeArchived(): Flow<List<Locus>>
    suspend fun archive(id: String)
    suspend fun unarchive(id: String)
    suspend fun delete(id: String)

    /**
     * True for a note received from another member. Only its author can change one, so every
     * change to it here is ignored. False for one that another account recorded on this phone.
     */
    fun observeIsSharedByOther(id: String): Flow<Boolean>

    /**
     * True for a note whose author is not the user who is signed in, whether it came from the
     * household or was recorded here by an earlier account. It cannot be shared from here.
     */
    fun observeIsFromAnotherAccount(id: String): Flow<Boolean>

    /** The same as [observeIsSharedByOther] for the whole list: the ids of the notes other members shared. */
    fun observeIdsSharedByOthers(): Flow<Set<String>>

    /** Shares the note with a household, or with nobody when [householdId] is null. */
    suspend fun setShared(id: String, householdId: String?)
    suspend fun updateSyncStatus(id: String, status: String)
}
