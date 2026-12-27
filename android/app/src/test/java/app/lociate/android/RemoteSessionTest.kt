package app.lociate.android

import android.app.Application
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.lociate.android.data.remote.SecureCodeVerifierCache
import app.lociate.android.data.remote.SecureSessionManager
import app.lociate.android.data.remote.SupabaseClientProvider
import app.lociate.android.data.remote.api.ApiException
import app.lociate.android.data.remote.api.ApiFailure
import app.lociate.android.data.remote.api.RemoteSession
import com.google.common.truth.Truth.assertThat
import io.github.jan.supabase.auth.Auth
import io.github.jan.supabase.auth.auth
import io.github.jan.supabase.auth.status.SessionStatus
import io.github.jan.supabase.auth.user.UserInfo
import io.github.jan.supabase.auth.user.UserSession
import io.github.jan.supabase.createSupabaseClient
import io.ktor.client.engine.mock.MockEngine
import io.ktor.client.engine.mock.respond
import io.ktor.http.ContentType
import io.ktor.http.HttpHeaders
import io.ktor.http.HttpStatusCode
import io.ktor.http.headersOf
import io.mockk.every
import io.mockk.mockk
import java.io.IOException
import kotlin.time.Duration.Companion.hours
import kotlinx.coroutines.runBlocking
import kotlinx.datetime.Clock
import org.junit.After
import org.junit.Assert.assertThrows
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.annotation.Config

/** US-325: a sync in the background, where the SDK has put its session away. */
@RunWith(AndroidJUnit4::class)
@Config(application = Application::class)
class RemoteSessionTest {

    private val preferences = inMemoryPreferences()
    private val sessions = SecureSessionManager(preferences)
    private var status = HttpStatusCode.OK
    private var isOffline = false
    private var renewals = 0
    private val user = """{"id":"$AUTH","aud":"authenticated"}"""

    private val client = createSupabaseClient("https://api.example.org", "anon-key") {
        httpEngine = MockEngine {
            if (isOffline) throw IOException("no route")
            renewals++
            respond(
                if (status == HttpStatusCode.OK) {
                    """{"access_token":"new","refresh_token":"r2","expires_in":3600,""" +
                        """"token_type":"bearer","user":$user}"""
                } else {
                    """{"code":"x","error_code":"refresh_token_not_found","msg":"m"}"""
                },
                status,
                headersOf(HttpHeaders.ContentType, ContentType.Application.Json.toString())
            )
        }
        install(Auth) {
            sessionManager = sessions
            codeVerifierCache = SecureCodeVerifierCache(preferences)
            enableLifecycleCallbacks = false
            autoLoadFromStorage = false
            alwaysAutoRefresh = false
        }
    }
    private val remote = RemoteSession(
        mockk<SupabaseClientProvider> { every { client } returns this@RemoteSessionTest.client }
    )

    /** What the SDK does when the app goes to the background; its method is internal. */
    @Before
    fun goToTheBackground() {
        client.auth.javaClass.getMethod("resetLoadingState").invoke(client.auth)
        assertThat(client.auth.sessionStatus.value).isEqualTo(SessionStatus.Initializing)
    }

    @After
    fun tearDown() = runBlocking { client.close() }

    private fun store(isExpired: Boolean) = runBlocking {
        val lifetime = if (isExpired) (-1).hours else 1.hours
        sessions.saveSession(
            UserSession(
                accessToken = "old",
                refreshToken = "r1",
                expiresIn = 3600,
                tokenType = "bearer",
                user = UserInfo(aud = "authenticated", id = AUTH),
                expiresAt = Clock.System.now() + lifetime
            )
        )
    }

    private fun authId() = runBlocking { remote.authId() }
    private fun failure() = assertThrows(ApiException::class.java) { authId() }.failure

    @Test
    fun nobodyIsSignedIn() = assertThat(authId()).isNull()

    @Test
    fun aStoredSessionIsUsedAsItIs() {
        store(isExpired = false)
        assertThat(authId()).isEqualTo(AUTH)
        assertThat(renewals).isEqualTo(0)
    }

    @Test
    fun anExpiredSessionIsRenewedFirst() {
        store(isExpired = true)
        assertThat(authId()).isEqualTo(AUTH)
        assertThat(renewals).isEqualTo(1)
        assertThat(runBlocking { sessions.loadSession()!!.accessToken }).isEqualTo("new")
    }

    @Test
    fun beingOfflineOrTheServerBeingDownKeepsTheSession() {
        store(isExpired = true)
        isOffline = true
        assertThat(failure()).isEqualTo(ApiFailure.OFFLINE)
        isOffline = false
        status = HttpStatusCode.ServiceUnavailable
        assertThat(failure()).isEqualTo(ApiFailure.SERVER)
        assertThat(runBlocking { sessions.loadSession() }).isNotNull()
    }

    @Test
    fun aRefusedRenewalEndsTheSession() {
        store(isExpired = true)
        status = HttpStatusCode.BadRequest
        assertThat(failure()).isEqualTo(ApiFailure.SESSION_ENDED)
        assertThat(runBlocking { sessions.loadSession() }).isNull()
    }
}
