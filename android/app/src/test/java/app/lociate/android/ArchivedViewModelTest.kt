package app.lociate.android

import android.app.Application
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.lociate.android.domain.model.Locus
import app.lociate.android.domain.model.SubscriptionTier
import app.lociate.android.ui.screen.archive.ArchivedViewModel
import com.google.common.truth.Truth.assertThat
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.annotation.Config

/** US-342: archived notes come back or go for good, within the plan. */
@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(AndroidJUnit4::class)
@Config(application = Application::class)
class ArchivedViewModelTest {

    @get:Rule
    val mainDispatcher = MainDispatcherRule(UnconfinedTestDispatcher())

    private val f = NoteFixture()
    private val viewModel =
        ArchivedViewModel(f.archivedNotes, f.repository, CoroutineScope(Dispatchers.Unconfined))

    @After
    fun tearDown() = f.close()

    private suspend fun awaitNotes(isExpected: (List<Locus>) -> Boolean) =
        withTimeout(10_000) { viewModel.notes.first { it != null && isExpected(it) } }!!

    @Test
    fun onlyArchivedNotesAreListedAndRestoringRemovesThem() = runBlocking {
        val archived = f.add("old", isArchived = true)
        f.add("current")
        assertThat(awaitNotes { it.isNotEmpty() }.map { it.id.toString() }).containsExactly(archived)

        viewModel.restore(archived)
        awaitNotes { it.isEmpty() }
        assertThat(f.dao.getById(archived)!!.isArchived).isFalse()
        assertThat(viewModel.isAtNoteLimit.value).isFalse()
    }

    @Test
    fun aFullFreePlanRefusesTheNoteAndSaysSoOnce() = runBlocking {
        val archived = f.add("old", isArchived = true)
        repeat(SubscriptionTier.FREE.maxLoci) { f.add("note $it") }

        viewModel.restore(archived)
        withTimeout(10_000) { viewModel.isAtNoteLimit.first { it } }
        assertThat(f.dao.getById(archived)!!.isArchived).isTrue()

        viewModel.onNoteLimitShown()
        assertThat(viewModel.isAtNoteLimit.value).isFalse()
    }

    @Test
    fun aDeletedNoteIsGone() = runBlocking {
        val archived = f.add("old", isArchived = true)
        awaitNotes { it.size == 1 }
        viewModel.delete(archived)
        awaitNotes { it.isEmpty() }
        assertThat(f.dao.getById(archived)).isNull()
    }

    /** It never counted towards this account's limit, so it needs no room. */
    @Test
    fun aFullFreePlanStillRestoresWhatAnotherAccountRecordedHere() = runBlocking {
        f.signInAs(ME)
        val archived = f.add("old", isArchived = true, owner = OTHER)
        repeat(SubscriptionTier.FREE.maxLoci) { f.add("note $it", owner = ME) }

        viewModel.restore(archived)
        awaitNotes { it.isEmpty() }
        assertThat(f.dao.getById(archived)!!.isArchived).isFalse()
        assertThat(viewModel.isAtNoteLimit.value).isFalse()
    }
}
