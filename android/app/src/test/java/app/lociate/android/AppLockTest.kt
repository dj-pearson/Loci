package app.lociate.android

import android.app.Application
import android.view.WindowManager
import androidx.fragment.app.FragmentActivity
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.lociate.android.service.BiometricAuthenticator
import app.lociate.android.service.BiometricLockService
import app.lociate.android.service.SecurityAuditEvent
import app.lociate.android.service.SecurityAuditLogger
import app.lociate.android.ui.component.setHiddenFromRecents
import app.lociate.android.util.SecurePreferences
import com.google.common.truth.Truth.assertThat
import io.mockk.coVerify
import io.mockk.mockk
import kotlinx.coroutines.runBlocking
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.annotation.Config

/** Stands in for the system prompt. */
class FakeAuthenticator : BiometricAuthenticator {
    var hasCredential = true
    var succeeds = true
    var prompts = 0

    override fun canAuthenticate() = hasCredential
    override suspend fun prompt(activity: FragmentActivity): Boolean {
        prompts++
        return succeeds
    }
}

/** US-323: when the lock may be turned on and off, and what it does. */
@RunWith(AndroidJUnit4::class)
@Config(application = Application::class)
class AppLockTest {

    private val preferences = inMemoryPreferences()
    private val audit = mockk<SecurityAuditLogger>(relaxed = true)
    private val authenticator = FakeAuthenticator()
    private val lock = BiometricLockService(preferences, audit, authenticator)
    private val activity = mockk<FragmentActivity>()

    private fun setEnabled(enabled: Boolean) = runBlocking { lock.setEnabled(activity, enabled) }

    @Test
    fun itCannotBeTurnedOnWithoutACredential() {
        authenticator.hasCredential = false
        assertThat(setEnabled(true)).isFalse()
        assertThat(lock.isEnabled.value).isFalse()
        assertThat(authenticator.prompts).isEqualTo(0)
    }

    @Test
    fun itIsTurnedOnOnlyAfterASuccessfulPrompt() {
        authenticator.succeeds = false
        assertThat(setEnabled(true)).isFalse()
        assertThat(preferences.getBoolean(SecurePreferences.KEY_BIOMETRIC_ENABLED)).isFalse()

        authenticator.succeeds = true
        assertThat(setEnabled(true)).isTrue()
        assertThat(preferences.getBoolean(SecurePreferences.KEY_BIOMETRIC_ENABLED)).isTrue()
    }

    @Test
    fun turningItOffAlsoNeedsTheUser() {
        setEnabled(true)
        authenticator.succeeds = false
        assertThat(setEnabled(false)).isFalse()
        assertThat(lock.isEnabled.value).isTrue()

        authenticator.succeeds = true
        assertThat(setEnabled(false)).isTrue()
        lock.recordBackgroundTransition()
        assertThat(lock.isLocked.value).isFalse()
    }

    @Test
    fun unlockingAndFailingAreBothLogged() = runBlocking {
        setEnabled(true)
        lock.recordBackgroundTransition()
        assertThat(lock.isLocked.value).isTrue()

        authenticator.succeeds = false
        assertThat(lock.authenticate(activity)).isFalse()
        assertThat(lock.isLocked.value).isTrue()
        coVerify(exactly = 1) { audit.log(SecurityAuditEvent.BIOMETRIC_FAILURE) }

        authenticator.succeeds = true
        assertThat(lock.authenticate(activity)).isTrue()
        assertThat(lock.isLocked.value).isFalse()
        coVerify(exactly = 2) { audit.log(SecurityAuditEvent.BIOMETRIC_UNLOCK) }
    }

    @Test
    fun losingTheCredentialDoesNotOpenTheApp() {
        setEnabled(true)
        authenticator.hasCredential = false
        lock.recordBackgroundTransition()
        lock.lockIfNeeded()
        assertThat(lock.isLocked.value).isTrue()
    }

    @Test
    fun olderVersionsHideTheRecentsPreviewWithASecureWindow() {
        val real = Robolectric.buildActivity(FragmentActivity::class.java).setup().get()
        fun isSecure() =
            real.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE != 0

        real.setHiddenFromRecents(true, sdk = 32)
        assertThat(isSecure()).isTrue()
        real.setHiddenFromRecents(false, sdk = 32)
        assertThat(isSecure()).isFalse()
        // Newer versions keep the user's own screenshots working.
        real.setHiddenFromRecents(true, sdk = 33)
        assertThat(isSecure()).isFalse()
    }
}
