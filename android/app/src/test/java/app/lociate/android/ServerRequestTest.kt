package app.lociate.android

import android.app.Application
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.lociate.android.data.local.entity.LocusEntity
import app.lociate.android.data.remote.SecureCodeVerifierCache
import app.lociate.android.data.remote.SecureSessionManager
import app.lociate.android.data.remote.SupabaseClientProvider
import app.lociate.android.data.remote.api.ApiException
import app.lociate.android.data.remote.api.ApiFailure
import app.lociate.android.data.remote.api.RemoteSession
import app.lociate.android.data.remote.api.SupabaseEdgeApi
import app.lociate.android.data.remote.api.SupabaseHouseholdRemote
import app.lociate.android.data.remote.api.SupabaseProfileRemote
import app.lociate.android.data.remote.api.SupabaseSyncRemote
import app.lociate.android.data.remote.dto.LocusUpload
import com.google.common.truth.Truth.assertThat
import io.github.jan.supabase.auth.Auth
import io.github.jan.supabase.auth.auth
import io.github.jan.supabase.createSupabaseClient
import io.github.jan.supabase.postgrest.Postgrest
import io.github.jan.supabase.storage.Storage
import io.github.jan.supabase.storage.resumable.MemoryResumableCache
import io.ktor.client.engine.mock.MockEngine
import io.ktor.client.engine.mock.respond
import io.ktor.client.engine.mock.toByteArray
import io.ktor.client.request.HttpRequestData
import io.ktor.http.ContentType
import io.ktor.http.HttpHeaders
import io.ktor.http.HttpStatusCode
import io.ktor.http.headersOf
import io.mockk.coEvery
import io.mockk.every
import io.mockk.mockk
import java.io.IOException
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import org.junit.After
import org.junit.Assert.assertThrows
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.annotation.Config

/** The requests as the real SDK sends them, against docs/API_CONTRACT.md. */
@RunWith(AndroidJUnit4::class)
@Config(application = Application::class)
class ServerRequestTest {

    private val requests = mutableListOf<Pair<HttpRequestData, String>>()
    private var status = HttpStatusCode.OK
    private var answer = "[]"
    private var isOffline = false
    private val preferences = inMemoryPreferences()

    private val client = createSupabaseClient("https://api.example.org", "anon-key") {
        httpEngine = MockEngine { request ->
            if (isOffline) throw IOException("no route")
            requests += request to request.body.toByteArray().decodeToString()
            respond(
                answer,
                status,
                headersOf(HttpHeaders.ContentType, ContentType.Application.Json.toString())
            )
        }
        install(Auth) {
            sessionManager = SecureSessionManager(preferences)
            codeVerifierCache = SecureCodeVerifierCache(preferences)
            enableLifecycleCallbacks = false
            alwaysAutoRefresh = false
        }
        install(Postgrest)
        // The default cache needs a start-up provider that unit tests do not have.
        install(Storage) { resumable { cache = MemoryResumableCache() } }
    }
    private val provider = mockk<SupabaseClientProvider> {
        every { client } returns this@ServerRequestTest.client
    }
    private val session = mockk<RemoteSession> { coEvery { authId() } returns AUTH }
    private val edge = SupabaseEdgeApi(provider, session)
    private val sync = SupabaseSyncRemote(provider, session, edge)
    private val households = SupabaseHouseholdRemote(provider, edge)
    private val profiles = SupabaseProfileRemote(provider)

    @Before
    fun signIn() = runBlocking {
        // It looks for a stored session first, and finding none would undo the sign-in.
        client.auth.awaitInitialization()
        client.auth.importAuthToken("user-token")
    }

    @After
    fun tearDown() = runBlocking { client.close() }

    private fun last() = requests.last()
    private fun parameters() = last().first.url.parameters

    private fun failureOf(call: suspend () -> Unit) =
        assertThrows(ApiException::class.java) { runBlocking { call() } }

    private val row = """
        {"id":"$HOME","user_id":"$ME","household_id":null,"latitude":1.5,"longitude":2.5,
         "location_name":null,"audio_url":null,"transcription":"","category":"home",
         "is_shared":false,"created_by_name":"Me","is_archived":false,
         "created_at":"2026-01-05T10:00:00+00:00","updated_at":"2026-01-05T10:00:01+00:00",
         "client_updated_at":null,"deleted_at":null}
    """

    @Test
    fun aNoteIsUpsertedAndItsRowComesBack() = runBlocking {
        answer = "[$row]"
        val note = LocusEntity(id = HOME, latitude = 1.5, longitude = 2.5, audioFilePath = "/a")
        val saved = sync.push(LocusUpload.from(note, ME, null))
        assertThat(saved.latitude).isEqualTo(1.5)

        val (request, body) = last()
        assertThat(request.method.value).isEqualTo("POST")
        assertThat(request.url.encodedPath).isEqualTo("/rest/v1/loci")
        assertThat(parameters()["on_conflict"]).isEqualTo("id")
        assertThat(parameters()["select"]).doesNotContain("location,")
        val prefer = request.headers.getAll("Prefer").orEmpty().joinToString(",")
        assertThat(prefer).contains("resolution=merge-duplicates")
        assertThat(prefer).contains("return=representation")
        assertThat(request.headers[HttpHeaders.Authorization]).isEqualTo("Bearer user-token")
        assertThat(body).contains("\"household_id\":null")
    }

