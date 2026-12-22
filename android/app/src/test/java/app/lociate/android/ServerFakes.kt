package app.lociate.android

import android.content.Context
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import app.lociate.android.data.local.LociateDatabase
import app.lociate.android.data.local.entity.HouseholdEntity
import app.lociate.android.data.local.entity.HouseholdMemberEntity
import app.lociate.android.data.remote.api.ApiException
import app.lociate.android.data.remote.api.ApiFailure
import app.lociate.android.data.remote.api.HouseholdRemote
import app.lociate.android.data.remote.api.HouseholdRepository
import app.lociate.android.data.remote.api.HouseholdSnapshot
import app.lociate.android.data.remote.api.Invite
import app.lociate.android.data.remote.api.InvitePreview
import app.lociate.android.data.remote.api.LocusPage
import app.lociate.android.data.remote.api.ProfileDto
import app.lociate.android.data.remote.api.ProfileRemote
import app.lociate.android.data.remote.api.ProfileRepository
import app.lociate.android.data.remote.api.SyncRemote
import app.lociate.android.data.remote.api.SyncRepository
import app.lociate.android.data.remote.dto.LocusRow
import app.lociate.android.data.remote.dto.LocusUpload
import app.lociate.android.data.repository.EntitlementRepository
import app.lociate.android.data.repository.LocalNoteRemover
import app.lociate.android.data.repository.LocusRepositoryImpl
import app.lociate.android.domain.model.SubscriptionTier
import app.lociate.android.service.GeofenceService
import app.lociate.android.service.SyncScheduler
import app.lociate.android.widget.WidgetUpdater
import io.mockk.coEvery
import io.mockk.every
import io.mockk.mockk
import java.time.Instant
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.serialization.json.JsonObject

internal const val AUTH = "auth-me"
internal const val ME = "11111111-0000-4000-8000-000000000001"
internal const val OTHER = "22222222-0000-4000-8000-000000000002"
internal const val HOME = "33333333-0000-4000-8000-000000000003"

/** `public.loci` and its bucket, with the rules of docs/API_CONTRACT.md that sync relies on. */
class FakeSyncRemote : SyncRemote {
    val rows = linkedMapOf<String, LocusRow>()
    val audio = mutableMapOf<String, ByteArray>()
    val pushes = mutableListOf<LocusUpload>()
    val announced = mutableListOf<String>()
    var auth: String? = AUTH
    var pageSize = SyncRemote.PAGE_SIZE
    var refuse: (LocusUpload) -> ApiFailure? = { null }

    /** The stored row, when the server keeps it instead of what was sent. */
    var answer: (LocusUpload) -> LocusRow? = { null }
    var whilePushing: suspend (LocusUpload) -> Unit = {}
    var whileAnnouncing: suspend (String) -> Unit = {}
    private var clock = Instant.parse("2026-01-01T00:00:00Z")

    /** The server's `now()`, later on every write. */
    fun tick(): String {
        clock = clock.plusSeconds(120)
        return clock.toString().replace("Z", ".123456+00:00")
    }

    fun put(row: LocusRow) {
        rows[row.id] = row.copy(updatedAt = tick())
    }

    override suspend fun authId() = auth

    override suspend fun push(note: LocusUpload): LocusRow {
        whilePushing(note)
        refuse(note)?.let { throw ApiException(it) }
        pushes += note
        answer(note)?.let { return it }
        val point = Regex("POINT\\((\\S+) (\\S+)\\)").find(note.location)!!.groupValues
        put(
            LocusRow(
                id = note.id,
                userId = note.userId,
                householdId = note.householdId,
                latitude = point[2].toDouble(),
                longitude = point[1].toDouble(),
                locationName = note.locationName,
                audioUrl = note.audioUrl,
                transcription = note.transcription,
                category = note.category,
                isShared = note.isShared,
                createdByName = "Me",
                isArchived = note.isArchived,
                createdAt = note.createdAt,
                updatedAt = "",
                clientUpdatedAt = note.clientUpdatedAt,
                deletedAt = note.deletedAt
            )
        )
        return rows.getValue(note.id)
    }

    private fun page(since: String?, offset: Int, isWanted: (LocusRow) -> Boolean): LocusPage {
        val found = rows.values
            .filter(isWanted)
            .filter { since == null || LocusRow.millis(it.updatedAt) >= LocusRow.millis(since) }
            .sortedWith(compareBy({ LocusRow.millis(it.updatedAt) }, { it.id }))
            .drop(offset)
            .take(pageSize)
        // The repository compares with the real page size, so a full page has to claim it.
        return LocusPage(found, if (found.size == pageSize) SyncRemote.PAGE_SIZE else found.size)
    }

    override suspend fun ownNotes(userId: String, since: String?, offset: Int) =
        page(since, offset) { it.userId == userId }

