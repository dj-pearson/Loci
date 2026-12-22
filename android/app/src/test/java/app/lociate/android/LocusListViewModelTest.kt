package app.lociate.android

import android.app.Application
import android.location.Location
import androidx.lifecycle.SavedStateHandle
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.lociate.android.data.remote.api.AuthRepository
import app.lociate.android.data.remote.api.AuthState
import app.lociate.android.data.remote.api.SyncProgress
import app.lociate.android.data.remote.api.SyncRepository
import app.lociate.android.domain.model.LocusCategory
import app.lociate.android.domain.model.SubscriptionTier
import app.lociate.android.service.LocationService
import app.lociate.android.service.SyncProblem
import app.lociate.android.ui.screen.archive.ArchivedViewModel
import app.lociate.android.ui.screen.map.LocusListViewModel
import app.lociate.android.ui.screen.map.NotePeriod
import app.lociate.android.ui.screen.map.NoteSort
import app.lociate.android.util.HapticManager
import app.lociate.android.util.NetworkMonitor
import app.lociate.android.widget.WidgetUpdater
import com.google.common.truth.Truth.assertThat
import io.mockk.coEvery
import io.mockk.coVerify
import io.mockk.every
import io.mockk.mockk
import io.mockk.verify
import java.time.LocalDate
import java.time.ZoneId
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.runTest
import org.junit.After
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.annotation.Config

/** US-333 and US-337: archive, undo, order, selection and refresh, on the real database. */
@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(AndroidJUnit4::class)
@Config(application = Application::class)
class LocusListViewModelTest {

    private val dispatcher = UnconfinedTestDispatcher()

    @get:Rule
    val mainDispatcher = MainDispatcherRule(dispatcher)

    private val f = NoteFixture()
    private val saved = SavedStateHandle()
    private val location = mockk<LocationService> {
        coEvery { lastKnownLocation() } returns null
        coEvery { currentLocation(any()) } returns null
    }
    private val online = MutableStateFlow(true)
    private val auth = MutableStateFlow<AuthState>(AuthState.Unauthenticated)
    private val progress = MutableStateFlow(SyncProgress())

    private val haptics = mockk<HapticManager>(relaxed = true)

    private fun viewModel() = LocusListViewModel(
        saved,
        f.repository,
        location,
        WidgetUpdater(f.context, inMemoryPreferences()),
        mockk<SyncRepository> { every { progress } returns this@LocusListViewModelTest.progress },
        f.syncScheduler,
        mockk<NetworkMonitor> { every { isConnected } returns online },
        mockk<AuthRepository> { every { authState } returns auth },
        f.entitlements,
        haptics,
        TestScope(dispatcher)
    )

    private fun test(block: suspend TestScope.(LocusListViewModel) -> Unit) =
        runTest(dispatcher) {
            val viewModel = viewModel()
            backgroundScope.launch { viewModel.state.collect {} }
            block(viewModel)
        }

    @After
    fun tearDown() = f.close()

    private val LocusListViewModel.shown get() = state.value.sections.flatMap { it.notes }
    private val LocusListViewModel.shownIds get() = shown.map { it.id }

    // --- Archive ---

    @Test
    fun archivingTakesTheNoteAwayAndUndoBringsItBack() = test { viewModel ->
        val id = f.add()
        viewModel.archive(listOf(id))
        verify(exactly = 1) { haptics.archived() }

        assertThat(viewModel.shownIds).isEmpty()
        val archived = f.dao.getById(id)!!
        assertThat(archived.isArchived).isTrue()
        assertThat(archived.syncStatus).isEqualTo("MODIFIED")
        assertThat(archived.needsSync).isTrue()
        coVerify(exactly = 1) { f.geofences.removeGeofence(id) }
        verify(exactly = 1) { f.geofences.requestReconcile() }

        assertThat(viewModel.archived.value).containsExactly(id)
        viewModel.undoArchive()
        assertThat(viewModel.archived.value).isNull()
        assertThat(viewModel.shownIds).containsExactly(id)
        assertThat(f.dao.getById(id)!!.isArchived).isFalse()
        // Reconciling registers the geofence again.
        verify(exactly = 2) { f.geofences.requestReconcile() }
    }