    @Test
    fun aPageIsFilteredByAuthorAndDateTogether() = runBlocking {
        answer = "[$row,{\"id\":\"broken\"}]"
        val page = sync.ownNotes(ME, "2026-01-01T00:00:00Z", offset = 500)
        assertThat(page.rows).hasSize(1)
        assertThat(page.size).isEqualTo(2)
        assertThat(parameters()["user_id"]).isEqualTo("eq.$ME")
        assertThat(parameters()["updated_at"]).isEqualTo("gte.2026-01-01T00:00:00Z")
        assertThat(parameters()["order"]).isEqualTo("updated_at.asc.nullslast,id.asc.nullslast")
        assertThat(parameters()["offset"] ?: last().first.headers["Range"]).contains("500")

        sync.sharedNotes(HOME, null, 0)
        assertThat(parameters()["household_id"]).isEqualTo("eq.$HOME")
        assertThat(parameters()["is_shared"]).isAnyOf("eq.true", "is.true")
        assertThat(parameters()["updated_at"]).isNull()
    }

    @Test
    fun aRefusedNoteSaysWhy() {
        status = HttpStatusCode.BadRequest
        answer = """{"code":"P0001","message":"m","details":null,"hint":"tier_limit"}"""
        val note = LocusEntity(id = HOME, latitude = 1.5, longitude = 2.5, audioFilePath = "/a")
        val failure = failureOf { sync.push(LocusUpload.from(note, ME, null)) }
        assertThat(failure.failure).isEqualTo(ApiFailure.TIER_LIMIT)

        isOffline = true
        assertThat(failureOf { sync.sharedNoteIds(HOME) }.failure).isEqualTo(ApiFailure.OFFLINE)
    }

    @Test
    fun aRecordingIsStoredAsAnMp4AndMayBeRepeated() = runBlocking {
        answer = """{"Key":"loci-audio/x","Id":"1"}"""
        sync.uploadAudio("$ME/$HOME.m4a", "sound".toByteArray())
        val (request, _) = last()
        assertThat(request.url.encodedPath)
            .isEqualTo("/storage/v1/object/loci-audio/$ME/$HOME.m4a")
        assertThat(request.headers["x-upsert"]).isEqualTo("true")
        assertThat(request.body.contentType.toString()).contains("audio/mp4")
    }

    /** Storage says 400 with "404" in the body for a missing object. */
    @Test
    fun aMissingRecordingIsRecognised() {
        status = HttpStatusCode.BadRequest
        answer = """{"statusCode":"404","error":"not_found","message":"Object not found"}"""
        val failure = failureOf { sync.downloadAudio("$ME/$HOME.m4a") }
        assertThat(failure.failure).isEqualTo(ApiFailure.NOT_FOUND)
    }

    @Test
    fun householdsAreMadeByTheServer() = runBlocking {
        answer = """{"id":"$HOME","name":"Home"}"""
        households.create("Home")
        assertThat(last().first.url.encodedPath).isEqualTo("/rest/v1/rpc/create_household")
        assertThat(last().second).isEqualTo("""{"p_name":"Home"}""")

        answer = "[]"
        assertThat(households.removeMember(HOME, ME)).isFalse()
        assertThat(last().first.method.value).isEqualTo("DELETE")
        assertThat(parameters()["household_id"]).isEqualTo("eq.$HOME")
        assertThat(parameters()["user_id"]).isEqualTo("eq.$ME")
        assertThat(last().first.headers.getAll("Prefer").orEmpty().joinToString())
            .contains("return=representation")
        answer = """[{"id":"m"}]"""
        assertThat(households.removeMember(HOME, ME)).isTrue()
    }

    @Test
    fun invitesGoThroughTheEdgeService() = runBlocking {
        answer = """{"code":"ABC234","expiresAt":"2026-01-05T10:00:00.000Z"}"""
        assertThat(households.createInvite(HOME).code).isEqualTo("ABC234")
        val (request, body) = last()
        assertThat(request.url.encodedPath)
            .isEqualTo("/functions/v1/api/household/invite/generate")
        assertThat(request.headers[HttpHeaders.Authorization]).isEqualTo("Bearer user-token")
        assertThat(request.headers["apikey"]).isEqualTo("anon-key")
        assertThat(body).isEqualTo("""{"householdId":"$HOME"}""")

        status = HttpStatusCode.Forbidden
        answer = """{"error":"reauth_required","message":"m"}"""
        val failure = failureOf { edge.post("api/account/delete") }
        assertThat(failure.code).isEqualTo("reauth_required")
    }

    @Test
    fun aPhoneIsAddedToTheAccountAndTakenOffIt() = runBlocking {
        status = HttpStatusCode.NoContent
        answer = ""
        profiles.registerPushToken("token")
        assertThat(last().first.url.encodedPath).isEqualTo("/rest/v1/rpc/register_push_token")
        assertThat(last().second).isEqualTo("""{"p_platform":"android","p_token":"token"}""")

        profiles.unregisterPushToken("token")
        assertThat(last().first.url.encodedPath).isEqualTo("/rest/v1/rpc/unregister_push_token")
        assertThat(last().second).isEqualTo("""{"p_token":"token"}""")
    }

    /** Without a session row level security changes nothing and reports success. */
    @Test
    fun aProfileChangeThatReachedNoRowIsAFailure() = runBlocking {
        val change = buildJsonObject { put("digest_enabled", JsonPrimitive(false)) }
        assertThat(failureOf { profiles.update(AUTH, change) }.failure)
            .isEqualTo(ApiFailure.SESSION_ENDED)
        assertThat(last().first.method.value).isEqualTo("PATCH")
        assertThat(parameters()["auth_id"]).isEqualTo("eq.$AUTH")

        answer = """[{"id":"$ME"}]"""
        profiles.update(AUTH, change)
    }
}
