package app.lociate.android

import android.app.Application
import androidx.lifecycle.SavedStateHandle
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.lociate.android.domain.model.SubscriptionTier
import app.lociate.android.ui.screen.search.SearchState
import app.lociate.android.ui.screen.search.SearchViewModel
import com.google.common.truth.Truth.assertThat
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runTest
import org.junit.After
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.annotation.Config

/** US-337 */
@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(AndroidJUnit4::class)
@Config(application = Application::class)
class SearchViewModelTest {

    private val dispatcher = UnconfinedTestDispatcher()

    @get:Rule
    val mainDispatcher = MainDispatcherRule(dispatcher)

    private val f = NoteFixture().apply { tier.value = SubscriptionTier.PREMIUM }
    private val saved = SavedStateHandle()

    @After
    fun tearDown() = f.close()

    private fun TestScope.open() = SearchViewModel(saved, f.repository, f.entitlements)
        .also { backgroundScope.launch { it.state.collect {} } }

    private fun TestScope.find(viewModel: SearchViewModel, query: String): SearchState {
        viewModel.search(query)
        advanceTimeBy(1_000)
        return viewModel.state.value
    }

    private val SearchState.texts
        get() = (this as SearchState.Results).notes.map { it.note.transcription }

    @Test
    fun wildcardsStandForThemselves() = runTest(dispatcher) {
        f.add("half price, 50% off")
        f.add("gate_code is on the box")
        f.add("C:\\keys")
        f.add("plain words")
        val viewModel = open()
        assertThat(find(viewModel, "%").texts).containsExactly("half price, 50% off")
        assertThat(find(viewModel, "_").texts).containsExactly("gate_code is on the box")
        assertThat(find(viewModel, "\\").texts).containsExactly("C:\\keys")
        assertThat(find(viewModel, "0% o").texts).containsExactly("half price, 50% off")
        assertThat(find(viewModel, "WORDS").texts).containsExactly("plain words")
    }

    @Test
    fun nothingTypedAndNothingFoundAreDifferent() = runTest(dispatcher) {
        f.add("plain words")
        val viewModel = open()
        assertThat(viewModel.state.value).isEqualTo(SearchState.Idle)
        assertThat(find(viewModel, " zebra ")).isEqualTo(SearchState.NoResults("zebra"))
        assertThat(find(viewModel, "   ")).isEqualTo(SearchState.Idle)
    }

    @Test
    fun theQueryAndItsResultsComeBackAfterARestart() = runTest(dispatcher) {
        f.add("plain words")
        find(open(), "plain")
        val restarted = open()
        advanceTimeBy(1_000)
        assertThat(restarted.query.value).isEqualTo("plain")
        assertThat(restarted.state.value.texts).containsExactly("plain words")
    }
}