    @Test
    fun aSelectionIsArchivedAndUndoneTogether() = test { viewModel ->
        val ids = List(3) { f.add("note $it") }
        viewModel.startSelecting(ids[0])
        viewModel.toggleSelected(ids[1])
        viewModel.archive(viewModel.state.value.selected)
        assertThat(viewModel.shownIds).containsExactly(ids[2])
        assertThat(viewModel.state.value.isSelecting).isFalse()

        viewModel.undoArchive()
        assertThat(viewModel.shownIds).containsExactlyElementsIn(ids)
    }

    @Test
    fun undoIgnoresTheFreeLimitAndRestoringLaterDoesNot() = test { viewModel ->
        val ids = List(10) { f.add("note $it") }
        viewModel.archive(ids.take(1))
        viewModel.undoArchive()
        assertThat(viewModel.shown).hasSize(10)

        viewModel.archive(ids.take(1))
        f.add("the tenth again")
        val archive = ArchivedViewModel(f.archivedNotes, f.repository, TestScope(dispatcher))
        backgroundScope.launch { archive.notes.collect {} }
        assertThat(archive.notes.value!!.map { it.id.toString() }).containsExactly(ids[0])

        archive.restore(ids[0])
        assertThat(archive.isAtNoteLimit.value).isTrue()
        assertThat(f.dao.getById(ids[0])!!.isArchived).isTrue()

        f.tier.value = SubscriptionTier.PREMIUM
        archive.restore(ids[0])
        assertThat(archive.isAtNoteLimit.value).isFalse()
        assertThat(viewModel.shownIds).contains(ids[0])
        assertThat(archive.notes.value).isEmpty()
    }

    @Test
    fun anotherMembersNoteCannotBeSelectedOrArchived() = test { viewModel ->
        f.signInAs(ME)
        val theirs = f.add(sharedBy = "Ben")
        assertThat(viewModel.shown.single().isMine).isFalse()
        viewModel.startSelecting(theirs)
        assertThat(viewModel.state.value.selected).isEmpty()
        viewModel.archive(listOf(theirs))
        assertThat(viewModel.shownIds).containsExactly(theirs)
        assertThat(f.dao.getById(theirs)!!.needsSync).isFalse()
    }

    @Test
    fun aNoteHiddenByTheFilterLeavesTheSelection() = test { viewModel ->
        val food = f.add(category = "FOOD")
        val home = f.add(category = "HOME")
        viewModel.startSelecting(food)
        viewModel.toggleSelected(home)
        viewModel.selectCategory(LocusCategory.FOOD)
        assertThat(viewModel.state.value.selected).containsExactly(food)
        viewModel.selectCategory(LocusCategory.TIP)
        assertThat(viewModel.state.value.sections).isEmpty()
        assertThat(viewModel.state.value.isEmpty).isFalse()
    }

    @Test
    fun deletingRemovesTheNoteAndItsGeofence() = test { viewModel ->
        val id = f.add()
        viewModel.delete(listOf(id))
        assertThat(viewModel.shownIds).isEmpty()
        assertThat(f.dao.getById(id)).isNull()
        coVerify { f.geofences.removeGeofence(id) }
    }

    // --- Order ---

    @Test
    fun dateOrdersAreGroupedByDay() = test { viewModel ->
        val zone = ZoneId.systemDefault()
        fun daysAgo(days: Long) = LocalDate.now(zone).minusDays(days).atStartOfDay(zone)
            .toInstant().toEpochMilli()
        val today = f.add("today", createdAt = daysAgo(0))
        val yesterday = f.add("yesterday", createdAt = daysAgo(1))
        val lastWeek = f.add("a week ago", createdAt = daysAgo(7))
        val old = f.add("old", createdAt = daysAgo(8))

        val newest = viewModel.state.value.sections
        assertThat(newest.map { it.period }).containsExactly(
            NotePeriod.TODAY,
            NotePeriod.THIS_WEEK,
            NotePeriod.EARLIER
        ).inOrder()
        assertThat(viewModel.shownIds)
            .containsExactly(today, yesterday, lastWeek, old).inOrder()

        viewModel.setSort(NoteSort.OLDEST)
        assertThat(viewModel.shownIds)
            .containsExactly(old, lastWeek, yesterday, today).inOrder()
        assertThat(viewModel.state.value.sections.first().period).isEqualTo(NotePeriod.EARLIER)
    }

