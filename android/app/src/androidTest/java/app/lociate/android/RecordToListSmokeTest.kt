package app.lociate.android

import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import app.lociate.android.data.local.dao.LocusDao
import app.lociate.android.service.AudioRecorderService
import app.lociate.android.service.RecordingDraft
import app.lociate.android.service.RecordingDraftStore
import app.lociate.android.ui.MainActivity
import com.google.common.truth.Truth.assertThat
import dagger.hilt.android.testing.HiltAndroidRule
import dagger.hilt.android.testing.HiltAndroidTest
import java.io.File
import javax.inject.Inject
import kotlinx.coroutines.runBlocking
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/**
 * US-209 and US-342: a finished recording is reviewed, saved and then in the list.
 *
 * It starts from a recording that is already on the phone, because an instrumented test cannot
 * speak. From there everything is real: RecordingViewModel.saveLocus, the database and the
 * screens. No permission is granted beforehand; a recording that knows its place needs none.
 * AppNavigationTest walks the same way on the JVM.
 *
 * No network and no Supabase calls.
 */
@HiltAndroidTest
@RunWith(AndroidJUnit4::class)
class RecordToListSmokeTest {

    @get:Rule(order = 0)
    val hiltRule = HiltAndroidRule(this)

    @get:Rule(order = 1)
    val onboardingRule = OnboardingCompletedRule()

    @get:Rule(order = 2)
    val composeRule = createAndroidComposeRule<MainActivity>()

    @Inject
    lateinit var locusDao: LocusDao

    @Inject
    lateinit var drafts: RecordingDraftStore

    private val context = InstrumentationRegistry.getInstrumentation().targetContext
    private val transcript = "smoke test spare key under the mat"
    private val draft by lazy {
        val audio = File(AudioRecorderService.audioDirectory(context), "smoke.m4a")
        audio.writeBytes(ByteArray(64))
        RecordingDraft(audio.path, transcript = transcript, latitude = 40.7608, longitude = -111.8910)
    }

    @Before
    fun setUp() {
        hiltRule.inject()
        drafts.save(draft)
    }

    private fun text(id: Int) = context.getString(id)

    private fun isShown(text: String) =
        composeRule.onAllNodesWithText(text, substring = true).fetchSemanticsNodes().isNotEmpty()

    private fun await(text: String) = composeRule.waitUntil(timeoutMillis = 10_000) { isShown(text) }

    @Test
    fun aReviewedRecordingIsSavedAndAppearsOnTheListScreen() {
        composeRule.onNodeWithContentDescription(text(R.string.record_button_label)).performClick()
        await(text(R.string.review_title))
        composeRule.onNode(hasSetTextAction() and hasText(transcript)).assertExists()
        composeRule.onNodeWithText(text(R.string.save_note)).performScrollTo().performClick()

        // The first note is when setting up reminders is offered.
        composeRule.waitUntil(timeoutMillis = 10_000) {
            isShown(text(R.string.not_now)) || isShown(text(R.string.nav_list))
        }
        if (isShown(text(R.string.not_now))) {
            composeRule.onNodeWithText(text(R.string.not_now)).performScrollTo().performClick()
        }

        await(text(R.string.nav_list))
        composeRule.onNodeWithText(text(R.string.nav_list)).performClick()
        await(transcript)

        val saved = runBlocking { locusDao.getById(draft.id) }!!
        assertThat(saved.transcription).isEqualTo(transcript)
        assertThat(saved.latitude).isEqualTo(draft.latitude)
        assertThat(saved.audioFilePath).isEqualTo(draft.audioPath)
        assertThat(runBlocking { drafts.load() }).isNull()
    }
}
