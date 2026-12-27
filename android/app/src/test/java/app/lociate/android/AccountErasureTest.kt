package app.lociate.android

import android.Manifest
import android.app.Application
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.work.testing.WorkManagerTestInitHelper
import app.lociate.android.data.local.converter.toDomain
import app.lociate.android.data.local.entity.AuditLogEntity
import app.lociate.android.data.local.entity.LocusEntity
import app.lociate.android.data.remote.api.ApiException
import app.lociate.android.data.remote.api.ApiFailure
import app.lociate.android.data.remote.api.AuthState
import app.lociate.android.data.remote.api.AuthUser
import app.lociate.android.data.remote.api.EdgeApi
import app.lociate.android.data.remote.api.ProfileDto
import app.lociate.android.data.remote.api.SyncRepository
import app.lociate.android.data.repository.AccountRepository
import app.lociate.android.data.repository.LocalDataEraser
import app.lociate.android.service.AlertPreferences
import app.lociate.android.service.AlertSettings
import app.lociate.android.service.AudioPlayerService
import app.lociate.android.service.AudioRecorderService
import app.lociate.android.service.GeofenceRegistry
import app.lociate.android.service.GeofenceService
import app.lociate.android.service.QuietHours
import app.lociate.android.service.RecordingDraft
import app.lociate.android.service.RecordingDraftStore
import app.lociate.android.service.SyncState
import app.lociate.android.util.AppPermissions
import app.lociate.android.util.SecurePreferences
import app.lociate.android.widget.WidgetDataSource
import com.google.android.gms.location.GeofencingClient
import com.google.android.gms.tasks.Tasks
import com.google.common.truth.Truth.assertThat
import io.mockk.every
import io.mockk.mockk
import java.io.File
import java.util.UUID
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import org.junit.After
import org.junit.Assert.assertThrows
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowMediaPlayer
import org.robolectric.shadows.util.DataSource

/**
 * US-330 on a phone that two accounts have used: [ME] deletes theirs, [OTHER] signed out before
 * and has notes that exist nowhere else.
 */
@RunWith(AndroidJUnit4::class)
@Config(application = Application::class)
class AccountErasureTest {

    @get:Rule
    val main = MainDispatcherRule()

    @get:Rule
    val resetWorkManager = ResetWorkManagerRule()

    private val f = ServerFixture()
    private val auth =
        AuthFixture(CoroutineScope(Dispatchers.Unconfined), f.preferences, f.profiles)
    private val registry = GeofenceRegistry(f.preferences)
    private val removedGeofences = mutableListOf<String>()
    private val client = mockk<GeofencingClient> {
        every { addGeofences(any(), any()) } returns Tasks.forResult(null)
        every { removeGeofences(any<List<String>>()) } answers {
            removedGeofences += firstArg<List<String>>()
            Tasks.forResult(null)
        }
    }
    private val geofences =
        GeofenceService(f.context, client, AppPermissions(f.context), registry)
    private val alerts = AlertSettings(f.preferences)
    private val drafts = RecordingDraftStore(f.context, f.preferences, f.loci)
    private var refusal: ApiException? = null

    /** Runs when the server has deleted the account and the phone has not heard yet. */
    private var whileDeleting: suspend () -> Unit = {}
    private val edge = object : EdgeApi {
        override suspend fun post(path: String, body: Map<String, String>): JsonObject {
            refusal?.let { throw it }
            whileDeleting()
            return JsonObject(emptyMap())
        }
    }
    private val eraser = LocalDataEraser(
        f.context, f.database, geofences, registry, f.sync, f.preferences,
        mockk(relaxed = true), alerts
    )
    private val accounts = AccountRepository(
        edge, auth.repository, f.profiles, f.loci, f.remover, eraser, f.preferences
    )
    private val directory = AudioRecorderService.audioDirectory(f.context)

    private val mine = note("mine", ME)
    private val unowned = note("unowned", null)
    private val received = note("received", OTHER).copy(
        isShared = true, householdId = HOME, isFromHousehold = true, serverUpdatedAt = 1,
        needsSync = false, syncStatus = "SYNCED"
    )
    private val theirs = note("theirs", OTHER)
    private val theirsArchived = note("archived", OTHER).copy(isArchived = true)
    private val theirsDeleted = note("deleted", OTHER).copy(
        deletedAt = 5, serverUpdatedAt = 1, syncStatus = "MODIFIED"
    )

