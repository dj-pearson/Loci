package app.lociate.android

import android.app.Application
import android.content.Context
import android.content.SharedPreferences
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.lociate.android.data.remote.SecureCodeVerifierCache
import app.lociate.android.data.remote.SecureSessionManager
import app.lociate.android.util.LoginAttemptTracker
import app.lociate.android.util.SecurePreferences
import app.lociate.android.util.SecureStoreFiles
import com.google.common.truth.Truth.assertThat
import io.github.jan.supabase.auth.user.UserInfo
import io.github.jan.supabase.auth.user.UserSession
import java.io.File
import java.security.KeyStoreException
import kotlinx.coroutines.test.runTest
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.annotation.Config

@RunWith(AndroidJUnit4::class)
@Config(application = Application::class)
class SecurePreferencesTest {

    private val context = ApplicationProvider.getApplicationContext<Context>()
    private val session = UserSession(
        accessToken = "access-value",
        refreshToken = "refresh-value",
        expiresIn = 3600,
        tokenType = "bearer",
        user = UserInfo(aud = "authenticated", id = "auth-1", email = "a@b.co")
    )

    private inner class FakeFiles(
        private var failures: Int = 0,
        private val exists: Boolean = false,
        private val deviceSecure: Boolean = true
    ) : SecureStoreFiles {
        var resetAt: Long? = null
        var deletions = 0
        override fun open(): SharedPreferences {
            if (failures-- > 0) throw KeyStoreException("unavailable")
            return context.getSharedPreferences("fake_store", Context.MODE_PRIVATE)
        }
        override fun exists() = exists
        override fun delete() { deletions++ }
        override fun wasReset() = resetAt != null
        override fun markReset() = resetAt ?: System.currentTimeMillis().also { resetAt = it }
        override fun clearResetMarker() { resetAt = null }
        override fun isDeviceSecure() = deviceSecure
    }

    @Test
    fun `a session round-trips through secure preferences`() = runTest {
        val prefs = SecurePreferences(FakeFiles())
        val manager = SecureSessionManager(prefs)

        manager.saveSession(session)
        // A second manager, so the value has to come from storage.
        val restored = SecureSessionManager(prefs).loadSession()

        assertThat(restored?.accessToken).isEqualTo("access-value")
        assertThat(restored?.refreshToken).isEqualTo("refresh-value")
        assertThat(restored?.expiresAt).isEqualTo(session.expiresAt)
        assertThat(restored?.user?.email).isEqualTo("a@b.co")

        manager.deleteSession()
        assertThat(manager.loadSession()).isNull()
    }

    @Test
    fun `an unreadable session is discarded instead of crashing`() = runTest {
        val prefs = SecurePreferences(FakeFiles())
        prefs.putString(SecurePreferences.KEY_SESSION, "{not json")

        assertThat(SecureSessionManager(prefs).loadSession()).isNull()
        assertThat(prefs.getString(SecurePreferences.KEY_SESSION)).isNull()
    }

    @Test
    fun `the code verifier round-trips`() = runTest {
        val cache = SecureCodeVerifierCache(SecurePreferences(FakeFiles()))
        cache.saveCodeVerifier("verifier")
        assertThat(cache.loadCodeVerifier()).isEqualTo("verifier")
        cache.deleteCodeVerifier()
        assertThat(cache.loadCodeVerifier()).isNull()
    }

    @Test
    fun `one Keystore failure recreates the store and is reported`() {
        val files = FakeFiles(failures = 1, exists = true)
        val prefs = SecurePreferences(files)

        assertThat(prefs.storageState).isEqualTo(SecurePreferences.StorageState.RECREATED)
        assertThat(prefs.openFailure).isInstanceOf(KeyStoreException::class.java)
        assertThat(files.deletions).isEqualTo(1)
        assertThat(files.wasReset()).isFalse()
    }

    @Test
    fun `losing the store locks the app and pauses password sign-in`() {
        val prefs = SecurePreferences(FakeFiles(failures = 1, exists = true))

        assertThat(prefs.getBoolean(SecurePreferences.KEY_BIOMETRIC_ENABLED)).isTrue()
        val lockout = LoginAttemptTracker(prefs).checkLockout("a@b.co")
        assertThat(lockout.isLockedOut).isTrue()
        assertThat(lockout.remainingSeconds).isAtMost(120)
    }

    @Test
    fun `losing the store does not lock out someone without a screen lock`() {
        val prefs = SecurePreferences(
            FakeFiles(failures = 1, exists = true, deviceSecure = false)
        )
        assertThat(prefs.getBoolean(SecurePreferences.KEY_BIOMETRIC_ENABLED)).isFalse()
    }

    @Test
    fun `a failure on a fresh install assumes nothing was lost`() {
        val prefs = SecurePreferences(FakeFiles(failures = 2, exists = false))
        assertThat(prefs.getBoolean(SecurePreferences.KEY_BIOMETRIC_ENABLED)).isFalse()
        assertThat(LoginAttemptTracker(prefs).checkLockout("a@b.co").isLockedOut).isFalse()
    }

    @Test
    fun `a permanent Keystore failure leaves a usable, signed-out store in memory`() = runTest {
        val prefs = SecurePreferences(FakeFiles(failures = Int.MAX_VALUE, exists = true))
        val manager = SecureSessionManager(prefs)

        assertThat(prefs.storageState).isEqualTo(SecurePreferences.StorageState.MEMORY_ONLY)
        assertThat(manager.loadSession()).isNull()

        manager.saveSession(session)
        assertThat(manager.loadSession()?.accessToken).isEqualTo("access-value")
        prefs.clear()
        assertThat(manager.loadSession()).isNull()
    }

    @Test
    fun `clearing keeps only the named values`() {
        val inMemory = SecurePreferences(FakeFiles(failures = Int.MAX_VALUE))
        for (prefs in listOf(SecurePreferences(FakeFiles()), inMemory)) {
            prefs.putStringNow("kept", "a")
            prefs.putBoolean("kept_too", true)
            prefs.putString("gone", "b")
            prefs.putLong("gone_too", 1)

            prefs.clearExcept(setOf("kept", "kept_too", "never_set"))

            assertThat(prefs.getString("kept")).isEqualTo("a")
            assertThat(prefs.getBoolean("kept_too")).isTrue()
            assertThat(prefs.getString("gone")).isNull()
            assertThat(prefs.getLong("gone_too")).isEqualTo(0)
        }
    }

    /** Robolectric has no AndroidKeyStore, so this is the real failure path end to end. */
    @Test
    fun `nothing is written in the clear when the real Keystore is missing`() = runTest {
        val prefs = SecurePreferences(context)
        assertThat(prefs.storageState).isEqualTo(SecurePreferences.StorageState.MEMORY_ONLY)
        assertThat(prefs.openFailure).isNotNull()

        SecureSessionManager(prefs).saveSession(session)

        val leaked = File(context.applicationInfo.dataDir).walkTopDown()
            .filter { it.isFile }
            .any { "access-value" in it.readText() || "refresh-value" in it.readText() }
        assertThat(leaked).isFalse()
    }
}
