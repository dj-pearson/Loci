package app.lociate.android

import android.content.SharedPreferences
import app.lociate.android.data.remote.api.AuthException
import app.lociate.android.data.remote.api.AuthFailure
import app.lociate.android.data.remote.api.AuthGateway
import app.lociate.android.data.remote.api.AuthRepository
import app.lociate.android.data.remote.api.AuthUser
import app.lociate.android.data.remote.api.ProfileRepository
import app.lociate.android.service.PushRegistrationService
import app.lociate.android.service.SecurityAuditLogger
import app.lociate.android.util.LoginAttemptTracker
import app.lociate.android.util.SecurePreferences
import app.lociate.android.util.SecureStoreFiles
import io.mockk.mockk
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.MutableSharedFlow

/** Real [SecurePreferences] on an in-memory store, with no Keystore involved. */
internal fun inMemoryPreferences(): SecurePreferences = SecurePreferences(
    object : SecureStoreFiles {
        override fun open(): SharedPreferences = throw IllegalStateException("no store in tests")
        override fun exists() = false
        override fun delete() = Unit
        override fun wasReset() = false
        override fun markReset() = 0L
        override fun clearResetMarker() = Unit
        override fun isDeviceSecure() = false
    }
)

/** A scriptable server. Set [failure] to make the next calls fail. */
class FakeAuthGateway : AuthGateway {
    var stored: AuthUser? = null
    var failure: AuthFailure? = null
    var signsUpDirectly = false
    var signUpName: String? = null
    var signOuts = 0
    var refreshes = 0
    var newPassword: String? = null
    val cleared = MutableSharedFlow<Unit>()

    private fun <T> respond(value: () -> T): T {
        failure?.let { throw AuthException(it) }
        return value()
    }

    override suspend fun awaitInitialization() = Unit
    override suspend fun sessionUser(): AuthUser? = stored
    override val sessionCleared = cleared

    override suspend fun signIn(email: String, password: String) = respond {
        AuthUser("auth-1", email).also { stored = it }
    }

    override suspend fun signUp(email: String, password: String, fullName: String) = respond {
        signUpName = fullName
        if (signsUpDirectly) AuthUser("auth-1", email).also { stored = it } else null
    }

    override suspend fun sendPasswordReset(email: String) = respond { }
    override suspend fun exchangeCode(code: String) = respond {
        AuthUser("auth-1", "a@b.co").also { stored = it }
    }
    override suspend fun updatePassword(password: String) = respond { newPassword = password }
    override suspend fun refreshUser() = respond { refreshes++; Unit }
    override suspend fun signOut() {
        signOuts++
        stored = null
    }
}

internal class AuthFixture(
    scope: CoroutineScope,
    val preferences: SecurePreferences = inMemoryPreferences(),
    val profile: ProfileRepository = mockk(relaxed = true)
) {
    val gateway = FakeAuthGateway()
    val tracker = LoginAttemptTracker(preferences)
    val push = mockk<PushRegistrationService>(relaxed = true)
    val audit = mockk<SecurityAuditLogger>(relaxed = true)
    val repository = AuthRepository(gateway, profile, preferences, tracker, push, audit, scope)
}
