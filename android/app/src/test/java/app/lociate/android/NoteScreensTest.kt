package app.lociate.android

import android.app.Application
import androidx.activity.ComponentActivity
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.width
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.SemanticsNodeInteraction
import androidx.compose.ui.test.assert
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performImeAction
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.test.performTextReplacement
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.swipeLeft
import androidx.compose.ui.unit.dp
import androidx.lifecycle.SavedStateHandle
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.lociate.android.data.local.entity.HouseholdEntity
import app.lociate.android.data.remote.api.ApiException
import app.lociate.android.data.remote.api.ApiFailure
import app.lociate.android.data.remote.api.AuthRepository
import app.lociate.android.data.remote.api.AuthState
import app.lociate.android.data.remote.api.HouseholdRepository
import app.lociate.android.data.remote.api.SyncProgress
import app.lociate.android.data.remote.api.SyncRepository
import app.lociate.android.data.remote.api.SyncUploadResult
import app.lociate.android.domain.model.LocusCategory
import app.lociate.android.service.AlertPreferences
import app.lociate.android.service.AudioPlayerService
import app.lociate.android.service.LocationService
import app.lociate.android.ui.screen.detail.EditNoteSheet
import app.lociate.android.ui.screen.detail.LocusDetailScreen
import app.lociate.android.ui.screen.detail.LocusDetailViewModel
import app.lociate.android.ui.screen.detail.Playback
import app.lociate.android.ui.screen.detail.Player
import app.lociate.android.ui.screen.map.ChooseNoteDialog
import app.lociate.android.ui.screen.map.ListScreen
import app.lociate.android.ui.screen.map.ListedNote
import app.lociate.android.ui.screen.map.LocusListViewModel
import app.lociate.android.ui.screen.map.MapState
import app.lociate.android.ui.screen.map.MapTopRow
import app.lociate.android.ui.screen.map.MapViewModel
import app.lociate.android.ui.screen.reminders.AlertControls
import app.lociate.android.ui.screen.search.SearchContent
import app.lociate.android.ui.screen.search.SearchState
import app.lociate.android.ui.theme.LociateTheme
import app.lociate.android.util.NetworkMonitor
import app.lociate.android.widget.WidgetUpdater
import com.google.common.truth.Truth.assertThat
import io.mockk.coEvery
import io.mockk.every
import io.mockk.mockk
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.annotation.Config

/** US-333 to US-337 as the user meets them. */
@RunWith(AndroidJUnit4::class)
@Config(application = Application::class, qualifiers = "w411dp-h891dp")
class NoteScreensTest {

    @get:Rule
    val compose = createAndroidComposeRule<ComponentActivity>()

    private val f = NoteFixture()
    private val online = MutableStateFlow(true)
    private val network = mockk<NetworkMonitor> { every { isConnected } returns online }
    private val location = mockk<LocationService>(relaxed = true) {
        coEvery { lastKnownLocation() } returns null
    }

    @After
    fun tearDown() = f.close()

    private fun text(res: Int, vararg args: Any) = compose.activity.getString(res, *args)

    private fun showList() {
        val viewModel = LocusListViewModel(
            SavedStateHandle(),
            f.repository,
            location,
            WidgetUpdater(f.context, inMemoryPreferences()),
            mockk<SyncRepository> { every { progress } returns MutableStateFlow(SyncProgress()) },
            f.syncScheduler,
            network,
            mockk<AuthRepository> {
                every { authState } returns MutableStateFlow(AuthState.Unauthenticated)
            },
            f.entitlements,
            mockk(relaxed = true),
            CoroutineScope(Dispatchers.Unconfined)
        )
        compose.setContent {
            LociateTheme {
                ListScreen(
                    onLocusClick = {},
                    onSearchClick = {},
                    onArchivedClick = {},
                    viewModel = viewModel
                )
            }
        }
        compose.waitForIdle()
    }

    private fun isArchived(id: String) = runBlocking { f.dao.getById(id)?.isArchived }

    // --- One note ---

    private fun showNote(id: String, sync: SyncRepository = mockk(relaxed = true)) {
        val home = HouseholdEntity(HOME, "The Millers", ME, inviteCode = "", inviteExpiresAt = 0)
        val viewModel = LocusDetailViewModel(
            SavedStateHandle(mapOf("locusId" to id)),
            f.repository,
            f.archivedNotes,
            AudioPlayerService(),
            sync,
            mockk<HouseholdRepository> { every { household } returns flowOf(home) },
            CoroutineScope(Dispatchers.Unconfined)
        )
        compose.setContent {
            LociateTheme {
                LocusDetailScreen(onBack = {}, onUpgradeClick = {}, viewModel = viewModel)
            }
        }
        compose.waitForIdle()
    }

    @Test
    fun aNoteOfAnEarlierAccountSaysWhyItCannotBeShared() {
        val id = runBlocking {
            f.signInAs(ME)
            f.add("spare key", owner = OTHER)
        }
        showNote(id)
        compose.onNodeWithText(text(R.string.note_from_another_account)).assertExists()
        compose.onNodeWithText(text(R.string.note_share_with, "The Millers")).assertDoesNotExist()
    }

