package app.lociate.android

import android.app.Application
import android.content.Context
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.lociate.android.data.local.LociateDatabase
import app.lociate.android.data.repository.LocusRepositoryImpl
import app.lociate.android.domain.model.Locus
import app.lociate.android.domain.model.SyncStatus
import com.google.common.truth.Truth.assertThat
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
    private val repository = LocusRepositoryImpl(database.locusDao())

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
}
