package app.lociate.android

import android.app.Application
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.Settings
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isToggleable
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTextReplacement
import androidx.hilt.work.HiltWorkerFactory
import androidx.lifecycle.Lifecycle
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.work.Configuration
import androidx.work.WorkManager
import androidx.work.testing.WorkManagerTestInitHelper
import app.lociate.android.data.local.converter.toEntity
import app.lociate.android.data.local.dao.LocusDao
import app.lociate.android.data.remote.api.AuthRepository
import app.lociate.android.data.repository.EntitlementRepository
import app.lociate.android.domain.model.Locus
import app.lociate.android.domain.model.SubscriptionTier
import app.lociate.android.service.AudioRecorderService
import app.lociate.android.service.BiometricAuthenticator
import app.lociate.android.service.BiometricLockService
import app.lociate.android.service.BiometricModule
import app.lociate.android.service.RecordingDraft
import app.lociate.android.service.RecordingDraftStore
import app.lociate.android.ui.MainActivity
import app.lociate.android.util.DeepLinkValidator
import app.lociate.android.util.SecurePreferences
import com.google.common.truth.Truth.assertThat
import dagger.Lazy
import dagger.hilt.android.testing.BindValue
import dagger.hilt.android.testing.HiltAndroidRule
import dagger.hilt.android.testing.HiltAndroidTest
import dagger.hilt.android.testing.HiltTestApplication
import dagger.hilt.android.testing.UninstallModules
import java.io.File
import java.util.UUID
import javax.inject.Inject
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

/** US-322 and US-323 on the real activity: links in, and the lock in front of them. */
@HiltAndroidTest
@UninstallModules(BiometricModule::class)
@RunWith(AndroidJUnit4::class)
@Config(application = HiltTestApplication::class)
class AppNavigationTest {

    @get:Rule
    val resetWorkManager = ResetWorkManagerRule()

    @get:Rule(order = 0)
    val hiltRule = HiltAndroidRule(this)

    @get:Rule(order = 1)
    val compose = createEmptyComposeRule()

    private val authenticator = FakeAuthenticator()

    @BindValue
    val bound: BiometricAuthenticator = authenticator

    @Inject
    lateinit var workerFactory: HiltWorkerFactory

    @Inject
    lateinit var locusDao: LocusDao

    @Inject
    lateinit var preferences: SecurePreferences

    /** Reads the setting when created, so not before the test has written it. */
    @Inject
    lateinit var lock: Lazy<BiometricLockService>

    @Inject
    lateinit var authRepository: Lazy<AuthRepository>

    @Inject
    lateinit var drafts: RecordingDraftStore

    private val context = ApplicationProvider.getApplicationContext<Context>()
    private var scenario: ActivityScenario<MainActivity>? = null
    private val note = Locus(
        latitude = 1.0,
        longitude = 1.0,
        audioFilePath = "/a.m4a",
        locationName = "Mill Lane",
        transcription = "the key is behind the third pot"
    )
    private val id = note.id.toString()

    @Before
    fun setUp() {
        hiltRule.inject()
        WorkManagerTestInitHelper.initializeTestWorkManager(
            context,
            Configuration.Builder().setWorkerFactory(workerFactory).build()
        )
        preferences.putBoolean(SecurePreferences.KEY_ONBOARDING_COMPLETED, true)
        runBlocking { locusDao.insert(note.toEntity()) }
    }

    @After
    fun tearDown() {
        scenario?.close()
    }

    private fun intent(link: String? = null) = Intent(context, MainActivity::class.java)
        .apply { if (link != null) data = Uri.parse(link) }

    private fun launch(intent: Intent = intent()) {
        scenario = ActivityScenario.launch(intent)
        compose.waitForIdle()
    }

    private fun deliver(intent: Intent) {
        // What Android does for a singleTop activity that is already running.
        scenario!!.onActivity {
            val launchedWith = it.intent
            InstrumentationRegistry.getInstrumentation().callActivityOnNewIntent(it, intent)
            // ActivityScenario finds its activity by this intent and otherwise waits forever.
            it.intent = launchedWith
        }
        compose.waitForIdle()
    }

