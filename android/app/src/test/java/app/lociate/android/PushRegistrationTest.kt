package app.lociate.android

import android.app.Application
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.work.NetworkType
import androidx.work.WorkManager
import androidx.work.testing.WorkManagerTestInitHelper
import app.lociate.android.data.remote.api.ApiException
import app.lociate.android.data.remote.api.ApiFailure
import app.lociate.android.data.remote.api.RemoteSession
import app.lociate.android.service.PushRegistrationService
import app.lociate.android.service.PushTokenWorker
import app.lociate.android.service.PushTokens
import com.google.common.truth.Truth.assertThat
import io.mockk.coEvery
import io.mockk.mockk
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertThrows
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.annotation.Config

/** US-331 */
@RunWith(AndroidJUnit4::class)
@Config(application = Application::class)
class PushRegistrationTest {

    @get:Rule
    val resetWorkManager = ResetWorkManagerRule()

    /** Like Firebase: the token stays the same until it is deleted. */
    private class FakeTokens : PushTokens {
        override var isAvailable = true
        var generation = 1
        override suspend fun current() = "token-$generation"
        override suspend fun delete() {
            generation++
        }
    }

    private val f = ServerFixture()
    private val tokens = FakeTokens()
    private var signedIn: String? = null
    private val session = mockk<RemoteSession> { coEvery { authId() } answers { signedIn } }
    private val push =
        PushRegistrationService(f.context, tokens, f.profileRemote, session, f.preferences)

    @Before
    fun setUp() = WorkManagerTestInitHelper.initializeTestWorkManager(f.context)

    @After
    fun tearDown() = f.close()

    private fun reconcile() = runBlocking { push.reconcile() }
    private fun written() = f.profileRemote.pushTokens
    private fun jobs() = WorkManager.getInstance(f.context)
        .getWorkInfosForUniqueWork(PushTokenWorker.WORK_NAME).get()

    @Test
    fun aTokenIsWrittenOnceThereIsASession() {
        reconcile()
        assertThat(written()).isEmpty()

        signedIn = AUTH
        reconcile()
        reconcile()
        assertThat(written()).containsExactly("token-1" to true)
    }

    /** Another phone of the account may have pushed it out, or the server dropped it. */
    @Test
    fun everyAppStartRegistersAgain() {
        signedIn = AUTH
        reconcile()
        val restarted =
            PushRegistrationService(f.context, tokens, f.profileRemote, session, f.preferences)
        runBlocking { restarted.reconcile() }
        assertThat(written()).containsExactly("token-1" to true, "token-1" to true)
    }

    @Test
    fun aReplacedTokenIsWrittenAgain() {
        signedIn = AUTH
        reconcile()
        tokens.generation = 2
        reconcile()
        assertThat(written().last()).isEqualTo("token-2" to true)
    }

    @Test
    fun theNextAccountOnThisPhoneGetsTheToken() {
        signedIn = AUTH
        reconcile()
        runBlocking { push.onSignOut() }
        assertThat(written().last()).isEqualTo("token-1" to false)

        signedIn = "auth-second"
        reconcile()
        assertThat(written().last()).isEqualTo("token-1" to true)
    }

    /** The first account's row still names the old token, which therefore has to die. */
    @Test
    fun signingOutOfflineKillsTheTokenWhenTheConnectionIsBack() {
        signedIn = AUTH
        reconcile()
        f.profileRemote.failure = ApiFailure.OFFLINE
        runBlocking { push.onSignOut() }
        signedIn = null

        assertThat(jobs().single().constraints.requiredNetworkType).isEqualTo(NetworkType.CONNECTED)
        f.profileRemote.failure = null
        reconcile()
        assertThat(tokens.generation).isEqualTo(2)

        signedIn = "auth-second"
        reconcile()
        assertThat(written().last()).isEqualTo("token-2" to true)
        assertThat(tokens.generation).isEqualTo(2)
    }

    @Test
    fun aFailedWriteIsReportedAndRepeated() {
        signedIn = AUTH
        f.profileRemote.failure = ApiFailure.SERVER
        assertThrows(ApiException::class.java) { reconcile() }
        f.profileRemote.failure = null
        reconcile()
        assertThat(written()).hasSize(1)
    }

    @Test
    fun aBuildWithoutFirebaseDoesNothing() {
        tokens.isAvailable = false
        signedIn = AUTH
        push.requestReconcile()
        reconcile()
        assertThat(written()).isEmpty()
        assertThat(jobs()).isEmpty()
    }

    @Test
    fun theSummaryHasItsOwnChannel() {
        assertThat(LociateApplication.CHANNEL_DIGEST)
            .isNotEqualTo(LociateApplication.CHANNEL_GEOFENCE)
    }
}
