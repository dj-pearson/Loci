package app.lociate.android

import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.work.WorkManager
import app.lociate.android.ui.MainActivity
import com.google.common.truth.Truth.assertThat
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.annotation.Config

/**
 * Starts the real application and activity, so a broken Hilt graph, WorkManager setup or
 * nav graph fails here rather than on a device.
 */
@RunWith(AndroidJUnit4::class)
@Config(application = LociateApplication::class)
class AppStartupTest {

    @get:Rule
    val compose = createAndroidComposeRule<MainActivity>()

    private fun text(res: Int) = compose.activity.getString(res)

    @Test
    fun aFreshInstallOpensOnboardingAndSkipLeadsToTheApp() {
        val app = compose.activity.application as LociateApplication
        assertThat(WorkManager.getInstance(app).configuration.workerFactory)
            .isSameInstanceAs(app.workerFactory)

        compose.onNodeWithText(text(R.string.onboarding_intro_title)).assertExists()
        compose.onNodeWithText(text(R.string.onboarding_skip)).performClick()
        compose.waitForIdle()

        // Settings and back: the tab stack must survive onboarding having been the start.
        compose.onNodeWithText("Settings").performClick()
        compose.waitForIdle()
        compose.onNodeWithText(text(R.string.account_sign_in_subtitle))
            .performScrollTo().performClick()
        compose.waitForIdle()
        compose.onNodeWithText(text(R.string.forgot_password)).assertExists()
    }
}