    private fun turnOnLock() {
        scenario!!.onActivity { runBlocking { lock.get().setEnabled(it, true) } }
        compose.waitForIdle()
    }

    private fun leaveAndReturn() {
        scenario!!.moveToState(Lifecycle.State.CREATED)
        scenario!!.moveToState(Lifecycle.State.RESUMED)
        compose.waitForIdle()
    }

    private fun text(res: Int) = context.getString(res)

    private fun syncJobs() = WorkManager.getInstance(context)
        .getWorkInfosForUniqueWork("loci_sync_once").get().map { it.id }.toSet()

    private fun awaitText(text: String) = compose.waitUntil(10_000) {
        compose.onAllNodesWithText(text, substring = true).fetchSemanticsNodes().isNotEmpty()
    }

    private fun isShown(text: String) =
        compose.onAllNodesWithText(text, substring = true).fetchSemanticsNodes().isNotEmpty()

    private fun back() {
        scenario!!.onActivity { it.onBackPressedDispatcher.onBackPressed() }
        compose.waitForIdle()
    }

    private fun assertDetailThenHome() {
        awaitText(note.transcription)
        back()
        // One screen was pushed, not two.
        assertThat(isShown(note.transcription)).isFalse()
        compose.onNodeWithText("Settings").assertExists()
    }

    // --- US-322 ---

    @Test
    fun aNotificationOpensItsNoteOnAColdStart() {
        launch(intent().putExtra(DeepLinkValidator.EXTRA_LOCUS_ID, id))
        assertDetailThenHome()
    }

    @Test
    fun aNotificationOpensItsNoteInARunningApp() {
        launch()
        deliver(intent().putExtra(DeepLinkValidator.EXTRA_LOCUS_ID, id))
        // A second tap on the same note does not stack another screen.
        deliver(intent().putExtra(DeepLinkValidator.EXTRA_LOCUS_ID, id))
        assertDetailThenHome()
    }

    @Test
    fun everyLinkFormOpensTheNote() {
        launch(intent("lociate://locus/$id"))
        assertDetailThenHome()
        for (link in listOf("loci://locus/$id", "https://lociate.app/open/${id.uppercase()}")) {
            deliver(intent(link))
            assertDetailThenHome()
        }
    }

    @Test
    fun rotatingDoesNotOpenTheNoteAgain() {
        launch(intent("lociate://locus/$id"))
        awaitText(note.transcription)
        scenario!!.recreate()
        compose.waitForIdle()
        assertDetailThenHome()

        scenario!!.recreate()
        compose.waitForIdle()
        assertThat(isShown(note.transcription)).isFalse()
    }

    @Test
    fun aMissingNoteSaysSoAndLeadsBack() {
        launch(intent("lociate://locus/${UUID.randomUUID()}"))
        awaitText(text(R.string.note_not_found_title))
        compose.onNodeWithText(text(R.string.back)).performClick()
        compose.waitForIdle()
        compose.onNodeWithText("Settings").assertExists()

        deliver(intent().putExtra(DeepLinkValidator.EXTRA_LOCUS_ID, "../../etc"))
        awaitText(text(R.string.note_not_found_title))
    }

    /** US-330, US-327: rows that used to do nothing, or to show whatever the membership. */
    @Test
    fun settingsLeadToTheUsersDataAndToHouseholds() {
        runBlocking { authRepository.get().restoreSession() }
        launch()
        fun open(row: Int) =
            compose.onNodeWithText(context.getString(row)).performScrollTo().performClick()
        compose.onNodeWithText(context.getString(R.string.nav_settings)).performClick()
        open(R.string.data_title)
        compose.onNodeWithText(context.getString(R.string.export_action)).assertExists()
        // Signed out there is no account to delete.
        compose.onNodeWithText(context.getString(R.string.delete_account_action))
            .assertDoesNotExist()
        compose.onNodeWithContentDescription(context.getString(R.string.back)).performClick()

        open(R.string.household_join)
        compose.onNodeWithText(context.getString(R.string.household_sign_in_body)).assertExists()
    }