    @Test
    fun aNoteAnEarlierAccountSharedFromHereCanBeChanged() {
        val id = runBlocking {
            f.signInAs(ME)
            f.joinHousehold()
            f.add("spare key", sharedBy = "Ben", isRecordedHere = true)
        }
        showNote(id)
        compose.onNodeWithText(text(R.string.note_from_another_account)).assertExists()
        compose.onNodeWithText(text(R.string.note_share_with, "The Millers")).assertDoesNotExist()
        for (action in listOf(R.string.edit_locus, R.string.archive_locus, R.string.delete_locus)) {
            compose.onNodeWithContentDescription(text(action)).assertExists()
        }
    }

    @Test
    fun aNoteOfMyOwnCanBeShared() {
        val id = runBlocking {
            f.signInAs(ME)
            f.add("spare key", owner = ME)
        }
        showNote(id)
        compose.onNodeWithText(text(R.string.note_from_another_account)).assertDoesNotExist()
        compose.onNodeWithText(text(R.string.note_share_with, "The Millers")).assertExists()
    }

    @Test
    fun aNoteThatCannotBeFetchedOffersAnotherTry() {
        var isOnline = false
        val sync = mockk<SyncRepository> {
            coEvery { sync() } answers {
                if (!isOnline) throw ApiException(ApiFailure.OFFLINE)
                SyncUploadResult(0, 0, retryable = false)
            }
        }
        showNote("8a5c4a0e-0000-4000-8000-000000000001", sync)
        compose.onNodeWithText(text(R.string.note_unreachable_title)).assertExists()
        isOnline = true
        compose.onNodeWithText(text(R.string.try_again)).performClick()
        compose.waitForIdle()
        compose.onNodeWithText(text(R.string.note_not_found_title)).assertExists()
    }

    // --- List ---

    @Test
    fun aSwipedNoteComesBackWithUndoAndCanBeSwipedAgain() {
        val id = runBlocking { f.add("spare key") }
        showList()
        repeat(2) {
            compose.onNodeWithText("spare key").performTouchInput { swipeLeft() }
            compose.waitForIdle()
            compose.onNodeWithText("spare key").assertDoesNotExist()
            assertThat(isArchived(id)).isTrue()
            compose.onNodeWithText(text(R.string.undo)).performClick()
            compose.waitForIdle()
            compose.onNodeWithText("spare key").assertIsDisplayed()
            assertThat(isArchived(id)).isFalse()
        }
    }

    @Test
    fun aNoteCanBeArchivedAndDeletedWithoutAGesture() {
        val id = runBlocking { f.add("spare key") }
        showList()
        fun actions() = compose.onNode(
            hasText("spare key") and
                SemanticsMatcher.keyIsDefined(SemanticsActions.CustomActions)
        ).fetchSemanticsNode().config[SemanticsActions.CustomActions]
        assertThat(actions().map { it.label })
            .containsExactly(text(R.string.archive_locus), text(R.string.delete_locus))

        compose.runOnIdle { actions()[1].action() }
        compose.onNodeWithText(text(R.string.cancel)).performClick()
        assertThat(isArchived(id)).isFalse()
        compose.runOnIdle { actions()[1].action() }
        compose.onNodeWithText(text(R.string.delete_locus)).performClick()
        compose.waitForIdle()
        assertThat(isArchived(id)).isNull()
        compose.onNodeWithText(text(R.string.notes_empty_title)).assertExists()
    }

    @Test
    fun anotherMembersNoteNamesItsAuthorAndDoesNotSwipe() {
        runBlocking {
            f.signInAs(ME)
            f.add("milk", sharedBy = "Ben")
        }
        showList()
        compose.onNodeWithText(text(R.string.note_shared_by, "Ben"), substring = true)
            .assertExists()
        compose.onNodeWithText("milk").performTouchInput { swipeLeft() }
        compose.waitForIdle()
        compose.onNodeWithText("milk").assertIsDisplayed()
    }

    @Test
    fun theOfflineBannerFollowsTheConnection() {
        showList()
        compose.onNodeWithText(text(R.string.offline_banner)).assertDoesNotExist()
        online.value = false
        compose.onNodeWithText(text(R.string.offline_banner)).assertExists()
    }

    // --- Search ---

    @Test
    fun searchKeepsItsResultsAndSaysWhenThereAreNone() {
        val note = runBlocking {
            f.repository.getById(f.add("behind the third pot"))!!
        }
        var state by mutableStateOf<SearchState>(
            SearchState.Results(listOf(ListedNote(note, isMine = true)))
        )
        compose.setContent { LociateTheme { SearchContent("pot", state, {}, {}) } }
        compose.onNode(hasSetTextAction()).performImeAction()
        compose.waitForIdle()
        compose.onNodeWithText("behind the third pot").assertIsDisplayed()

        state = SearchState.NoResults("zebra")
        compose.onNodeWithText("No results for \"zebra\"").assertExists()
    }

    // --- Detail ---

    /** A touch is not delivered to a sheet's window under Robolectric; the action is. */
    private fun SemanticsNodeInteraction.activate() {
        performSemanticsAction(SemanticsActions.OnClick)
        compose.waitForIdle()
    }

