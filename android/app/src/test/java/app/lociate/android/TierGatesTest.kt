package app.lociate.android

import android.app.Application
import android.content.Context
import androidx.lifecycle.SavedStateHandle
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.lociate.android.data.local.LociateDatabase
import app.lociate.android.data.local.entity.LocusEntity
import app.lociate.android.data.local.entity.UserProfileEntity
import app.lociate.android.data.repository.EntitlementRepository
import app.lociate.android.data.repository.LocusRepositoryImpl
import app.lociate.android.domain.model.LocusCategory
import app.lociate.android.domain.model.SubscriptionTier
import app.lociate.android.service.AICategoryService
import app.lociate.android.ui.screen.search.SearchState
import app.lociate.android.ui.screen.search.SearchViewModel
import app.lociate.android.widget.WidgetDataSource
import com.google.common.truth.Truth.assertThat
import io.mockk.every
import io.mockk.mockk
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runTest
import org.junit.After
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.annotation.Config

/** US-328: every row of the tier table, for every tier, through the code that enforces it. */
@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(AndroidJUnit4::class)
@Config(application = Application::class)
class TierGatesTest {

    private val dispatcher = UnconfinedTestDispatcher()

    @get:Rule
    val mainDispatcher = MainDispatcherRule(dispatcher)

    private val context = ApplicationProvider.getApplicationContext<Context>()
    private val database = Room.inMemoryDatabaseBuilder(context, LociateDatabase::class.java)
        .allowMainThreadQueries()
        .setQueryExecutor { it.run() }
        .setTransactionExecutor { it.run() }
        .build()
    private val tier = MutableStateFlow(SubscriptionTier.FREE)
    private val entitlements = mockk<EntitlementRepository> {
        every { tier } returns this@TierGatesTest.tier
    }
    private val loci = LocusRepositoryImpl(
        database.locusDao(),
        mockk(relaxed = true),
        mockk(relaxed = true),
        mockk(relaxed = true)
    )
    private val note = LocusEntity(
        id = "8a5c4a0e-0000-4000-8000-000000000001",
        latitude = 1.0,
        longitude = 1.0,
        audioFilePath = "/a.m4a",
        transcription = "the key is behind the third pot"
    )

    @After
    fun tearDown() = database.close()

    private val paid = mapOf(
        SubscriptionTier.FREE to false,
        SubscriptionTier.PREMIUM to true,
        SubscriptionTier.FAMILY to true
    )

    @Test
    fun theTierTable() {
        assertThat(SubscriptionTier.entries.map { it.maxLoci })
            .containsExactly(10, Int.MAX_VALUE, Int.MAX_VALUE).inOrder()
        assertThat(SubscriptionTier.entries.map { it.hasCloudSync })
            .containsExactly(false, true, true).inOrder()
        assertThat(SubscriptionTier.entries.map { it.hasFamilySharing })
            .containsExactly(false, false, true).inOrder()
        assertThat(SubscriptionTier.FAMILY.maxHouseholdMembers).isEqualTo(6)
    }

    @Test
    fun search() = runTest(dispatcher) {
        database.locusDao().insert(note)
        val viewModel = SearchViewModel(SavedStateHandle(), loci, entitlements)
        backgroundScope.launch { viewModel.state.collect {} }
        viewModel.search("third pot")
        for ((plan, allowed) in paid) {
            tier.value = plan
            advanceTimeBy(1_000)
            assertThat(viewModel.canSearch.value).isEqualTo(allowed)
            val results = (viewModel.state.value as? SearchState.Results)?.notes.orEmpty()
            assertThat(results.size).isEqualTo(if (allowed) 1 else 0)
        }
    }

    @Test
    fun widget() = runTest(dispatcher) {
        database.locusDao().insert(note)
        val preferences = inMemoryPreferences().apply {
            putString(WidgetDataSource.KEY_LAST_LATITUDE, "1.0")
            putString(WidgetDataSource.KEY_LAST_LONGITUDE, "1.0")
        }
        val source = WidgetDataSource(context, database.locusDao(), entitlements, preferences)
        for ((plan, allowed) in paid) {
            tier.value = plan
            val snapshot = source.load()
            assertThat(snapshot.isPremium).isEqualTo(allowed)
            assertThat(snapshot.loci.size).isEqualTo(if (allowed) 1 else 0)
        }
    }

    @Test
    fun categorySuggestions() {
        for ((plan, allowed) in paid) {
            val category = AICategoryService.categorize("good restaurant for dinner and lunch", plan)
            assertThat(category != LocusCategory.GENERAL).isEqualTo(allowed)
        }
    }

    @Test
    fun theLimitCountsOnlyThisAccountsActiveNotes() = runTest(dispatcher) {
        val dao = database.locusDao()
        dao.insert(note.copy(id = "unclaimed"))
        dao.insert(note.copy(id = "mine", ownerUserId = "me"))
        dao.insert(note.copy(id = "archived", ownerUserId = "me", isArchived = true))
        dao.insert(note.copy(id = "deleted", ownerUserId = "me", deletedAt = 1))
        dao.insert(note.copy(id = "theirs", ownerUserId = "other", isShared = true))
        database.householdDao().insertUserProfile(UserProfileEntity("me", "a", "Ana"))

        assertThat(loci.observeOwnActiveCount().first()).isEqualTo(2)
    }
}