    /** US-334: the button used to set a flag that nothing read. */
    @Test
    fun editOnANoteOpensTheSheet() {
        launch(intent("lociate://locus/$id"))
        awaitText(note.transcription)
        compose.onNodeWithContentDescription(text(R.string.edit_locus)).performClick()
        awaitText(text(R.string.edit_note_title))
    }

    /** US-333, US-335 */
    @Test
    fun anArchivedNoteIsRestoredFromSettings() {
        runBlocking { locusDao.archive(id) }
        launch()
        compose.onNodeWithText(text(R.string.nav_settings)).performClick()
        compose.onNodeWithText(text(R.string.archived_title)).performScrollTo().performClick()
        awaitText(note.transcription)
        // The launch queued a sync, and a waiting one would take this change along.
        WorkManager.getInstance(context).cancelUniqueWork("loci_sync_once").result.get()
        val before = syncJobs()
        compose.onNodeWithContentDescription(text(R.string.restore_note)).performClick()
        awaitText(text(R.string.archived_empty))
        assertThat(runBlocking { locusDao.getById(id) }!!.isArchived).isFalse()
        // The sync is queued last, after the screen has already changed.
        compose.waitUntil(5_000) { (syncJobs() - before).isNotEmpty() }
    }

    @Test
    fun searchOnTheFreePlanLeadsToThePlans() {
        launch()
        compose.onNodeWithContentDescription("Search").performClick()
        compose.waitForIdle()
        compose.onNode(hasSetTextAction()).assertDoesNotExist()
        compose.onNodeWithText(text(R.string.upgrade)).performClick()
        compose.waitForIdle()
        compose.onNodeWithText(text(R.string.paywall_title)).assertExists()
    }

    @Test
    fun thePaywallLinkOpensThePaywall() {
        launch(intent("lociate://paywall"))
        assertThat(isShown("Settings")).isFalse()
        back()
        compose.onNodeWithText("Settings").assertExists()
    }

    @Test
    fun aLinkWaitsForTheUnlock() {
        preferences.putBoolean(SecurePreferences.KEY_BIOMETRIC_ENABLED, true)
        authenticator.succeeds = false
        launch(intent("lociate://locus/$id"))
        assertThat(isShown(text(R.string.biometric_locked_message))).isTrue()
        assertThat(isShown(note.transcription)).isFalse()

        authenticator.succeeds = true
        compose.onNodeWithText(text(R.string.biometric_unlock)).performClick()
        assertDetailThenHome()
    }

    // --- US-323 ---

    @Test
    fun unlockingReturnsToTheSameScreenAndFormText() {
        // Search needs a plan (US-328), and its field is the easiest one to reach.
        preferences.putString(EntitlementRepository.KEY_TIER, SubscriptionTier.PREMIUM.name)
        launch()
        turnOnLock()
        compose.onNodeWithContentDescription("Search").performClick()
        compose.waitForIdle()
        compose.onNode(hasSetTextAction()).performTextInput("third pot")
        compose.waitForIdle()

        authenticator.succeeds = false
        leaveAndReturn()
        assertThat(isShown(text(R.string.biometric_locked_message))).isTrue()
        // Nothing of the app is left for a screen reader, or for anyone else, to find.
        assertThat(isShown("third pot")).isFalse()

        authenticator.succeeds = true
        compose.onNodeWithText(text(R.string.biometric_unlock)).performClick()
        awaitText("third pot")
        back()
    }

