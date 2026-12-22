package app.lociate.android.data.local.dao

import androidx.room.Dao
import androidx.room.Delete
import androidx.room.Insert
import androidx.room.OnConflictStrategy
import androidx.room.Query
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
        AND (transcription LIKE '%' || :query || '%'
             OR location_name LIKE '%' || :query || '%')
        ORDER BY created_at DESC
        """
    )
    fun search(query: String): Flow<List<LocusEntity>>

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
        SET location_name = :name, updated_at = :now, needs_sync = 1,
            sync_status = CASE sync_status WHEN 'SYNCED' THEN 'MODIFIED' ELSE sync_status END
        WHERE id = :id AND location_name IS NULL AND deleted_at IS NULL
        """
    )
    suspend fun fillLocationName(id: String, name: String, now: Long = System.currentTimeMillis())

    @Query("SELECT COUNT(*) FROM loci WHERE is_archived = 0 AND deleted_at IS NULL")
    fun observeActiveCount(): Flow<Int>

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
        SET is_archived = 1, updated_at = :now, sync_status = 'MODIFIED', needs_sync = 1
        WHERE id = :id
        """
    )
    suspend fun archive(id: String, now: Long = System.currentTimeMillis())

    @Query(
        """
        UPDATE loci
        SET is_archived = 0, updated_at = :now, sync_status = 'MODIFIED', needs_sync = 1
        WHERE id = :id
        """
    )
    suspend fun unarchive(id: String, now: Long = System.currentTimeMillis())

    @Delete
    suspend fun delete(locus: LocusEntity)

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
