package app.lociate.android

import android.app.Application
import android.net.Uri
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.work.testing.WorkManagerTestInitHelper
import app.lociate.android.data.local.entity.LocusEntity
import app.lociate.android.data.remote.api.ApiException
import app.lociate.android.data.remote.api.ApiFailure
import app.lociate.android.data.remote.api.AuthFailure
import app.lociate.android.data.remote.api.AuthState
import app.lociate.android.data.remote.api.AuthUser
import app.lociate.android.data.remote.api.EdgeApi
import app.lociate.android.data.remote.api.ProfileDto
import app.lociate.android.data.repository.AccountRepository
import app.lociate.android.data.repository.DataExporter
import app.lociate.android.data.repository.ExportedNotes
import app.lociate.android.data.repository.LocalDataEraser
import app.lociate.android.service.AlertSettings
import app.lociate.android.service.AudioRecorderService
import app.lociate.android.service.GeofenceRegistry
import app.lociate.android.ui.screen.data.DataProgress
import app.lociate.android.ui.screen.data.DataViewModel
import app.lociate.android.util.SecurePreferences
import com.google.common.truth.Truth.assertThat
import io.mockk.coVerify
import io.mockk.mockk
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.io.OutputStream
import java.util.TimeZone
import java.util.zip.ZipInputStream
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import org.junit.After
import org.junit.Assert.assertThrows
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

/** US-239, US-240, US-245, US-330. */
@RunWith(AndroidJUnit4::class)
@Config(application = Application::class)
class AccountDataTest {

    @get:Rule
    val main = MainDispatcherRule()

    @get:Rule
    val resetWorkManager = ResetWorkManagerRule()

    private val f = ServerFixture()
    private val auth = AuthFixture(CoroutineScope(Dispatchers.Unconfined))
    private var answer: ApiException? = null
    private val posts = mutableListOf<String>()
    private val edge = object : EdgeApi {
        override suspend fun post(path: String, body: Map<String, String>): JsonObject {
            posts += path
            answer?.let { throw it }
            return JsonObject(emptyMap())
        }
    }
    private val eraser = LocalDataEraser(
        f.context,
        f.database,
        f.geofences,
        GeofenceRegistry(f.preferences),
        f.sync,
        f.preferences,
        mockk(relaxed = true),
        AlertSettings(f.preferences)
    )
    private val exporter = DataExporter(f.context, f.loci)
    private val recording = File(AudioRecorderService.audioDirectory(f.context), "a.m4a")

    private fun note(id: String, audio: String = recording.path) = LocusEntity(
        id = id, latitude = 1.0, longitude = 2.0, audioFilePath = audio, transcription = "text $id"
    )

    @Before
    fun setUp() = runBlocking {
        WorkManagerTestInitHelper.initializeTestWorkManager(f.context)
        recording.writeText("sound")
        f.loci.insert(note("one"))
        f.preferences.putString("something", "of the account")
        f.preferences.putBoolean(SecurePreferences.KEY_BIOMETRIC_ENABLED, true)
        f.householdRemote.snapshot = household(ownerId = ME)
        f.profiles.refresh(AUTH)
        auth.gateway.stored = AuthUser(AUTH, "me@example.org")
        auth.repository.restoreSession()
    }

    @After
    fun tearDown() {
        models.forEach { it.stop() }
        f.close()
    }

    private val models = mutableListOf<DataViewModel>()

    private fun viewModel() = DataViewModel(
        exporter,
        AccountRepository(
            edge,
            auth.repository,
            f.profiles,
            f.loci,
            f.remover,
            eraser,
            f.preferences
        ),
        auth.repository,
        f.profiles,
        f.households,
        f.entitlements
    ).also { model ->
        models += model
        // Until the account and the household have been read.
        runBlocking { model.uiState.first { it.email != null && it.ownedHousehold != null } }
    }

    private fun DataViewModel.await(isReached: (DataProgress) -> Boolean): DataProgress =
        runBlocking { withTimeout(5_000) { uiState.first { isReached(it.progress) }.progress } }

    private fun DataViewModel.awaitDeleted() = await { it.isDeleted }
    private fun DataViewModel.awaitError() = await { it.deleteError != null && !it.isDeleting }

    private fun notes() = runBlocking { f.loci.getAllIds() }

    @Test
    fun aFailedDeletionKeepsEverythingAndCanBeRepeated() {
        val model = viewModel()
        answer = ApiException(ApiFailure.SERVER, "internal_error")
        model.deleteAccount()
        assertThat(model.awaitError().isDeleted).isFalse()
        assertThat(notes()).containsExactly("one")
        assertThat(recording.exists()).isTrue()
        assertThat(auth.repository.authState.value).isInstanceOf(AuthState.Authenticated::class.java)

        answer = null
        model.deleteAccount()
        model.awaitDeleted()
    }