    private fun note(name: String, owner: String?) = LocusEntity(
        id = UUID.nameUUIDFromBytes(name.toByteArray()).toString(),
        latitude = 1.0,
        longitude = 2.0,
        audioFilePath = File(directory, "$name.m4a").path,
        transcription = name,
        ownerUserId = owner
    )

    @Before
    fun setUp(): Unit = runBlocking {
        WorkManagerTestInitHelper.initializeTestWorkManager(f.context)
        shadowOf(ApplicationProvider.getApplicationContext<Application>()).grantPermissions(
            Manifest.permission.ACCESS_FINE_LOCATION,
            Manifest.permission.ACCESS_BACKGROUND_LOCATION
        )
        f.householdRemote.snapshot = household(ownerId = ME)
        auth.gateway.stored = AuthUser(AUTH, "me@example.org")
        auth.repository.restoreSession()
        for (note in listOf(mine, unowned, received)) add(note)
        with(f.preferences) {
            putString(SecurePreferences.KEY_SESSION, "session")
            putString(WidgetDataSource.KEY_LAST_LATITUDE, "1.0")
            putBoolean(SecurePreferences.KEY_BIOMETRIC_ENABLED, true)
        }
        f.database.auditLogDao().insert(AuditLogEntity("1", "sign_in", "hash", "phone", "1", 1))
        drafts.save(RecordingDraft(File(directory, "draft.m4a").apply { writeText("d") }.path))
        File(f.context.cacheDir, "export.zip").writeText("notes")
        Unit
    }

    @After
    fun tearDown() {
        ShadowMediaPlayer.resetStaticState()
        f.close()
    }

    private suspend fun add(note: LocusEntity) {
        f.loci.insert(note)
        if (note.deletedAt == null) File(note.audioFilePath).writeText("sound of ${note.transcription}")
    }

    private suspend fun addTheirs() {
        for (note in listOf(theirs, theirsArchived, theirsDeleted)) add(note)
    }

    private suspend fun registerAlerts() =
        geofences.reconcile(f.loci.observeAllActiveOnce().map { it.toDomain() }, 1.0, 2.0)

    private fun recordings() = directory.list().orEmpty().toList()

    private suspend fun assertAccountIsGone() {
        assertThat(auth.repository.authState.value).isEqualTo(AuthState.Unauthenticated)
        assertThat(f.profiles.profile.first()).isNull()
        assertThat(f.households.household.first()).isNull()
        assertThat(f.database.auditLogDao().count()).isEqualTo(0)
        assertThat(drafts.load()).isNull()
        assertThat(f.context.cacheDir.list()).isEmpty()
        for (key in listOf(
            SecurePreferences.KEY_SESSION,
            SecurePreferences.KEY_USER_ID,
            WidgetDataSource.KEY_LAST_LATITUDE,
            AccountRepository.KEY_PENDING_ERASURE
        )) {
            assertThat(f.preferences.getString(key)).isNull()
        }
        assertThat(f.preferences.getBoolean(SecurePreferences.KEY_BIOMETRIC_ENABLED)).isTrue()
    }

    private suspend fun assertOnlyTheirsAreLeft() {
        assertThat(f.loci.getAllIncludingDeleted())
            .containsExactly(theirs, theirsArchived, theirsDeleted)
        assertThat(recordings()).containsExactly("theirs.m4a", "archived.m4a")
    }

    @Test
    fun anotherAccountsNotesStayAndTheirRecordingsPlay(): Unit = runBlocking {
        addTheirs()
        registerAlerts()
        assertThat(accounts.keepsOtherNotes.first()).isTrue()

        assertThat(accounts.deleteAccount()).isTrue()

        assertAccountIsGone()
        assertOnlyTheirsAreLeft()

        // Nothing at the next start cleans them up either.
        auth.repository.onForeground()
        assertThat(accounts.finishErasure()).isTrue()
        drafts.deleteOrphans(now = System.currentTimeMillis() + 2 * 60 * 60 * 1000)
        assertOnlyTheirsAreLeft()

        val kept = f.loci.getById(theirs.id)!!
        assertThat(File(kept.audioFilePath).readText()).isEqualTo("sound of theirs")
        ShadowMediaPlayer.addMediaInfo(
            DataSource.toDataSource(kept.audioFilePath),
            ShadowMediaPlayer.MediaInfo(5_000, 0)
        )
        val player = AudioPlayerService()
        player.play(kept.audioFilePath)
        assertThat(player.isPlaying.value).isTrue()
        assertThat(player.hasFailed.value).isFalse()
        player.stop()
    }

