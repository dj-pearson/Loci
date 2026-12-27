package app.lociate.android

import android.Manifest
import android.app.Application
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.work.testing.WorkManagerTestInitHelper
import app.lociate.android.service.AlertPreferences
import app.lociate.android.service.AlertSettings
import app.lociate.android.service.GeofenceEventHandler
import app.lociate.android.service.QuietHours
import app.lociate.android.ui.screen.reminders.ReminderStep
import app.lociate.android.ui.screen.reminders.RemindersViewModel
import app.lociate.android.util.AppPermissions
import com.google.common.truth.Truth.assertThat
import io.mockk.mockk
import io.mockk.verify
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

/** US-342: one permission at a time, in the order Android accepts, and choices that last. */
@RunWith(AndroidJUnit4::class)
@Config(application = Application::class)
class RemindersViewModelTest {

    @get:Rule
    val resetWorkManager = ResetWorkManagerRule()

    private val app = ApplicationProvider.getApplicationContext<Application>()
    private val preferences = inMemoryPreferences()
    private val handler = mockk<GeofenceEventHandler>(relaxed = true)

    private fun viewModel() =
        RemindersViewModel(AppPermissions(app), AlertSettings(preferences), handler, app)

    @Before
    fun setUp() = WorkManagerTestInitHelper.initializeTestWorkManager(app)

    @Test
    fun permissionsAreAskedForOneAfterTheOther() {
        val viewModel = viewModel()
        val steps = listOf(
            Manifest.permission.ACCESS_FINE_LOCATION to ReminderStep.LOCATION,
            Manifest.permission.ACCESS_BACKGROUND_LOCATION to ReminderStep.BACKGROUND,
            Manifest.permission.POST_NOTIFICATIONS to ReminderStep.NOTIFICATIONS
        )
        for ((permission, step) in steps) {
            assertThat(viewModel.state.value.nextStep).isEqualTo(step)
            shadowOf(app).grantPermissions(permission)
            viewModel.refresh()
        }
        assertThat(viewModel.state.value.nextStep).isNull()
    }

    @Test
    fun aPermissionTakenAwayIsAskedForAgain() {
        shadowOf(app).grantPermissions(Manifest.permission.ACCESS_FINE_LOCATION)
        val viewModel = viewModel()
        assertThat(viewModel.state.value.nextStep).isEqualTo(ReminderStep.BACKGROUND)
        shadowOf(app).denyPermissions(Manifest.permission.ACCESS_FINE_LOCATION)
        viewModel.refresh()
        assertThat(viewModel.state.value.nextStep).isEqualTo(ReminderStep.LOCATION)
    }

    @Test
    fun quietHoursAreKeptAndAppliedToRemindersThatWait() {
        val chosen = AlertPreferences(isEnabled = true, QuietHours(true, 23 * 60, 6 * 60))
        viewModel().setAlerts(chosen)
        verify { handler.onSettingsChanged() }
        assertThat(viewModel().alerts.value).isEqualTo(chosen)
    }
}
