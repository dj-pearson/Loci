package app.lociate.android

import com.google.common.truth.Truth.assertThat
import app.lociate.android.data.local.converter.toDomain
import app.lociate.android.data.local.converter.toEntity
import app.lociate.android.domain.model.Locus
import app.lociate.android.domain.model.LocusCategory
import app.lociate.android.domain.model.SyncStatus
import org.junit.Test
import java.time.Instant
import java.util.UUID

class EntityMapperTest {

    @Test
    fun `locus domain to entity and back preserves data`() {
        val original = Locus(
            id = UUID.randomUUID(),
            latitude = 37.7749,
            longitude = -122.4194,
            locationName = "San Francisco",
            audioFilePath = "/audio/test.m4a",
            transcription = "Test transcription",
            category = LocusCategory.FOOD,
            isShared = true,
            createdByName = "John",
            householdId = UUID.randomUUID(),
            createdAt = Instant.now(),
            updatedAt = Instant.now(),
            isArchived = false,
            syncStatus = SyncStatus.PENDING,
            ownerUserId = UUID.randomUUID(),
            deletedAt = Instant.ofEpochMilli(1_700_000_000_000),
            serverUpdatedAt = Instant.ofEpochMilli(1_700_000_000_123),
            remoteAudioPath = "owner/locus.m4a",
            needsSync = false,
            isFromHousehold = true,
            isAudioStale = true
        )

        val entity = original.toEntity()
        val restored = entity.toDomain()

        assertThat(restored.id).isEqualTo(original.id)
        assertThat(restored.latitude).isEqualTo(original.latitude)
        assertThat(restored.longitude).isEqualTo(original.longitude)
        assertThat(restored.locationName).isEqualTo(original.locationName)
        assertThat(restored.audioFilePath).isEqualTo(original.audioFilePath)
        assertThat(restored.transcription).isEqualTo(original.transcription)
        assertThat(restored.category).isEqualTo(original.category)
        assertThat(restored.isShared).isEqualTo(original.isShared)
        assertThat(restored.createdByName).isEqualTo(original.createdByName)
        assertThat(restored.householdId).isEqualTo(original.householdId)
        assertThat(restored.isArchived).isEqualTo(original.isArchived)
        assertThat(restored.syncStatus).isEqualTo(original.syncStatus)
        assertThat(restored.ownerUserId).isEqualTo(original.ownerUserId)
        assertThat(restored.deletedAt).isEqualTo(original.deletedAt)
        assertThat(restored.serverUpdatedAt).isEqualTo(original.serverUpdatedAt)
        assertThat(restored.remoteAudioPath).isEqualTo(original.remoteAudioPath)
        assertThat(restored.needsSync).isEqualTo(original.needsSync)
        assertThat(restored.isFromHousehold).isTrue()
        assertThat(restored.isAudioStale).isTrue()
    }

    @Test
    fun `entity category maps correctly`() {
        val entity = app.lociate.android.data.local.entity.LocusEntity(
            id = UUID.randomUUID().toString(),
            latitude = 0.0,
            longitude = 0.0,
            audioFilePath = "/test.m4a",
            category = "SHOPPING"
        )

        val domain = entity.toDomain()
        assertThat(domain.category).isEqualTo(LocusCategory.SHOPPING)
    }
}