    @Test
    fun onlyTheRemovedNotesStopRinging(): Unit = runBlocking {
        addTheirs()
        registerAlerts()
        val place = registry.registered().getValue(theirs.id)
        registry.markNotified(theirs.id, 7)
        registry.hold(theirs.id, 8)
        registry.hold(mine.id, 8)
        val quiet = AlertPreferences(quietHours = QuietHours(startMinute = 60, endMinute = 120))
        alerts.set(quiet)

        accounts.deleteAccount()

        assertThat(removedGeofences).containsExactly(mine.id, unowned.id, received.id)
        assertThat(registry.registered()).containsExactly(theirs.id, place)
        assertThat(registry.lastNotifiedAt(theirs.id)).isEqualTo(7)
        assertThat(registry.held()).containsExactly(theirs.id, 8L)
        assertThat(alerts.preferences.value).isEqualTo(quiet)
    }

    /** Play Services can refuse. The place is forgotten, and the id is removed later. */
    @Test
    fun anAlertThatCouldNotBeRemovedIsRemovedByTheNextReconcile(): Unit = runBlocking {
        addTheirs()
        registerAlerts()
        every { client.removeGeofences(any<List<String>>()) } returns
            Tasks.forException(IllegalStateException("unavailable"))
        accounts.deleteAccount()
        assertThat(registry.registered()[mine.id]).isEmpty()

        every { client.removeGeofences(any<List<String>>()) } returns Tasks.forResult(null)
        registerAlerts()
        assertThat(registry.registered().keys).containsExactly(theirs.id)
    }

    @Test
    fun theOtherAccountsChangesGoUpWhenItSignsInAgain(): Unit = runBlocking {
        addTheirs()
        val oldAudio = SyncRepository.remoteAudioPath(OTHER, "long-gone")
        f.remote.audio[oldAudio] = byteArrayOf(1)
        val state = SyncState(OTHER, audioToRemove = setOf(oldAudio))
        f.preferences.putString(SyncRepository.KEY_STATE, Json.encodeToString(state))

        accounts.deleteAccount()

        f.remote.auth = "auth-other"
        f.householdRemote.snapshot = null
        f.profileRemote.profile = ProfileDto(id = OTHER, displayName = "Other")
        f.sync.sync()

        assertThat(f.remote.pushes.map { it.id })
            .containsExactly(theirs.id, theirsArchived.id, theirsDeleted.id)
        assertThat(f.remote.rows.getValue(theirsDeleted.id).isDeleted).isTrue()
        assertThat(f.remote.audio.mapValues { it.value.decodeToString() }).containsExactly(
            SyncRepository.remoteAudioPath(OTHER, theirs.id), "sound of theirs",
            SyncRepository.remoteAudioPath(OTHER, theirsArchived.id), "sound of archived"
        )
        assertThat(f.loci.getAllIds()).containsExactly(theirs.id, theirsArchived.id)
    }

    @Test
    fun withNobodyElsesNotesNothingIsLeft(): Unit = runBlocking {
        registerAlerts()
        alerts.set(AlertPreferences(isEnabled = false))
        f.preferences.putString(SyncRepository.KEY_STATE, Json.encodeToString(SyncState(ME)))
        assertThat(accounts.keepsOtherNotes.first()).isFalse()

        accounts.deleteAccount()

        assertAccountIsGone()
        assertThat(f.loci.getAllIds()).isEmpty()
        assertThat(recordings()).isEmpty()
        assertThat(registry.registered()).isEmpty()
        assertThat(f.preferences.getString(SyncRepository.KEY_STATE)).isNull()
        assertThat(alerts.preferences.value).isEqualTo(AlertPreferences())
    }

