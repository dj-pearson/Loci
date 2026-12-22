package app.lociate.android.data.local.converter

import app.lociate.android.data.local.entity.LocusEntity
import app.lociate.android.domain.model.Locus
import app.lociate.android.domain.model.LocusCategory
import app.lociate.android.domain.model.SyncStatus
import java.time.Instant
import java.util.UUID

fun LocusEntity.toDomain(): Locus = Locus(
    id = UUID.fromString(id),
    latitude = latitude,
    longitude = longitude,
    locationName = locationName,
    audioFilePath = audioFilePath,
    transcription = transcription,
    category = LocusCategory.fromString(category),
    isShared = isShared,
    createdByName = createdByName,
    householdId = householdId?.let { UUID.fromString(it) },
    createdAt = Instant.ofEpochMilli(createdAt),
    updatedAt = Instant.ofEpochMilli(updatedAt),
    isArchived = isArchived,
    syncStatus = SyncStatus.valueOf(syncStatus),
    ownerUserId = ownerUserId?.let { UUID.fromString(it) },
    deletedAt = deletedAt?.let { Instant.ofEpochMilli(it) },
    serverUpdatedAt = serverUpdatedAt?.let { Instant.ofEpochMilli(it) },
    remoteAudioPath = remoteAudioPath,
    needsSync = needsSync,
    isFromHousehold = isFromHousehold,
    isAudioStale = isAudioStale
)

fun Locus.toEntity(): LocusEntity = LocusEntity(
    id = id.toString(),
    latitude = latitude,
    longitude = longitude,
    locationName = locationName,
    audioFilePath = audioFilePath,
    transcription = transcription,
    category = category.name,
    isShared = isShared,
    createdByName = createdByName,
    householdId = householdId?.toString(),
    createdAt = createdAt.toEpochMilli(),
    updatedAt = updatedAt.toEpochMilli(),
    isArchived = isArchived,
    syncStatus = syncStatus.name,
    ownerUserId = ownerUserId?.toString(),
    deletedAt = deletedAt?.toEpochMilli(),
    serverUpdatedAt = serverUpdatedAt?.toEpochMilli(),
    remoteAudioPath = remoteAudioPath,
    needsSync = needsSync,
    isFromHousehold = isFromHousehold,
    isAudioStale = isAudioStale
)
