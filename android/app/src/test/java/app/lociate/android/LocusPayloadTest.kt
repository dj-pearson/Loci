package app.lociate.android

import app.lociate.android.data.local.entity.LocusEntity
import app.lociate.android.data.remote.api.ApiFailure
import app.lociate.android.data.remote.api.RemoteSession
import app.lociate.android.data.remote.api.SupabaseSyncRemote
import app.lociate.android.data.remote.api.SyncRepository
import app.lociate.android.data.remote.api.postgrestFailure
import app.lociate.android.data.remote.dto.LocusUpload
import com.google.common.truth.Truth.assertThat
import java.io.File
import java.time.Instant
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonObject
import org.junit.Test

/** US-324: what goes over the wire, compared with the schema and with a real response. */
class LocusPayloadTest {

    private val note = LocusEntity(
        id = "8a5c4a0e-0000-4000-8000-000000000001",
        latitude = 40.7608,
        longitude = -111.891,
        audioFilePath = "/data/user/0/app/files/audio/x.m4a",
        transcription = "it's behind the \"third\" pot",
        category = "HOME",
        createdAt = 1_700_000_000_000,
        updatedAt = 1_700_000_000_123
    )

    private fun json(note: LocusEntity): JsonObject = Json.parseToJsonElement(
        Json.encodeToString(LocusUpload.from(note, ME, SyncRepository.remoteAudioPath(ME, note.id)))
    ).jsonObject

    /** Replayed against the migrated schema under row level security; see [payloadIsStable]. */
    @Test
    fun payloadIsStable() {
        assertThat(json(note).toString()).isEqualTo(
            """{"id":"8a5c4a0e-0000-4000-8000-000000000001","user_id":"$ME","household_id":null,""" +
                """"location":"SRID=4326;POINT(-111.891 40.7608)","location_name":null,""" +
                """"audio_url":"$ME/8a5c4a0e-0000-4000-8000-000000000001.m4a",""" +
                """"transcription":"it's behind the \"third\" pot","category":"home",""" +
                """"is_shared":false,"is_archived":false,"created_at":"2023-11-14T22:13:20Z",""" +
                """"client_updated_at":"2023-11-14T22:13:20.123Z","deleted_at":null}"""
        )
    }

    @Test
    fun everyKeyIsAColumnTheClientMayWrite() {
        val migrations = File("../../backend/migrations").listFiles { f -> f.extension == "sql" }!!
            .joinToString("\n") { it.readText() }
        assertThat(migrations).isNotEmpty()
        val keys = json(note).keys
        assertThat(keys).containsAtLeast("location", "audio_url", "user_id", "client_updated_at")
        assertThat(keys).containsNoneOf("latitude", "longitude", "updated_at", "created_by_name")
        keys.forEach { assertThat(migrations).containsMatch("(?m)\\b$it\\s+[A-Z]") }
    }

    @Test
    fun aSharedFlagWithoutAHouseholdIsNotSent() {
        assertThat(LocusUpload.from(note.copy(isShared = true), ME, null).isShared).isFalse()
    }

    private val response = """
        {"id":"8a5c4a0e-0000-4000-8000-000000000001","user_id":"$OTHER","household_id":"$HOME",
         "location":"0101000020E6100000C74B378941F05BC0CBA145B6F3614440",
         "latitude":40.7608,"longitude":-111.891,"location_name":"Mill Lane",
         "audio_url":"$OTHER/8a5c4a0e-0000-4000-8000-000000000001.m4a","transcription":"key",
         "category":"parking","is_shared":true,"created_by_name":"Ann","is_archived":false,
         "created_at":"2026-01-05T10:00:00+00:00","updated_at":"2026-01-05T10:00:01.5+00:00",
         "client_updated_at":"2026-01-05T10:00:00.123456+00:00","deleted_at":null}
    """

    private fun parse(text: String) =
        SupabaseSyncRemote.readRow(Json.parseToJsonElement(text).jsonObject)

    @Test
    fun aRealRowIsReadIntoALocalNote() {
        val local = parse(response)!!.toEntity("/audio/a.m4a")
        assertThat(local.latitude).isEqualTo(40.7608)
        assertThat(local.longitude).isEqualTo(-111.891)
        assertThat(local.category).isEqualTo("PARKING")
        assertThat(local.ownerUserId).isEqualTo(OTHER)
        assertThat(local.createdByName).isEqualTo("Ann")
        assertThat(local.audioFilePath).isEqualTo("/audio/a.m4a")
        assertThat(local.needsSync).isFalse()
        assertThat(local.updatedAt)
            .isEqualTo(Instant.parse("2026-01-05T10:00:00.123Z").toEpochMilli())
        assertThat(local.serverUpdatedAt)
            .isEqualTo(Instant.parse("2026-01-05T10:00:01.500Z").toEpochMilli())
    }

    /** Never at 0,0: a reminder in the Gulf of Guinea helps nobody. */
    @Test
    fun aRowWithoutAPositionIsSkipped() {
        assertThat(parse(response.replace("40.7608", "null"))).isNull()
        assertThat(parse(response.replace("\"latitude\":40.7608,", ""))).isNull()
    }

    @Test
    fun serverAnswersAreToldApart() {
        assertThat(postgrestFailure("P0001", "tier_limit", 400)).isEqualTo(ApiFailure.TIER_LIMIT)
        assertThat(postgrestFailure("P0001", "full", 400)).isEqualTo(ApiFailure.REFUSED)
        assertThat(postgrestFailure("42501", null, 403)).isEqualTo(ApiFailure.NOT_ALLOWED)
        assertThat(postgrestFailure("23514", null, 400)).isEqualTo(ApiFailure.INVALID)
        assertThat(postgrestFailure("PGRST301", null, 401)).isEqualTo(ApiFailure.SESSION_ENDED)
        assertThat(postgrestFailure(null, null, 503)).isEqualTo(ApiFailure.SERVER)
    }

    /** Only a refused refresh token ends a session; a busy server does not. */
    @Test
    fun aBusyServerDoesNotSignAnyoneOut() {
        assertThat(listOf(400, 401, 403).all(RemoteSession::isRefusal)).isTrue()
        assertThat(listOf(408, 429, 500, 503).any(RemoteSession::isRefusal)).isFalse()
    }
}