    @Test
    fun nearestIsMeasuredFromTheUserAndSurvivesARestart() = test { viewModel ->
        val far = f.add("far", latitude = 3.0)
        val near = f.add("near", latitude = 1.1)
        coEvery { location.lastKnownLocation() } returns Location("test").apply {
            latitude = 1.0
            longitude = 1.0
        }
        viewModel.setSort(NoteSort.NEAREST)
        assertThat(viewModel.shownIds).containsExactly(near, far).inOrder()
        assertThat(viewModel.shown.first().distanceMeters!!).isWithin(200.0).of(11_119.0)
        assertThat(viewModel.state.value.sections.single().period).isNull()

        val restarted = viewModel()
        backgroundScope.launch { restarted.state.collect {} }
        assertThat(restarted.shownIds).containsExactly(near, far).inOrder()
    }

    @Test
    fun withoutAPositionNearestIsRefusedWithAReason() = test { viewModel ->
        f.add()
        viewModel.setSort(NoteSort.NEAREST)
        assertThat(viewModel.isLocationUnknown.value).isTrue()
        assertThat(viewModel.state.value.sort).isEqualTo(NoteSort.NEWEST)
    }

    // --- Sync ---

    @Test
    fun pullingDownSyncsOnlyForASignedInPaidUser() = test { viewModel ->
        viewModel.refresh()
        auth.value = AuthState.Authenticated("id", "a@b.co")
        viewModel.refresh()
        f.tier.value = SubscriptionTier.PREMIUM
        auth.value = AuthState.Unauthenticated
        viewModel.refresh()
        verify(exactly = 0) { f.syncScheduler.syncNow() }

        auth.value = AuthState.Authenticated("id", "a@b.co")
        assertThat(viewModel.canRefresh.value).isTrue()
        viewModel.refresh()
        verify(exactly = 1) { f.syncScheduler.syncNow() }
        assertThat(viewModel.isRefreshing.value).isTrue()
        progress.value = SyncProgress(isRunning = true)
        progress.value = SyncProgress()
        assertThat(viewModel.isRefreshing.value).isFalse()
    }

    @Test
    fun theBannersFollowTheConnectionAndTheLastSync() = test { viewModel ->
        backgroundScope.launch { viewModel.syncProblem.collect {} }
        online.value = false
        assertThat(viewModel.isOnline.value).isFalse()
        progress.value = SyncProgress(problem = SyncProblem.SERVER)
        assertThat(viewModel.syncProblem.value).isEqualTo(SyncProblem.SERVER)
        progress.value = SyncProgress(problem = SyncProblem.OFFLINE)
        assertThat(viewModel.syncProblem.value).isNull()
    }

    /** Only what the household sent is off limits, also when both authors are in it. */
    @Test
    fun aNoteAnotherAccountRecordedHereIsNotAFamilyNote() = test { viewModel ->
        f.signInAs(ME)
        f.joinHousehold()
        val recordedHere = f.add(sharedBy = "Ben", isRecordedHere = true)
        val received = f.add(sharedBy = "Ben")
        assertThat(viewModel.shown.associate { it.id to it.isMine })
            .containsExactly(recordedHere, true, received, false)

        viewModel.startSelecting(recordedHere)
        viewModel.toggleSelected(received)
        assertThat(viewModel.state.value.selected).containsExactly(recordedHere)

        viewModel.archive(listOf(recordedHere))
        assertThat(viewModel.shownIds).containsExactly(received)
        assertThat(f.repository.observeArchived().first().map { it.id.toString() })
            .containsExactly(recordedHere)
    }
}
