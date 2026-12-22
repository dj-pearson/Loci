package app.lociate.android.data.local.dao

import androidx.room.Dao
import androidx.room.Insert
import androidx.room.OnConflictStrategy
import androidx.room.Query
import androidx.room.Transaction
import androidx.room.Update
import app.lociate.android.data.local.entity.LocusEntity
import kotlinx.coroutines.flow.Flow

@Dao
interface LocusDao {

    @Query("SELECT * FROM loci WHERE is_archived = 0 AND deleted_at IS NULL ORDER BY created_at DESC")
    fun observeAllActive(): Flow<List<LocusEntity>>

    @Query(
        """
        SELECT * FROM loci
        WHERE is_archived = 0 AND deleted_at IS NULL AND category = :category
        ORDER BY created_at DESC
        """
    )
    fun observeByCategory(category: String): Flow<List<LocusEntity>>

    @Query("SELECT * FROM loci WHERE id = :id AND deleted_at IS NULL")
    suspend fun getById(id: String): LocusEntity?

    /** For merging only: a note deleted here must not be mistaken for one never seen. */
    @Query("SELECT * FROM loci WHERE id = :id")
    suspend fun getByIdIncludingDeleted(id: String): LocusEntity?

    @Query("SELECT * FROM loci WHERE id = :id AND deleted_at IS NULL")
    fun observeById(id: String): Flow<LocusEntity?>

    @Query(
        """
        SELECT * FROM loci
        WHERE is_archived = 0 AND deleted_at IS NULL
        AND (transcription LIKE '%' || :escaped || '%' ESCAPE '\'
             OR location_name LIKE '%' || :escaped || '%' ESCAPE '\')
        ORDER BY created_at DESC
        """
    )
    fun searchEscaped(escaped: String): Flow<List<LocusEntity>>

    /** Finds [query] as it was typed: `%` and `_` stand for themselves. */
    fun search(query: String): Flow<List<LocusEntity>> =
        searchEscaped(query.replace(Regex("[\\\\%_]")) { "\\" + it.value })

    /** The user's archived notes, last archived first. Another member's are not theirs to restore. */
    @Query(
        """
        SELECT * FROM loci
        WHERE is_archived = 1 AND deleted_at IS NULL
        AND id NOT IN ($IDS_SHARED_BY_OTHERS)
        ORDER BY updated_at DESC
        """
    )
    fun observeArchived(): Flow<List<LocusEntity>>

    @Query(IDS_SHARED_BY_OTHERS)
    fun observeIdsSharedByOthers(): Flow<List<String>>

    @Query(
        """
        SELECT * FROM loci
        WHERE is_archived = 0 AND deleted_at IS NULL
        ORDER BY (
            (latitude - :lat) * (latitude - :lat) +
            (longitude - :lng) * (longitude - :lng)
        ) ASC
        LIMIT :limit
        """
    )
    suspend fun getNearby(lat: Double, lng: Double, limit: Int = 20): List<LocusEntity>

    /** Includes tombstones: a delete is a change the server has not seen yet. */
    @Query("SELECT * FROM loci WHERE needs_sync = 1")
    suspend fun getUnsynced(): List<LocusEntity>

    /**
     * One-shot active loci. US-219: the geofence worker needs a snapshot, not a
     * Flow — a worker that collected a Flow would never complete.
     */
    @Query("SELECT * FROM loci WHERE is_archived = 0 AND deleted_at IS NULL")
    suspend fun observeAllActiveOnce(): List<LocusEntity>

    /** Every local audio file a note points at, tombstones included. */
    @Query("SELECT audio_file_path FROM loci")
    suspend fun getAudioFilePaths(): List<String>

    /**
     * Fills in a place name looked up after the note was saved. Never replaces one, and
     * moves `updated_at` so an upload already in flight can tell its copy is out of date.
     */
    @Query(
        """
        UPDATE loci
        SET location_name = :name, updated_at = MAX(:now, updated_at + 1), needs_sync = 1,
            sync_status = CASE sync_status WHEN 'SYNCED' THEN 'MODIFIED' ELSE sync_status END
        WHERE id = :id AND location_name IS NULL AND deleted_at IS NULL
        """
    )
    suspend fun fillLocationName(id: String, name: String, now: Long = System.currentTimeMillis())

    /** The fields the user can edit, and nothing sync may be writing at the same moment. */
    @Query(
        """
        UPDATE loci
        SET category = :category, transcription = :transcription, location_name = :locationName,
            updated_at = MAX(:now, updated_at + 1), needs_sync = 1,
            sync_status = CASE sync_status WHEN 'SYNCED' THEN 'MODIFIED' ELSE sync_status END
        WHERE id = :id AND deleted_at IS NULL
        """
    )
    suspend fun edit(
        id: String,
        category: String,
        transcription: String,
        locationName: String?,
        now: Long = System.currentTimeMillis()
    )

    /**
     * What the free plan's limit counts: this account's notes, and those that belong to no
     * account yet. A note a household member shared is theirs.
     */
    @Query(
        """
        SELECT COUNT(*) FROM loci
        WHERE is_archived = 0 AND deleted_at IS NULL
        AND (owner_user_id IS NULL
             OR owner_user_id IN (SELECT id FROM user_profile)
             OR NOT EXISTS (SELECT 1 FROM user_profile))
        """
    )
    fun observeOwnActiveCount(): Flow<Int>

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun insert(locus: LocusEntity)

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun insertAll(loci: List<LocusEntity>)

