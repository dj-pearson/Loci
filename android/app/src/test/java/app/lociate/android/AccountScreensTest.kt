package app.lociate.android

import android.app.Application
import androidx.activity.ComponentActivity
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performImeAction
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.unit.Density
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.lociate.android.data.remote.api.AuthFailure
import app.lociate.android.ui.screen.auth.AuthViewModel
import app.lociate.android.ui.screen.auth.ForgotPasswordScreen
import app.lociate.android.ui.screen.auth.SignInScreen
import app.lociate.android.ui.screen.auth.SignUpScreen
import app.lociate.android.ui.screen.onboarding.OnboardingScreen
import app.lociate.android.ui.theme.LociateTheme
import com.google.common.truth.Truth.assertThat
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.annotation.Config

@RunWith(AndroidJUnit4::class)
@Config(application = Application::class)
class AccountScreensTest {

    @get:Rule
    val compose = createAndroidComposeRule<ComponentActivity>()

    private val fixture = AuthFixture(CoroutineScope(Dispatchers.Unconfined))
    private val viewModel = AuthViewModel(fixture.repository)
    private val events = mutableListOf<String>()

    private fun text(res: Int, vararg args: Any) = compose.activity.getString(res, *args)

    private fun showSignIn() = compose.setContent {
        LociateTheme {
            SignInScreen(
                onSignInSuccess = { events += "success" },
                onSignUpClick = { events += "signUp" },
                onForgotPasswordClick = { events += "forgot" },
                onBack = { events += "back" },
                viewModel = viewModel
            )
        }
    }

    @Test
    fun theKeyboardDoneActionSignsIn() {
        showSignIn()
        compose.onNodeWithText(text(R.string.email_label)).performTextInput("a@b.co")
        compose.onNodeWithText(text(R.string.password_label)).performTextInput("pw")
        compose.onNodeWithText(text(R.string.password_label)).performImeAction()
        compose.waitForIdle()
        assertThat(events).containsExactly("success")
    }

    @Test
    fun aFailedSignInShowsTheReasonAndLetsYouRetry() {
        fixture.gateway.failure = AuthFailure.INVALID_CREDENTIALS
        showSignIn()
        compose.onNodeWithText(text(R.string.email_label)).performTextInput("a@b.co")
        compose.onNodeWithText(text(R.string.password_label)).performTextInput("pw")
        compose.onNodeWithText(text(R.string.sign_in)).performScrollTo().performClick()
        compose.onNodeWithText(text(R.string.invalid_credentials)).assertExists()

        fixture.gateway.failure = null
        compose.onNodeWithText(text(R.string.sign_in)).performScrollTo().performClick()
        compose.waitForIdle()
        assertThat(events).containsExactly("success")
    }

    @Test
    fun signUpAndForgotPasswordAreReachable() {
        showSignIn()
        compose.onNodeWithText(text(R.string.forgot_password)).performScrollTo().performClick()
        compose.onNodeWithText(text(R.string.go_to_sign_up)).performScrollTo().performClick()
        assertThat(events).containsExactly("forgot", "signUp").inOrder()
    }

    @Test
    fun signUpEndsOnCheckYourEmail() {
        compose.setContent {
            LociateTheme { SignUpScreen(onSignedUp = {}, onSignInClick = {}, viewModel = viewModel) }
        }
        compose.onNodeWithText(text(R.string.display_name_label)).performTextInput("O'Brien")
        compose.onNodeWithText(text(R.string.email_label)).performTextInput("a@b.co")
        compose.onNodeWithText(text(R.string.password_label)).performTextInput("Str0ngEnough")
        compose.onNodeWithText(text(R.string.confirm_password_label)).performScrollTo()
            .performTextInput("Str0ngEnough")
        compose.onNodeWithText(text(R.string.sign_up)).performScrollTo().performClick()
        compose.onNodeWithText(text(R.string.check_email_sign_up, "a@b.co")).assertExists()
        assertThat(fixture.gateway.signUpName).isEqualTo("O'Brien")
    }

    @Test
    fun aResetRequestEndsOnCheckYourEmail() {
        compose.setContent {
            LociateTheme { ForgotPasswordScreen(onBack = {}, viewModel = viewModel) }
        }
        compose.onNodeWithText(text(R.string.email_label)).performTextInput("a@b.co")
        compose.onNodeWithText(text(R.string.send_reset_link)).performClick()
        compose.onNodeWithText(text(R.string.check_email_reset, "a@b.co")).assertExists()
    }

    @Test
    @Config(qualifiers = "w640dp-h320dp-land")
    fun everyOnboardingPageIsReachableAtDoubleTextSizeInLandscape() {
        compose.setContent {
            val density = LocalDensity.current
            CompositionLocalProvider(LocalDensity provides Density(density.density, 2f)) {
                LociateTheme {
                    OnboardingScreen(
                        onComplete = { events += "complete" },
                        onRecordFirstNote = { events += "record" },
                        onLocationGranted = {}
                    )
                }
            }
        }
        fun page(title: Int, body: Int, action: Int) {
            compose.onNodeWithText(text(title)).performScrollTo().assertIsDisplayed()
            compose.onNodeWithText(text(body)).performScrollTo().assertIsDisplayed()
            compose.onNodeWithText(text(action)).performScrollTo().assertIsDisplayed()
        }

        // "Not now" on every permission page still reaches the end.
        fun refuse() {
            compose.onNodeWithText(text(R.string.not_now)).performScrollTo().performClick()
            compose.waitForIdle()
        }

        page(
            R.string.onboarding_intro_title,
            R.string.onboarding_intro_body,
            R.string.onboarding_get_started
        )
        compose.onNodeWithText(text(R.string.onboarding_get_started)).performClick()
        compose.waitForIdle()
        page(
            R.string.onboarding_location_title,
            R.string.onboarding_location_body,
            R.string.onboarding_location_allow
        )
        refuse()
        page(
            R.string.onboarding_mic_title,
            R.string.onboarding_mic_body,
            R.string.onboarding_mic_allow
        )
        refuse()
        page(
            R.string.onboarding_notifications_title,
            R.string.onboarding_notifications_body,
            R.string.onboarding_notifications_allow
        )
        refuse()
        page(
            R.string.onboarding_ready_title,
            R.string.onboarding_ready_body,
            R.string.onboarding_record_first
        )
        compose.onNodeWithText(text(R.string.onboarding_open_map)).performScrollTo().performClick()
        assertThat(events).containsExactly("complete")
    }
}
