package app.lociate.android.data.local.entity

import androidx.room.ColumnInfo
import androidx.room.Entity
import androidx.room.Index
import androidx.room.PrimaryKey

@Entity(
    tableName = "loci",
    indices = [
        Index(value = ["latitude", "longitude"]),
        Index(value = ["category"]),
        Index(value = ["is_archived"]),
        Index(value = ["sync_status"]),
        Index(value = ["household_id"]),
        Index(value = ["created_at"]),
        Index(value = ["owner_user_id"]),
        Index(value = ["deleted_at"]),
        Index(value = ["needs_sync"])
    ]
)
data class LocusEntity(
    @PrimaryKey
    val id: String,

    val latitude: Double,
    val longitude: Double,

    @ColumnInfo(name = "location_name")
    val locationName: String? = null,

    @ColumnInfo(name = "audio_file_path")
    val audioFilePath: String,

    val transcription: String = "",
    val category: String = "GENERAL",

    @ColumnInfo(name = "is_shared")
    val isShared: Boolean = false,

    @ColumnInfo(name = "created_by_name")
    val createdByName: String? = null,

    @ColumnInfo(name = "household_id")
    val householdId: String? = null,

    @ColumnInfo(name = "created_at")
    val createdAt: Long = System.currentTimeMillis(),

    @ColumnInfo(name = "updated_at")
    val updatedAt: Long = System.currentTimeMillis(),

    @ColumnInfo(name = "is_archived")
    val isArchived: Boolean = false,

    @ColumnInfo(name = "sync_status")
    val syncStatus: String = "PENDING",

    /**
     * `public.users.id` of the author, not the auth id. Null until the note has been
     * matched to an account; another member's shared note always has it set.
     */
    @ColumnInfo(name = "owner_user_id")
    val ownerUserId: String? = null,

    /** Tombstone. Set until the delete has reached the server; hidden from every screen. */
    @ColumnInfo(name = "deleted_at")
    val deletedAt: Long? = null,

    /** The server's `updated_at`. [updatedAt] is this device's clock, so never compare the two. */
    @ColumnInfo(name = "server_updated_at")
    val serverUpdatedAt: Long? = null,

    /** Storage object path. [audioFilePath] is only ever a local file. */
    @ColumnInfo(name = "remote_audio_path")
    val remoteAudioPath: String? = null,

    /** True while a local change has not been accepted by the server. */
    @ColumnInfo(name = "needs_sync", defaultValue = "1")
    val needsSync: Boolean = true,

    /**
     * True for a note another member's sharing brought to this phone. It leaves again with
     * the sharing. A note recorded here by an account that has signed out does not have it.
     */
    @ColumnInfo(name = "is_from_household", defaultValue = "0")
    val isFromHousehold: Boolean = false,

    /** The recording may have been replaced on another device since this file was stored. */
    @ColumnInfo(name = "is_audio_stale", defaultValue = "0")
    val isAudioStale: Boolean = false
)
