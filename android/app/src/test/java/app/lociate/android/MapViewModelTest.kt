package app.lociate.android

import android.app.Application
import android.location.Location
import androidx.lifecycle.SavedStateHandle
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.lociate.android.domain.model.LocusCategory
import app.lociate.android.service.LocationService
import app.lociate.android.ui.screen.map.MapMove
import app.lociate.android.ui.screen.map.MapState
import app.lociate.android.ui.screen.map.MapViewModel
import app.lociate.android.util.NetworkMonitor
import app.lociate.android.widget.WidgetUpdater
import com.google.common.truth.Truth.assertThat
import io.mockk.coEvery
import io.mockk.every
import io.mockk.mockk
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.annotation.Config

/** US-342: what the map shows, and where it goes. */
@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(AndroidJUnit4::class)
@Config(application = Application::class)
class MapViewModelTest {

    @get:Rule
    val mainDispatcher = MainDispatcherRule(UnconfinedTestDispatcher())

    private val f = NoteFixture()
    private val fix = CompletableDeferred<Location?>()
    private val location = mockk<LocationService>(relaxed = true) {
        every { hasLocationPermission } returns false
        coEvery { currentLocation(any()) } coAnswers { fix.await() }
        coEvery { lastKnownLocation() } returns null
    }
    private val savedState = SavedStateHandle()
    private val widget = WidgetUpdater(f.context, inMemoryPreferences())

    private fun viewModel() = MapViewModel(
        savedState,
        f.repository,
        location,
        widget,
        mockk<NetworkMonitor> { every { isConnected } returns MutableStateFlow(true) }
    )

    @After
    fun tearDown() = f.close()

    private suspend fun MapViewModel.content(isExpected: (MapState.Content) -> Boolean) =
        withTimeout(10_000) { state.first { it is MapState.Content && isExpected(it) } } as MapState.Content

    @Test
    fun noNotesIsEmptyAndTheFirstOneChangesThat() = runBlocking<Unit> {
        val viewModel = viewModel()
        withTimeout(10_000) { viewModel.state.first { it == MapState.Empty } }
        f.add("first")
        viewModel.content { it.notes.size == 1 }
    }

    @Test
    fun theChosenCategoryIsShownAndSurvivesTheScreen() = runBlocking<Unit> {
        f.add("soup", category = "FOOD")
        f.add("key", category = "HOME")
        val viewModel = viewModel()
        viewModel.content { it.notes.size == 2 }

        viewModel.selectCategory(LocusCategory.FOOD)
        assertThat(viewModel.content { it.notes.size == 1 }.notes.single().note.transcription)
            .isEqualTo("soup")
        assertThat(viewModel().content { true }.category).isEqualTo(LocusCategory.FOOD)

        // None of these is not the same as none at all.
        viewModel.selectCategory(LocusCategory.TRAVEL)
        viewModel.content { it.notes.isEmpty() }

        viewModel.selectCategory(null)
        viewModel.content { it.notes.size == 2 }
    }

    @Test
    fun recentringWaitsForAPositionAndSaysWhenThereIsNone() {
        val viewModel = viewModel()
        viewModel.recentre()
        assertThat(viewModel.isLocating.value).isTrue()
        assertThat(viewModel.move.value).isNull()

        fix.complete(Location("test").apply { latitude = 51.5; longitude = -0.12 })
        assertThat(viewModel.isLocating.value).isFalse()
        assertThat(viewModel.move.value).isEqualTo(MapMove.To(51.5, -0.12))
        viewModel.onMoved()
        assertThat(viewModel.move.value).isNull()

        coEvery { location.currentLocation(any()) } returns null
        viewModel.recentre()
        assertThat(viewModel.move.value).isEqualTo(MapMove.Unknown)
    }

    @Test
    fun aPermissionGrantedElsewhereIsNoticedOnReturn() {
        val viewModel = viewModel()
        assertThat(viewModel.hasLocationPermission.value).isFalse()
        every { location.hasLocationPermission } returns true
        viewModel.refreshPermission()
        assertThat(viewModel.hasLocationPermission.value).isTrue()
    }

    @Test
    fun theMapOpensWhereTheUserWasLastSeen() = runBlocking {
        assertThat(viewModel().startPosition()).isNull()
        coEvery { location.lastKnownLocation() } returns
            Location("test").apply { latitude = 40.7; longitude = -74.0 }
        assertThat(viewModel().startPosition()).isEqualTo(40.7 to -74.0)
    }
}
