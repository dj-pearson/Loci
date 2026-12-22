package app.lociate.android

import android.Manifest
import android.app.Application
import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.work.WorkInfo
import androidx.work.WorkManager
import androidx.work.testing.WorkManagerTestInitHelper
import app.lociate.android.data.remote.api.AuthFailure
import app.lociate.android.data.remote.api.EmailLink
import app.lociate.android.data.remote.api.EmailLinkResult
import app.lociate.android.service.AlertSettings
import app.lociate.android.ui.LaunchViewModel
import app.lociate.android.ui.navigation.Screen
import app.lociate.android.ui.screen.reminders.ReminderStep
import app.lociate.android.ui.screen.reminders.RemindersState
import app.lociate.android.ui.screen.reminders.RemindersViewModel
import app.lociate.android.util.AppPermissions
import com.google.common.truth.Truth.assertThat
import io.mockk.mockk
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

@RunWith(AndroidJUnit4::class)
@Config(application = Application::class)
class LaunchViewModelTest {

    @get:Rule
    val resetWorkManager = ResetWorkManagerRule()

    @get:Rule
    val mainDispatcher = MainDispatcherRule()

    private val app = ApplicationProvider.getApplicationContext<Application>()
    private val context: Context = app
    private val fixture = AuthFixture(CoroutineScope(Dispatchers.Unconfined))

    @Before
    fun setUp() = WorkManagerTestInitHelper.initializeTestWorkManager(context)

    private fun launch() = LaunchViewModel(
        fixture.preferences, fixture.repository, AppPermissions(context),
        mockk(relaxed = true), mockk(relaxed = true), context
    )

    private fun LaunchViewModel.open(uri: Uri) = handleIntent(Intent(Intent.ACTION_VIEW, uri))

    private fun geofenceJobs(): List<WorkInfo> = WorkManager.getInstance(context)
        .getWorkInfosForUniqueWork("loci_geofence_registration").get()

    @Test
    fun onboardingOpensOnceAndTheMapAfterThat() {
        val first = launch()
        assertThat(first.startRoute).isEqualTo(Screen.Onboarding.route)

        first.completeOnboarding()
        // The running launch keeps its graph; only the next one starts on the map.
        assertThat(first.startRoute).isEqualTo(Screen.Onboarding.route)
        assertThat(launch().startRoute).isEqualTo(Screen.Map.route)
    }

    @Test
    fun remindersAreOfferedOnlyOnce() {
        assertThat(launch().shouldOfferReminders()).isTrue()
        assertThat(launch().shouldOfferReminders()).isFalse()
    }

    @Test
    fun anAuthCallbackCompletesTheLinkThatWasRequested() {
        runBlocking { fixture.repository.requestPasswordReset("a@b.co") }
        val viewModel = launch()
        viewModel.open(Uri.parse("lociate://auth-callback?code=4b1c9f1e-0a4d-4a53"))
        assertThat(viewModel.emailLinkResult.value)
            .isEqualTo(EmailLinkResult.Completed(EmailLink.PASSWORD_RESET))
        viewModel.onEmailLinkHandled()
        assertThat(viewModel.emailLinkResult.value).isNull()
        assertThat(viewModel.destination.value).isNull()
    }

    @Test
    fun anExpiredLinkIsExplainedAndOtherLinksAreIgnored() {
        val viewModel = launch()
        viewModel.open(Uri.parse("lociate://locus/8d1f7c1e-3f0b-4a52-9d55-0c6d2a9f1b11"))
        viewModel.open(Uri.parse("https://auth-callback/?code=4b1c9f1e-0a4d-4a53"))
        viewModel.handleIntent(Intent())
        assertThat(viewModel.emailLinkResult.value).isNull()

        viewModel.open(Uri.parse("lociate://auth-callback#error_code=otp_expired"))
        assertThat(viewModel.emailLinkResult.value)
            .isEqualTo(EmailLinkResult.Failed(AuthFailure.LINK_INVALID))
    }

    @Test
    fun backgroundLocationIsAskedForOnlyAfterForeground() {
        fun next(precise: Boolean, background: Boolean, notifications: Boolean) =
            RemindersState(precise, background, notifications).nextStep

        assertThat(next(false, false, false)).isEqualTo(ReminderStep.LOCATION)
        assertThat(next(true, false, false)).isEqualTo(ReminderStep.BACKGROUND)
        assertThat(next(true, true, false)).isEqualTo(ReminderStep.NOTIFICATIONS)
        assertThat(next(true, true, true)).isNull()
    }

    @Test
    fun grantingBackgroundLocationRegistersGeofences() {
        val viewModel = RemindersViewModel(
            AppPermissions(context),
            AlertSettings(inMemoryPreferences()),
            mockk(relaxed = true),
            context
        )
        shadowOf(app).grantPermissions(Manifest.permission.ACCESS_FINE_LOCATION)
        viewModel.refresh()
        assertThat(viewModel.state.value.nextStep).isEqualTo(ReminderStep.BACKGROUND)
        assertThat(geofenceJobs()).isEmpty()

        shadowOf(app).grantPermissions(Manifest.permission.ACCESS_BACKGROUND_LOCATION)
        viewModel.refresh()
        assertThat(geofenceJobs()).hasSize(1)
    }

    @Test
    fun approximateLocationIsEnoughForANoteButNotForAReminder() {
        shadowOf(app).grantPermissions(Manifest.permission.ACCESS_COARSE_LOCATION)
        val permissions = AppPermissions(context)
        assertThat(permissions.hasLocation).isTrue()
        assertThat(permissions.hasPreciseLocation).isFalse()
        assertThat(permissions.canDeliverReminders).isFalse()
    }
}