    @Test
    fun aRefusalTouchesNothing(): Unit = runBlocking {
        addTheirs()
        refusal = ApiException(ApiFailure.OFFLINE)
        assertThrows(ApiException::class.java) { runBlocking { accounts.deleteAccount() } }
        assertThat(accounts.finishErasure()).isTrue()
        assertThat(f.loci.getAllIds()).hasSize(6)
        assertThat(auth.repository.authState.value).isInstanceOf(AuthState.Authenticated::class.java)
    }

    /** The profile is only cached once it could be read, and only it names the owner of a note. */
    @Test
    fun withoutACachedProfileTheOwnerIsAskedForFirst(): Unit = runBlocking {
        addTheirs()
        f.database.householdDao().clearUserProfile()
        f.profileRemote.failure = ApiFailure.OFFLINE
        assertThrows(ApiException::class.java) { runBlocking { accounts.deleteAccount() } }
        assertThat(f.loci.getAllIds()).hasSize(6)

        f.profileRemote.failure = null
        assertThat(accounts.deleteAccount()).isTrue()
        assertOnlyTheirsAreLeft()
    }

    private fun failDeletesOf(table: String) = f.database.openHelper.writableDatabase.execSQL(
        "CREATE TRIGGER fail BEFORE DELETE ON $table BEGIN SELECT RAISE(ABORT, 'disk'); END"
    )

    private fun repairDatabase() =
        f.database.openHelper.writableDatabase.execSQL("DROP TRIGGER fail")

    @Test
    fun aFailureHalfWayLosesNothingAndTheNextStartFinishes(): Unit = runBlocking {
        addTheirs()
        registerAlerts()
        whileDeleting = { failDeletesOf("audit_log") }

        assertThat(accounts.deleteAccount()).isFalse()
        // The rows and their recordings go together or not at all.
        assertThat(f.loci.getAllIds()).contains(mine.id)
        assertThat(recordings()).contains("mine.m4a")

        repairDatabase()
        // Recorded signed out, before the app was started again.
        val later = note("later", null).copy(createdAt = System.currentTimeMillis() + 1_000)
        add(later)
        assertThat(accounts.finishErasure()).isTrue()

        assertAccountIsGone()
        assertThat(f.loci.getAllIncludingDeleted())
            .containsExactly(theirs, theirsArchived, theirsDeleted, later)
        assertThat(recordings()).containsExactly("theirs.m4a", "archived.m4a", "later.m4a")
        assertThat(registry.registered().keys).containsExactly(theirs.id)
    }

    /** The rows are gone, and the app was closed before their files and alerts were. */
    @Test
    fun aRunCutShortAfterTheRowsRemovesTheRest(): Unit = runBlocking {
        addTheirs()
        registerAlerts()
        whileDeleting = { failDeletesOf("audit_log") }
        accounts.deleteAccount()
        repairDatabase()
        f.loci.deleteForAccount(ME, Long.MAX_VALUE)

        assertThat(accounts.finishErasure()).isTrue()
        assertAccountIsGone()
        assertOnlyTheirsAreLeft()
        assertThat(registry.registered().keys).containsExactly(theirs.id)
    }

    @Test
    fun finishingLaterLeavesWhoeverHasSignedInSinceAlone(): Unit = runBlocking {
        addTheirs()
        whileDeleting = { failDeletesOf("audit_log") }
        assertThat(accounts.deleteAccount()).isFalse()
        repairDatabase()
        f.profileRemote.profile = ProfileDto(id = OTHER, displayName = "Other")
        auth.repository.signIn("other@example.org", "password")

        assertThat(accounts.finishErasure()).isTrue()

        assertThat(auth.repository.authState.value).isInstanceOf(AuthState.Authenticated::class.java)
        assertThat(f.preferences.getString(SecurePreferences.KEY_USER_ID)).isNotNull()
        assertThat(f.profiles.profile.first()?.id).isEqualTo(OTHER)
        assertThat(f.loci.getAllIds()).contains(theirs.id)
        assertThat(f.loci.getAllIds()).doesNotContain(mine.id)
        assertThat(File(mine.audioFilePath).exists()).isFalse()
        assertThat(File(theirs.audioFilePath).exists()).isTrue()
        assertThat(f.preferences.getString(AccountRepository.KEY_PENDING_ERASURE)).isNull()
    }
}