    @Test
    fun deletingTheAccountEmptiesThePhone() {
        val model = viewModel()
        assertThat(model.uiState.value.ownedHousehold).isEqualTo("Home")
        model.deleteAccount()
        model.awaitDeleted()

        assertThat(posts).containsExactly("api/account/delete")
        assertThat(notes()).isEmpty()
        assertThat(recording.exists()).isFalse()
        assertThat(runBlocking { f.profiles.profile.first() }).isNull()
        assertThat(f.preferences.getString("something")).isNull()
        assertThat(auth.repository.authState.value).isEqualTo(AuthState.Unauthenticated)
        assertThat(auth.gateway.signOuts).isEqualTo(1)
        coVerify { f.geofences.removeGeofence("one") }
        // It protects the phone, and only somebody who can open it may turn it off.
        assertThat(f.preferences.getBoolean(SecurePreferences.KEY_BIOMETRIC_ENABLED)).isTrue()
    }

    @Test
    fun theScreenSaysWhenAnotherAccountsNotesStay() {
        assertThat(viewModel().uiState.value.keepsOtherNotes).isFalse()
        runBlocking {
            f.loci.insert(note("shared").copy(ownerUserId = OTHER, isFromHousehold = true))
        }
        assertThat(viewModel().uiState.value.keepsOtherNotes).isFalse()
        runBlocking { f.loci.insert(note("theirs").copy(ownerUserId = OTHER)) }
        val model = viewModel()
        assertThat(runBlocking { withTimeout(5_000) { model.uiState.first { it.keepsOtherNotes } } })
            .isNotNull()
    }

    @Test
    fun anOldSignInAsksForThePasswordAndThenDeletes() {
        val model = viewModel()
        answer = ApiException(ApiFailure.REFUSED, AccountRepository.REAUTH_REQUIRED)
        model.deleteAccount()
        assertThat(model.await { it.needsPassword && !it.isDeleting }.deleteError).isNull()

        auth.gateway.failure = AuthFailure.INVALID_CREDENTIALS
        model.confirmWithPassword("wrong")
        model.awaitError()
        assertThat(posts).hasSize(1)

        auth.gateway.failure = null
        answer = null
        model.confirmWithPassword("right")
        model.awaitDeleted()
        assertThat(notes()).isEmpty()
    }

    @Test
    fun theExportHoldsEveryNoteAndItsRecording() {
        runBlocking {
            f.loci.insert(note("two").copy(isArchived = true, audioFilePath = "/gone.m4a"))
            f.loci.insert(note("deleted").copy(deletedAt = 5))
        }
        val output = ByteArrayOutputStream()
        val file = Uri.parse("content://documents/export.zip")
        shadowOf(f.context.contentResolver).registerOutputStream(file, output)
        val model = viewModel()
        model.export(file)
        assertThat(model.await { it.exportedNotes != null }.exportedNotes).isEqualTo(2)

        val entries = mutableMapOf<String, String>()
        ZipInputStream(output.toByteArray().inputStream()).use { zip ->
            generateSequence { zip.nextEntry }
                .forEach { entries[it.name] = zip.readBytes().decodeToString() }
        }
        assertThat(entries.keys).containsExactly("audio/one.m4a", DataExporter.NOTES_FILE)
        assertThat(entries["audio/one.m4a"]).isEqualTo("sound")
        val notes = Json.decodeFromString<ExportedNotes>(entries.getValue("notes.json")).notes
        assertThat(notes.map { it.id to it.audio })
            .containsExactly("one" to "audio/one.m4a", "two" to null)
    }

    @Test
    fun aFailedExportSaysSo() {
        val file = Uri.parse("content://documents/full.zip")
        shadowOf(f.context.contentResolver).registerOutputStreamSupplier(file) {
            object : OutputStream() {
                override fun write(b: Int) = throw IOException("disk full")
            }
        }
        val model = viewModel()
        model.export(file)
        assertThat(model.await { it.exportFailed }.exportedNotes).isNull()
    }

    @Test
    fun nameSummaryAndTimeZoneAreWrittenToTheServer() = runBlocking {
        assertThat(f.profileRemote.updates.map { it.second }).containsExactly(
            JsonObject(mapOf("timezone" to JsonPrimitive(TimeZone.getDefault().id)))
        )
        f.profiles.updateDisplayName("Ann")
        f.profiles.setDigestEnabled(false)
        assertThat(f.profileRemote.updates.drop(1)).containsExactly(
            AUTH to JsonObject(mapOf("display_name" to JsonPrimitive("Ann"))),
            AUTH to JsonObject(mapOf("digest_enabled" to JsonPrimitive(false)))
        ).inOrder()
        with(f.profiles.profile.first()!!) {
            assertThat(displayName).isEqualTo("Ann")
            assertThat(digestEnabled).isFalse()
        }
    }

    @Test
    fun aChangeTheServerRefusedIsNotKept() {
        f.profileRemote.failure = ApiFailure.OFFLINE
        assertThrows(ApiException::class.java) {
            runBlocking { f.profiles.setDigestEnabled(false) }
        }
        assertThrows(ApiException::class.java) {
            runBlocking { f.profiles.updateDisplayName("Ann") }
        }
        with(runBlocking { f.profiles.profile.first()!! }) {
            assertThat(digestEnabled).isTrue()
            assertThat(displayName).isEqualTo("Me")
        }
    }

    /** A summary turned off on another phone is off here too. */
    @Test
    fun theSettingComesFromTheServer() {
        f.profileRemote.profile = ProfileDto(id = ME, displayName = "Me", digestEnabled = false)
        runBlocking { f.profiles.refresh(AUTH) }
        assertThat(runBlocking { f.profiles.profile.first()!!.digestEnabled }).isFalse()
    }
}