    @Update
    suspend fun update(locus: LocusEntity)

    @Query(
        """
        UPDATE loci
        SET is_archived = 1, updated_at = MAX(:now, updated_at + 1),
            sync_status = 'MODIFIED', needs_sync = 1
        WHERE id = :id
        """
    )
    suspend fun archive(id: String, now: Long = System.currentTimeMillis())

    @Query(
        """
        UPDATE loci
        SET is_archived = 0, updated_at = MAX(:now, updated_at + 1),
            sync_status = 'MODIFIED', needs_sync = 1
        WHERE id = :id
        """
    )
    suspend fun unarchive(id: String, now: Long = System.currentTimeMillis())

    /**
     * Hides the note and queues its deletion on the server. What it said is gone at once;
     * the rest of the row is needed for that request.
     */
    @Query(
        """
        UPDATE loci
        SET deleted_at = :now, transcription = '', location_name = NULL,
            updated_at = MAX(:now, updated_at + 1), sync_status = 'MODIFIED', needs_sync = 1
        WHERE id = :id
        """
    )
    suspend fun markDeleted(id: String, now: Long = System.currentTimeMillis())

    // Sync (US-324, US-325)

    /** Notes recorded before signing in belong to whoever signs in on this phone. */
    @Query("UPDATE loci SET owner_user_id = :userId WHERE owner_user_id IS NULL")
    suspend fun claimUnowned(userId: String)

    /**
     * Stores the server's answer, unless the note was changed here while it was on its way.
     * Then only what the server has is recorded and the change stays queued.
     *
     * @return false when the note no longer exists here.
     */
    @Transaction
    suspend fun applyPushed(sent: LocusEntity, saved: LocusEntity): Boolean {
        val current = getByIdIncludingDeleted(sent.id) ?: return false
        if (current.updatedAt == sent.updatedAt) {
            update(saved)
        } else {
            update(
                current.copy(
                    syncStatus = "MODIFIED",
                    needsSync = true,
                    serverUpdatedAt = saved.serverUpdatedAt,
                    remoteAudioPath = saved.remoteAudioPath
                )
            )
        }
        return true
    }

    /** Stores a downloaded row unless there is a local change, which goes first. */
    @Transaction
    suspend fun applyPulled(row: LocusEntity): Boolean {
        val current = getByIdIncludingDeleted(row.id)
        if (current?.needsSync == true) return false
        if (current?.serverUpdatedAt == row.serverUpdatedAt) return false
        insert(row.copy(audioFilePath = current?.audioFilePath ?: row.audioFilePath))
        return true
    }

    /** Another member's note: the server refuses changes to it from anyone but its author. */
    @Query(IS_SHARED_BY_OTHER)
    suspend fun isSharedByOther(id: String): Boolean

    @Query(IS_SHARED_BY_OTHER)
    fun observeIsSharedByOther(id: String): Flow<Boolean>

    @Query("SELECT id FROM loci")
    suspend fun getAllIds(): List<String>

    /** Everything an export holds, archived notes included. */
    @Query("SELECT * FROM loci WHERE deleted_at IS NULL ORDER BY created_at")
    suspend fun getAllForExport(): List<LocusEntity>

    @Query("SELECT * FROM loci WHERE remote_audio_path IS NOT NULL AND deleted_at IS NULL")
    suspend fun getWithRemoteAudio(): List<LocusEntity>

    @Query("UPDATE loci SET audio_file_path = :path WHERE id = :id")
    suspend fun setAudioFilePath(id: String, path: String)

    /**
     * Notes someone else shared. A private note with another owner is left alone: it was
     * recorded here by an account that has since signed out.
     */
    @Query(
        """
        SELECT * FROM loci
        WHERE is_shared = 1 AND server_updated_at IS NOT NULL
        AND owner_user_id IS NOT NULL AND owner_user_id != :userId
        """
    )
    suspend fun getSharedByOthers(userId: String): List<LocusEntity>

    /** The server has already done the same, so this is nothing to send. */
    @Query(
        """
        UPDATE loci SET household_id = NULL, is_shared = 0
        WHERE household_id IS NOT NULL
        AND (:householdId IS NULL OR household_id != :householdId)
        AND (owner_user_id IS NULL OR owner_user_id = :userId)
        """
    )
    suspend fun stopSharingOutside(userId: String, householdId: String?)

    @Query("UPDATE loci SET household_id = NULL, is_shared = 0 WHERE id = :id")
    suspend fun stopSharing(id: String)

    @Query("DELETE FROM loci WHERE id = :id")
    suspend fun deleteById(id: String)

    /** Keeps `needs_sync` in step, so the two can never disagree about what is queued. */
    @Query(
        """
        UPDATE loci
        SET sync_status = :status, needs_sync = (:status != 'SYNCED')
        WHERE id = :id
        """
    )
    suspend fun updateSyncStatus(id: String, status: String)
}

private const val IDS_SHARED_BY_OTHERS = """
    SELECT id FROM loci
    WHERE is_shared = 1 AND server_updated_at IS NOT NULL
    AND owner_user_id != (SELECT id FROM user_profile LIMIT 1)
"""

private const val IS_SHARED_BY_OTHER = """
    SELECT EXISTS(
        SELECT 1 FROM loci
        WHERE id = :id AND is_shared = 1 AND server_updated_at IS NOT NULL
        AND owner_user_id != (SELECT id FROM user_profile LIMIT 1)
    )
"""