    override suspend fun sharedNotes(householdId: String, since: String?, offset: Int) =
        page(since, offset) { it.householdId == householdId && it.isShared }

    override suspend fun sharedNoteIds(householdId: String) =
        rows.values.filter { it.householdId == householdId && it.isShared }.map { it.id }.toSet()

    override suspend fun uploadAudio(path: String, audio: ByteArray) {
        this.audio[path] = audio
    }

    override suspend fun downloadAudio(path: String) =
        audio[path] ?: throw ApiException(ApiFailure.NOT_FOUND)

    override suspend fun removeAudio(paths: Collection<String>) {
        paths.forEach(audio::remove)
    }

    override suspend fun announceShare(locusId: String) {
        whileAnnouncing(locusId)
        announced += locusId
    }
}

class FakeHouseholdRemote : HouseholdRemote {
    var snapshot: HouseholdSnapshot? = null
    var failure: ApiException? = null

    /** What the server answers to a delete it did not allow: nothing. */
    var removesNothing = false
    val calls = mutableListOf<String>()

    private fun <T> answer(call: String, value: () -> T): T {
        calls += call
        failure?.let { throw it }
        return value()
    }

    override suspend fun current(userId: String) = answer("current") { snapshot }
    override suspend fun create(name: String) = answer("create $name") {
        snapshot = household(ownerId = ME, name = name)
    }
    override suspend fun previewInvite(code: String) =
        answer("preview $code") { InvitePreview("The Millers", 2) }
    override suspend fun acceptInvite(code: String) = answer("accept $code") {
        snapshot = household(ownerId = OTHER)
    }
    override suspend fun createInvite(householdId: String) =
        answer("invite") { Invite("ABC234", 4_000_000_000_000) }
    override suspend fun removeMember(householdId: String, userId: String) =
        answer("remove $userId") {
            if (!removesNothing && userId == ME) snapshot = null
            !removesNothing
        }
    override suspend fun delete(householdId: String) = answer("delete") {
        if (!removesNothing) snapshot = null
        !removesNothing
    }
}

class FakeProfileRemote : ProfileRemote {
    var profile: ProfileDto? = ProfileDto(id = ME, displayName = "Me", timezone = null)
    var failure: ApiFailure? = null
    val updates = mutableListOf<Pair<String, JsonObject>>()

    /** Every change to where pushes go: the token, and whether it was added. */
    val pushTokens = mutableListOf<Pair<String, Boolean>>()

    override suspend fun registerPushToken(token: String) {
        failure?.let { throw ApiException(it) }
        pushTokens += token to true
    }

    override suspend fun unregisterPushToken(token: String) {
        failure?.let { throw ApiException(it) }
        pushTokens += token to false
    }

    override suspend fun fetch(authId: String): ProfileDto? {
        failure?.let { throw ApiException(it) }
        return profile
    }

    override suspend fun update(authId: String, values: JsonObject) {
        failure?.let { throw ApiException(it) }
        updates += authId to values
    }
}

internal fun household(ownerId: String, name: String = "Home") = HouseholdSnapshot(
    HouseholdEntity(HOME, name, ownerId, inviteCode = "", inviteExpiresAt = 0, createdAt = 1),
    listOf(ME, OTHER).map {
        HouseholdMemberEntity("m-$it", HOME, it, it.take(4), if (it == ownerId) "OWNER" else "MEMBER")
    }
)

/** The real repositories on an in-memory database, with only the server replaced. */
internal class ServerFixture {
    val context: Context = ApplicationProvider.getApplicationContext()
    val database = Room.inMemoryDatabaseBuilder(context, LociateDatabase::class.java)
        .allowMainThreadQueries()
        .build()
    val loci = database.locusDao()
    val remote = FakeSyncRemote()
    val householdRemote = FakeHouseholdRemote()
    val profileRemote = FakeProfileRemote()
    val preferences = inMemoryPreferences()
    val geofences = mockk<GeofenceService>(relaxed = true)
    val scheduler = mockk<SyncScheduler>(relaxed = true)
    private val widget = mockk<WidgetUpdater>(relaxed = true)

    val tier = MutableStateFlow(SubscriptionTier.PREMIUM)
    val entitlements = mockk<EntitlementRepository>(relaxed = true) {
        every { tier } returns this@ServerFixture.tier
        coEvery { acceptServerTier(any(), any()) } answers { secondArg() }
    }
    val remover = LocalNoteRemover(context, loci, geofences, widget)
    val households =
        HouseholdRepository(householdRemote, database.householdDao(), remover, scheduler)
    val profiles =
        ProfileRepository(profileRemote, database.householdDao(), households, entitlements)
    val notes = LocusRepositoryImpl(loci, geofences, remover, scheduler)
    val sync = SyncRepository(
        context, remote, loci, database.householdDao(), profiles, households, entitlements,
        remover, geofences, widget, preferences
    )

    fun close() = database.close()
}
