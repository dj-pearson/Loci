package app.lociate.android.data.remote.dto

import app.lociate.android.data.local.entity.LocusEntity
import java.time.Instant
import java.time.OffsetDateTime
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

/**
 * A row for `public.loci`, as docs/API_CONTRACT.md defines it.
 *
 * No property has a default, so none can be left out of the JSON: PostgREST would keep the
 * old value of a missing column. `latitude` and `longitude` are generated on the server and
 * a write that names them is refused.
 */
@Serializable
data class LocusUpload(
    val id: String,
    @SerialName("user_id") val userId: String,
    @SerialName("household_id") val householdId: String?,
    val location: String,
    @SerialName("location_name") val locationName: String?,
    @SerialName("audio_url") val audioUrl: String?,
    val transcription: String,
    val category: String,
    @SerialName("is_shared") val isShared: Boolean,
    @SerialName("is_archived") val isArchived: Boolean,
    @SerialName("created_at") val createdAt: String,
    @SerialName("client_updated_at") val clientUpdatedAt: String,
    @SerialName("deleted_at") val deletedAt: String?
) {
    companion object {
        /** @param audioUrl the storage path, or null when there is no recording. */
        fun from(note: LocusEntity, userId: String, audioUrl: String?) = LocusUpload(
            id = note.id,
            userId = userId,
            householdId = note.householdId,
            location = "SRID=4326;POINT(${note.longitude} ${note.latitude})",
            locationName = note.locationName,
            audioUrl = audioUrl,
            transcription = note.transcription,
            category = note.category.lowercase(),
            isShared = note.isShared && note.householdId != null,
            isArchived = note.isArchived,
            createdAt = timestamp(note.createdAt),
            clientUpdatedAt = timestamp(note.updatedAt),
            deletedAt = note.deletedAt?.let(::timestamp)
        )

        private fun timestamp(millis: Long) = Instant.ofEpochMilli(millis).toString()
    }
}

/** A row of `public.loci` as the server returns it. */
@Serializable
data class LocusRow(
    val id: String,
    @SerialName("user_id") val userId: String,
    @SerialName("household_id") val householdId: String?,
    val latitude: Double,
    val longitude: Double,
    @SerialName("location_name") val locationName: String?,
    @SerialName("audio_url") val audioUrl: String?,
    val transcription: String?,
    val category: String,
    @SerialName("is_shared") val isShared: Boolean,
    @SerialName("created_by_name") val createdByName: String?,
    @SerialName("is_archived") val isArchived: Boolean,
    @SerialName("created_at") val createdAt: String,
    @SerialName("updated_at") val updatedAt: String,
    @SerialName("client_updated_at") val clientUpdatedAt: String?,
    @SerialName("deleted_at") val deletedAt: String?
) {
    val isDeleted: Boolean get() = deletedAt != null

    /**
     * The local copy of this row, with nothing left to send.
     *
     * `updated_at` here is the note's own version, which the next edit has to exceed, and
     * so the server's `client_updated_at`.
     */
    fun toEntity(audioFilePath: String) = LocusEntity(
        id = id,
        latitude = latitude,
        longitude = longitude,
        locationName = locationName,
        audioFilePath = audioFilePath,
        transcription = transcription.orEmpty(),
        category = category.uppercase(),
        isShared = isShared,
        createdByName = createdByName,
        householdId = householdId,
        createdAt = millis(createdAt),
        updatedAt = millis(clientUpdatedAt ?: updatedAt),
        isArchived = isArchived,
        syncStatus = "SYNCED",
        ownerUserId = userId,
        deletedAt = deletedAt?.let(::millis),
        serverUpdatedAt = millis(updatedAt),
        remoteAudioPath = audioUrl,
        needsSync = false
    )

    companion object {
        /** Everything but `location`, which is binary and duplicates the coordinates. */
        val COLUMNS = listOf(
            "id", "user_id", "household_id", "latitude", "longitude", "location_name",
            "audio_url", "transcription", "category", "is_shared", "created_by_name",
            "is_archived", "created_at", "updated_at", "client_updated_at", "deleted_at"
        )

        /** PostgREST sends 0 to 6 fractional digits and an offset. */
        fun millis(timestamp: String): Long =
            OffsetDateTime.parse(timestamp).toInstant().toEpochMilli()
    }
}