    /** The JVM's copy of RecordToListSmokeTest, which needs a phone. */
    @Test
    fun aReviewedRecordingIsSavedAndAppearsInTheList() {
        val audio = File(AudioRecorderService.audioDirectory(context), "kept.m4a")
        audio.writeText("audio")
        val draft = RecordingDraft(audio.path, transcript = "the spare key", latitude = 1.0, longitude = 1.0)
        drafts.save(draft)
        launch()
        compose.onNodeWithContentDescription(text(R.string.record_button_label)).performClick()
        awaitText(text(R.string.review_title))
        compose.onNodeWithText(text(R.string.save_note)).performScrollTo().performClick()

        // Nothing is granted here, so this is when setting up reminders is offered.
        awaitText(text(R.string.not_now))
        compose.onNodeWithText(text(R.string.not_now)).performScrollTo().performClick()
        compose.onNodeWithText(text(R.string.nav_list)).performClick()
        awaitText("the spare key")
        assertThat(runBlocking { locusDao.getById(draft.id) }!!.audioFilePath).isEqualTo(audio.path)
        assertThat(runBlocking { drafts.load() }).isNull()
    }

    @Test
    fun anUnsavedRecordingSurvivesTheLockAndAskingToLeave() {
        val audio = File(AudioRecorderService.audioDirectory(context), "kept.m4a")
        audio.writeText("audio")
        drafts.save(
            RecordingDraft(audioPath = audio.path, transcript = "first words", latitude = 1.0, longitude = 1.0)
        )
        launch()
        turnOnLock()
        compose.onNodeWithContentDescription("Record", substring = true).performClick()
        awaitText(text(R.string.review_title))
        compose.onNode(hasSetTextAction()).performScrollTo().performTextReplacement("edited words")

        authenticator.succeeds = false
        leaveAndReturn()
        assertThat(isShown("edited words")).isFalse()
        authenticator.succeeds = true
        compose.onNodeWithText(text(R.string.biometric_unlock)).performClick()
        awaitText("edited words")

        // US-317: back asks first, and keeping it keeps it.
        back()
        compose.onNodeWithText(text(R.string.keep_recording)).performClick()
        compose.waitForIdle()
        assertThat(audio.exists()).isTrue()
        awaitText("edited words")

        back()
        compose.onNode(hasText(text(R.string.discard_recording_title))).assertExists()
        compose.onAllNodesWithText(text(R.string.discard)).fetchSemanticsNodes()
            .let { assertThat(it).hasSize(2) }
        compose.onAllNodesWithText(text(R.string.discard))[1].performClick()
        compose.waitForIdle()
        assertThat(audio.exists()).isFalse()
        compose.onNodeWithText("Settings").assertExists()
    }

    @Test
    fun aRemovedScreenLockHasAWayOutThatIsNotTheApp() {
        preferences.putBoolean(SecurePreferences.KEY_BIOMETRIC_ENABLED, true)
        authenticator.hasCredential = false
        launch()
        assertThat(authenticator.prompts).isEqualTo(0)
        assertThat(isShown("Settings")).isFalse()
        compose.onNodeWithText(text(R.string.set_up_screen_lock)).performClick()
        assertThat(shadowOf(context as Application).nextStartedActivity.action)
            .isAnyOf(Settings.ACTION_BIOMETRIC_ENROLL, Settings.ACTION_SECURITY_SETTINGS)

        authenticator.hasCredential = true
        leaveAndReturn()
        compose.waitUntil(5_000) { isShown("Settings") }
    }

    @Test
    fun rotatingDoesNotLock() {
        launch()
        turnOnLock()
        authenticator.succeeds = false
        scenario!!.recreate()
        compose.waitForIdle()
        assertThat(isShown(text(R.string.biometric_locked_message))).isFalse()
    }

    @Test
    fun theSettingIsDisabledWithoutAScreenLock() {
        authenticator.hasCredential = false
        launch()
        compose.onNodeWithText("Settings").performClick()
        compose.waitForIdle()
        compose.onNodeWithText(text(R.string.set_up_screen_lock)).performScrollTo().assertExists()
        compose.onNode(isToggleable()).assertIsNotEnabled()
    }
}
