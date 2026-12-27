package app.lociate.android

import android.app.Application
import android.content.Context
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.lociate.android.data.local.LociateDatabase
import app.lociate.android.data.repository.LocalNoteRemover
import app.lociate.android.data.repository.LocusRepositoryImpl
import app.lociate.android.domain.model.Locus
import app.lociate.android.domain.model.SyncStatus
import app.lociate.android.service.GeofenceService
import com.google.common.truth.Truth.assertThat
import io.mockk.coVerify
import io.mockk.mockk
import io.mockk.verify
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.annotation.Config

@RunWith(AndroidJUnit4::class)
@Config(application = Application::class)
class LocusRepositoryTest {

    private val database = Room.inMemoryDatabaseBuilder(
        ApplicationProvider.getApplicationContext<Context>(),
        LociateDatabase::class.java
    ).allowMainThreadQueries().build()
    private val geofences = mockk<GeofenceService>(relaxed = true)
    private val repository = LocusRepositoryImpl(
        database.locusDao(),
        geofences,
        LocalNoteRemover(
            ApplicationProvider.getApplicationContext(),
            database.locusDao(),
            geofences,
            mockk(relaxed = true)
        ),
        mockk(relaxed = true)
    )

    @After
    fun close() = database.close()

    /** US-316: the edit starts from a row that says it is synced, and must not stay so. */
    @Test
    fun editingASyncedNoteQueuesItAgain() = runBlocking {
        val note = Locus(latitude = 1.0, longitude = 1.0, audioFilePath = "/a.m4a")
        repository.save(note)
        repository.updateSyncStatus(note.id.toString(), SyncStatus.SYNCED.name)
        assertThat(repository.getUnsynced()).isEmpty()

        val synced = checkNotNull(repository.getById(note.id.toString()))
        repository.update(synced.copy(transcription = "edited"))

        val queued = repository.getUnsynced().single()
        assertThat(queued.transcription).isEqualTo("edited")
        assertThat(queued.syncStatus).isEqualTo(SyncStatus.MODIFIED)
    }

    /** US-320: a note that is gone must stop ringing, and a new one must start. */
    @Test
    fun changesToTheListReachTheGeofences() = runBlocking {
        val note = Locus(latitude = 1.0, longitude = 1.0, audioFilePath = "/a.m4a")
        val id = note.id.toString()

        repository.save(note)
        verify(exactly = 1) { geofences.requestReconcile() }
        repository.archive(id)
        coVerify(exactly = 1) { geofences.removeGeofence(id) }
        repository.unarchive(id)
        repository.delete(id)
        coVerify(exactly = 2) { geofences.removeGeofence(id) }
        verify(exactly = 4) { geofences.requestReconcile() }
    }

    @Test
    fun aLateAddressDoesNotReplaceOneThatIsThere() = runBlocking {
        val note = Locus(latitude = 1.0, longitude = 1.0, audioFilePath = "/a.m4a")
        val id = note.id.toString()
        repository.save(note)
        repository.fillLocationName(id, "Main Street")
        repository.fillLocationName(id, "Elsewhere")
        assertThat(repository.getById(id)?.locationName).isEqualTo("Main Street")
    }
}