    @Test
    fun theSliderSpeaksInTimeAndSeeks() {
        var sought = -1
        compose.setContent {
            LociateTheme {
                Player(Playback(positionMs = 65_000, durationMs = 120_000), {}, { sought = it })
            }
        }
        val slider = compose.onNodeWithContentDescription(text(R.string.playback_position))
        slider.assert(
            SemanticsMatcher.expectValue(SemanticsProperties.StateDescription, "1:05 of 2:00")
        )
        slider.performSemanticsAction(SemanticsActions.SetProgress) { it(30_000f) }
        compose.waitForIdle()
        assertThat(sought).isEqualTo(30_000)
    }

    @Test
    fun theEditSheetSavesWhatWasTypedAndAsksBeforeDroppingIt() {
        val note = runBlocking { f.repository.getById(f.add("old words"))!! }
        val saved = mutableListOf<Triple<LocusCategory, String, String>>()
        var closed = 0
        compose.setContent {
            LociateTheme {
                EditNoteSheet(
                    note,
                    onSave = { category, words, place -> saved += Triple(category, words, place) },
                    onClose = { closed++ }
                )
            }
        }
        compose.waitForIdle()
        compose.onNodeWithText("old words").performTextReplacement("new words")
        compose.onNodeWithText(text(R.string.cancel)).activate()
        assertThat(closed).isEqualTo(0)
        compose.onNodeWithText(text(R.string.keep_editing)).activate()
        compose.onNodeWithText("Home").activate()
        compose.onNodeWithText(text(R.string.save)).activate()
        assertThat(saved).containsExactly(Triple(LocusCategory.HOME, "new words", ""))
        assertThat(closed).isEqualTo(1)
    }

    // --- Map ---

    @Test
    fun theSearchButtonAndTheChipsDoNotOverlapOnANarrowPhone() {
        compose.setContent {
            LociateTheme {
                Box(Modifier.width(360.dp)) { MapTopRow(null, true, {}, {}) }
            }
        }
        val search = compose.onNodeWithContentDescription(text(R.string.search_title))
            .fetchSemanticsNode().boundsInRoot
        for (category in LocusCategory.entries) {
            val chip = compose.onNodeWithText(text(category.label))
                .fetchSemanticsNode().boundsInRoot
            assertThat(chip.right).isAtMost(search.left)
        }
    }

    @Test
    fun theMapIsLoadingUntilItKnowsThatThereAreNoNotes() {
        val viewModel = MapViewModel(
            SavedStateHandle(),
            f.repository,
            location,
            WidgetUpdater(f.context, inMemoryPreferences()),
            network
        )
        // Nobody has asked the database yet.
        assertThat(viewModel.state.value).isEqualTo(MapState.Loading)
        val seen = mutableListOf<MapState>()
        compose.setContent {
            val state by viewModel.state.collectAsState()
            seen += state
        }
        compose.waitForIdle()
        assertThat(seen.last()).isEqualTo(MapState.Empty)

        runBlocking { f.add(category = "FOOD") }
        viewModel.selectCategory(LocusCategory.HOME)
        compose.waitForIdle()
        // A filter that hides everything is not an empty app.
        assertThat(seen.last()).isEqualTo(MapState.Content(emptyList(), LocusCategory.HOME))
    }

    @Test
    fun notesOnOneSpotCanBeToldApart() {
        val notes = runBlocking {
            f.signInAs(ME)
            listOf(f.add("mine"), f.add("theirs", sharedBy = "Ben"))
                .map { ListedNote(f.repository.getById(it)!!, isMine = false) }
        }
        var chosen: String? = null
        compose.setContent {
            LociateTheme { ChooseNoteDialog(notes, onChoose = { chosen = it }, onDismiss = {}) }
        }
        compose.onNodeWithText(text(R.string.note_shared_by, "Ben")).assertExists()
        compose.onNodeWithText("theirs").performClick()
        assertThat(chosen).isEqualTo(notes[1].id)
    }

    @Test
    fun everyCategoryHasItsOwnMarker() {
        val looks = LocusCategory.entries.map { it.icon.name to it.color }
        assertThat(looks.map { it.first }.toSet()).hasSize(LocusCategory.entries.size)
        assertThat(looks.map { it.second }.toSet()).hasSize(LocusCategory.entries.size)
        assertThat(LocusCategory.entries.map { it.nightColor }.toSet())
            .hasSize(LocusCategory.entries.size)
    }

    // --- Alerts ---

    @Test
    fun turningAlertsOffHidesTheQuietHours() {
        var preferences by mutableStateOf(AlertPreferences())
        compose.setContent {
            LociateTheme { AlertControls(preferences, onChange = { preferences = it }) }
        }
        compose.onNodeWithText(text(R.string.quiet_hours_start)).assertExists()
        compose.onNodeWithText(text(R.string.alerts_title)).performClick()
        compose.waitForIdle()
        assertThat(preferences.isEnabled).isFalse()
        compose.onNodeWithText(text(R.string.quiet_hours_start)).assertDoesNotExist()
    }
}
