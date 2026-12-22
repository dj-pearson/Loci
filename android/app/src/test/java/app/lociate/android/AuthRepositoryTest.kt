package app.lociate.android

import app.lociate.android.data.remote.api.AuthFailure
import app.lociate.android.data.remote.api.AuthResult
import app.lociate.android.data.remote.api.AuthState
import app.lociate.android.data.remote.api.AuthUser
import app.lociate.android.data.remote.api.EmailLink
import app.lociate.android.data.remote.api.EmailLinkResult
import app.lociate.android.data.remote.api.ProfileDto
import app.lociate.android.data.remote.api.SupabaseAuthGateway
import app.lociate.android.service.SecurityAuditEvent
import app.lociate.android.util.SecurePreferences
import com.google.common.truth.Truth.assertThat
import io.mockk.coVerify
import io.mockk.coVerifyOrder
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class AuthRepositoryTest {

    private val email = "a@b.co"

    private fun test(block: suspend TestScope.(AuthFixture) -> Unit) =
        runTest(UnconfinedTestDispatcher()) { block(AuthFixture(backgroundScope)) }

    @Test
    fun `signing in authenticates, fetches the profile and binds push`() = test { f ->
        assertThat(f.repository.signIn("  A@B.co ", "pw")).isEqualTo(AuthResult.Success)
        assertThat(f.repository.authState.value)
            .isEqualTo(AuthState.Authenticated("auth-1", email))
        coVerify { f.profile.refresh("auth-1") }
        coVerify { f.push.requestReconcile() }
        coVerify { f.audit.log(SecurityAuditEvent.SIGN_IN_SUCCESS, email) }
    }

    @Test
    fun `being offline never counts towards the lockout`() = test { f ->
        f.gateway.failure = AuthFailure.NETWORK
        repeat(20) {
            assertThat(f.repository.signIn(email, "pw"))
                .isEqualTo(AuthResult.Failure(AuthFailure.NETWORK))
        }
        assertThat(f.tracker.checkLockout(email).failureCount).isEqualTo(0)
    }

    @Test
    fun `wrong passwords lock the account and report the wait`() = test { f ->
        f.gateway.failure = AuthFailure.INVALID_CREDENTIALS
        repeat(5) { f.repository.signIn(email, "pw") }
        f.gateway.failure = null

        val result = f.repository.signIn(email, "right") as AuthResult.Failure
        assertThat(result.reason).isEqualTo(AuthFailure.LOCKED_OUT)
        assertThat(result.retryAfterMinutes).isAtLeast(1)
        // The third failure starts the lockout; later attempts never reach the server.
        coVerify(exactly = 3) { f.audit.log(SecurityAuditEvent.SIGN_IN_FAILURE, email) }
    }

    @Test
    fun `sign-up sends the full name exactly as typed`() = test { f ->
        assertThat(f.repository.signUp(email, "pw", " O'Brien "))
            .isEqualTo(AuthResult.ConfirmationRequired)
        assertThat(f.gateway.signUpName).isEqualTo("O'Brien")

        val metadata = SupabaseAuthGateway.signUpMetadata("O'Brien")
        assertThat(metadata.getValue("full_name").jsonPrimitive.content).isEqualTo("O'Brien")
        assertThat(f.repository.authState.value).isNotInstanceOf(
            AuthState.Authenticated::class.java
        )
    }

    @Test
    fun `sign-up does not reveal that an address is taken`() = test { f ->
        f.gateway.failure = AuthFailure.ACCOUNT_EXISTS
        assertThat(f.repository.signUp(email, "pw", "Ana"))
            .isEqualTo(AuthResult.ConfirmationRequired)
    }

    @Test
    fun `sign-up without confirmation signs straight in`() = test { f ->
        f.gateway.signsUpDirectly = true
        assertThat(f.repository.signUp(email, "pw", "Ana")).isEqualTo(AuthResult.Success)
        assertThat(f.repository.authState.value).isInstanceOf(AuthState.Authenticated::class.java)
    }

    @Test
    fun `a stored session survives a cold start offline`() = test { f ->
        f.gateway.stored = AuthUser("auth-1", email)
        f.gateway.failure = AuthFailure.NETWORK
        f.repository.restoreSession()

        assertThat(f.repository.authState.value)
            .isEqualTo(AuthState.Authenticated("auth-1", email))
        assertThat(f.gateway.signOuts).isEqualTo(0)
    }

    @Test
    fun `a session idle for more than 30 days is ended on launch`() = test { f ->
        f.gateway.stored = AuthUser("auth-1", email)
        f.preferences.putLong(
            SecurePreferences.KEY_LAST_ACTIVITY,
            System.currentTimeMillis() - TimeUnit.DAYS.toMillis(31)
        )
        f.repository.restoreSession()

        assertThat(f.repository.authState.value).isEqualTo(AuthState.Unauthenticated)
        assertThat(f.gateway.signOuts).isEqualTo(1)
        coVerify { f.audit.log(SecurityAuditEvent.SESSION_EXPIRED, any()) }
    }

    @Test
    fun `coming to the foreground restarts the idle clock`() = test { f ->
        f.gateway.stored = AuthUser("auth-1", email)
        val old = System.currentTimeMillis() - TimeUnit.DAYS.toMillis(29)
        f.preferences.putLong(SecurePreferences.KEY_LAST_ACTIVITY, old)
        f.repository.restoreSession()
        f.repository.onForeground()

        assertThat(f.repository.authState.value).isInstanceOf(AuthState.Authenticated::class.java)
        assertThat(f.preferences.getLong(SecurePreferences.KEY_LAST_ACTIVITY)).isGreaterThan(old)
    }

    @Test
    fun `a session revoked by the server signs the user out once`() = test { f ->
        f.gateway.stored = AuthUser("auth-1", email)
        backgroundScope.launch { f.repository.restoreAndObserveSession() }

        // A stale signal while the session is fine changes nothing.
        f.gateway.cleared.emit(Unit)
        assertThat(f.repository.authState.value).isInstanceOf(AuthState.Authenticated::class.java)

        f.gateway.stored = null
        f.gateway.cleared.emit(Unit)
        f.gateway.cleared.emit(Unit)
        assertThat(f.repository.authState.value).isEqualTo(AuthState.Unauthenticated)
        coVerify(exactly = 1) { f.audit.log(SecurityAuditEvent.SESSION_EXPIRED, any()) }
    }

    @Test
    fun `signing out clears the push token first, then the session and the profile`() = test { f ->
        f.repository.signIn(email, "pw")
        f.repository.signOut()

        assertThat(f.repository.authState.value).isEqualTo(AuthState.Unauthenticated)
        assertThat(f.gateway.stored).isNull()
        assertThat(f.preferences.getString(SecurePreferences.KEY_USER_ID)).isNull()
        coVerifyOrder {
            f.audit.log(SecurityAuditEvent.SIGN_OUT, email)
            f.push.onSignOut()
            f.profile.clear()
        }
    }

    @Test
    fun `a reset link signs in, asks for a new password and lifts the lockout`() = test { f ->
        f.gateway.failure = AuthFailure.INVALID_CREDENTIALS
        repeat(5) { f.repository.signIn(email, "pw") }
        f.gateway.failure = null

        f.repository.requestPasswordReset(email)
        assertThat(f.repository.completeEmailLink("code-123"))
            .isEqualTo(EmailLinkResult.Completed(EmailLink.PASSWORD_RESET))
        assertThat(f.tracker.checkLockout(email).isLockedOut).isFalse()
        assertThat(f.repository.updatePassword("N3wPassword"))
            .isEqualTo(AuthResult.Success)
        assertThat(f.gateway.newPassword).isEqualTo("N3wPassword")
    }

    @Test
    fun `a link this device never asked for is refused`() = test { f ->
        assertThat(f.repository.completeEmailLink("code-123"))
            .isEqualTo(EmailLinkResult.Failed(AuthFailure.LINK_INVALID))
        assertThat(f.gateway.stored).isNull()
    }

    @Test
    fun `server errors map to what the user can do about them`() {
        assertThat(AuthFailure.from("invalid_credentials", 400))
            .isEqualTo(AuthFailure.INVALID_CREDENTIALS)
        assertThat(AuthFailure.from("email_not_confirmed", 400))
            .isEqualTo(AuthFailure.EMAIL_NOT_CONFIRMED)
        assertThat(AuthFailure.from(null, 429)).isEqualTo(AuthFailure.RATE_LIMITED)
        assertThat(AuthFailure.from(null, 400)).isEqualTo(AuthFailure.SERVER)
        assertThat(AuthFailure.from("unexpected_failure", 500)).isEqualTo(AuthFailure.SERVER)
    }

    @Test
    fun `an unknown tier from the server unlocks nothing`() {
        assertThat(ProfileDto("p1", "Ana", "family").toEntity("auth-1").subscriptionTier)
            .isEqualTo("FAMILY")
        assertThat(ProfileDto("p1", null, "platinum").toEntity("auth-1").subscriptionTier)
            .isEqualTo("FREE")
    }
}
