package app.lociate.android

import android.app.Application
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.lociate.android.service.DeviceInfoProvider
import app.lociate.android.service.SecurityAuditEvent
import app.lociate.android.service.SecurityAuditLogger
import app.lociate.android.ui.screen.settings.SecurityAuditLogViewModel
import com.google.common.truth.Truth.assertThat
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.annotation.Config

/** US-342: the security activity shown is what was recorded, without anyone's address. */
@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(AndroidJUnit4::class)
@Config(application = Application::class)
class SecurityAuditLogViewModelTest {

    @get:Rule
    val mainDispatcher = MainDispatcherRule(UnconfinedTestDispatcher())

    private val server = ServerFixture()
    private val logger = SecurityAuditLogger(
        server.database.auditLogDao(),
        object : DeviceInfoProvider {
            override fun describe() = "Pixel"
            override fun appVersion() = "1.0"
        }
    )

    @After
    fun tearDown() = server.close()

    @Test
    fun recordedEventsAppearNewestFirst() = runBlocking {
        val viewModel = SecurityAuditLogViewModel(logger)
        assertThat(viewModel.entries.value).isEmpty()

        logger.log(SecurityAuditEvent.SIGN_IN_SUCCESS, "ana@example.com")
        Thread.sleep(2)
        logger.log(SecurityAuditEvent.BIOMETRIC_UNLOCK)

        val entries = withTimeout(10_000) { viewModel.entries.first { it.size == 2 } }
        assertThat(entries.map { SecurityAuditEvent.fromRawValue(it.eventType) })
            .containsExactly(SecurityAuditEvent.BIOMETRIC_UNLOCK, SecurityAuditEvent.SIGN_IN_SUCCESS)
            .inOrder()
        assertThat(entries.joinToString()).doesNotContain("ana@")
        viewModel.stop()
    }
}
