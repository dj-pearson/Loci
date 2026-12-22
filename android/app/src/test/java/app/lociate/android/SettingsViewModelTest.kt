package app.lociate.android

import android.Manifest
import android.app.Application
import androidx.fragment.app.FragmentActivity
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.lociate.android.data.remote.api.ApiFailure
import app.lociate.android.domain.model.SubscriptionTier
import app.lociate.android.service.AlertSettings
import app.lociate.android.service.BiometricLockService
import app.lociate.android.ui.screen.settings.SettingsViewModel
import app.lociate.android.ui.screen.settings.SettingsViewModel.AccountState
import app.lociate.android.util.AppPermissions
import app.lociate.android.util.NetworkMonitor
import com.google.common.truth.Truth.assertThat
import io.mockk.every
import io.mockk.mockk
import io.mockk.verify
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.JsonPrimitive
import org.junit.After
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

/** US-342: the settings screen shows what is true, and keeps what is changed. */
@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(AndroidJUnit4::class)
@Config(application = Application::class)
class SettingsViewModelTest {

    @get:Rule
    val mainDispatcher = MainDispatcherRule(UnconfinedTestDispatcher())

    private val server = ServerFixture()
    private val auth = AuthFixture(CoroutineScope(Dispatchers.Unconfined))
    private val authenticator = FakeAuthenticator()
    private val online = MutableStateFlow(true)
    private val viewModel by lazy {
        SettingsViewModel(
            BiometricLockService(server.preferences, auth.audit, authenticator),
            auth.repository,
            server.profiles,
            server.households,
            server.sync,
            server.scheduler,
            server.entitlements,
            AppPermissions(server.context),
            AlertSettings(server.preferences),
            mockk<NetworkMonitor> { every { isConnected } returns online }
        )
    }

    @After
    fun tearDown() {
        viewModel.stop()
        server.close()
    }

    private fun account(isExpected: (AccountState) -> Boolean) = runBlocking {
        withTimeout(WAIT_MS) { viewModel.accountState.first(isExpected) }
    }

    private suspend fun signIn(): AccountState.SignedIn {
        auth.repository.signIn("ana@example.com", "Correct-horse-9")
        server.profiles.refresh("auth-1")
        return account { it is AccountState.SignedIn && it.hasProfile } as AccountState.SignedIn
    }

    private fun sentNames() = server.profileRemote.updates.mapNotNull { it.second["display_name"] }

    @Test
    fun theAccountIsTheOneThatIsSignedIn() = runBlocking {
        auth.repository.restoreSession()
        account { it == AccountState.SignedOut }

        val signedIn = signIn()
        assertThat(signedIn.email).isEqualTo("ana@example.com")
        assertThat(signedIn.displayName).isEqualTo("Me")
        assertThat(signedIn.tier).isEqualTo(SubscriptionTier.PREMIUM)

        viewModel.signOut()
        account { it == AccountState.SignedOut }
        assertThat(auth.gateway.signOuts).isEqualTo(1)
    }

    @Test
    fun aNewNameIsSentAndShown() = runBlocking<Unit> {
        signIn()
        viewModel.setDisplayName("   ")
        assertThat(sentNames()).isEmpty()

        viewModel.setDisplayName("  Ann ")
        account { it is AccountState.SignedIn && it.displayName == "Ann" }
        assertThat(sentNames()).containsExactly(JsonPrimitive("Ann"))
    }

    @Test
    fun aChangeTheServerRefusesIsReportedOnceAndNotShown() = runBlocking {
        signIn()
        server.profileRemote.failure = ApiFailure.OFFLINE
        viewModel.setDigestEnabled(false)

        val problem = withTimeout(WAIT_MS) { viewModel.profileError.first { it != null } }
        assertThat(problem).isEqualTo(ApiFailure.OFFLINE)
        assertThat(server.database.householdDao().getUserProfile()!!.digestEnabled).isTrue()
        // Room tells the screen about the switch going back a moment after it is stored.
        account { it is AccountState.SignedIn && it.isDigestEnabled }

        viewModel.onProfileErrorShown()
        assertThat(viewModel.profileError.value).isNull()
    }

    /** The server counts the notes it has, and without sync it has none. */
    @Test
    fun theSummaryIsOfferedOnlyWhenNotesSync() = runBlocking<Unit> {
        server.tier.value = SubscriptionTier.FREE
        assertThat(signIn().hasDigest).isFalse()

        server.householdRemote.snapshot = household(ownerId = OTHER)
        server.households.refresh(ME)
        account { it is AccountState.SignedIn && it.hasDigest }

        server.householdRemote.snapshot = null
        server.households.refresh(ME)
        account { it is AccountState.SignedIn && !it.hasDigest }

        server.tier.value = SubscriptionTier.PREMIUM
        account { it is AccountState.SignedIn && it.hasDigest }
    }

    @Test
    fun theLockTurnsOnOnlyAfterAuthenticating() {
        val activity = Robolectric.buildActivity(FragmentActivity::class.java).setup().get()
        assertThat(viewModel.securityState.value.canAuthenticate).isTrue()

        authenticator.succeeds = false
        viewModel.setBiometricLockEnabled(activity, true)
        assertThat(viewModel.securityState.value.isLockEnabled).isFalse()

        authenticator.succeeds = true
        viewModel.setBiometricLockEnabled(activity, true)
        assertThat(viewModel.securityState.value.isLockEnabled).isTrue()
    }

    @Test
    fun whatChangedInSystemSettingsIsReadOnReturn() {
        assertThat(viewModel.canRemind.value).isFalse()
        shadowOf(server.context as Application).grantPermissions(
            Manifest.permission.ACCESS_FINE_LOCATION,
            Manifest.permission.ACCESS_BACKGROUND_LOCATION,
            Manifest.permission.POST_NOTIFICATIONS
        )
        authenticator.hasCredential = false
        viewModel.refresh()
        assertThat(viewModel.canRemind.value).isTrue()
        assertThat(viewModel.securityState.value.canAuthenticate).isFalse()
    }

    @Test
    fun aTapOnSyncStartsAPassAtOnce() {
        viewModel.syncNow()
        verify { server.scheduler.syncNow() }
        online.value = false
        assertThat(viewModel.isOnline.value).isFalse()
    }

    private companion object {
        const val WAIT_MS = 10_000L
    }
}
