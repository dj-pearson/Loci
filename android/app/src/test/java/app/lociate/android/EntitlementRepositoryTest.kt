package app.lociate.android

import android.app.Application
import android.content.Context
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.lociate.android.data.local.LociateDatabase
import app.lociate.android.data.local.entity.UserProfileEntity
import app.lociate.android.data.remote.api.ApiException
import app.lociate.android.data.remote.api.ApiFailure
import app.lociate.android.data.remote.api.AuthState
import app.lociate.android.data.remote.api.EdgeApi
import app.lociate.android.data.repository.EntitlementRepository
import app.lociate.android.domain.model.SubscriptionTier.FAMILY
import app.lociate.android.domain.model.SubscriptionTier.FREE
import app.lociate.android.domain.model.SubscriptionTier.PREMIUM
import app.lociate.android.widget.WidgetUpdater
import com.google.common.truth.Truth.assertThat
import io.mockk.coVerify
import io.mockk.mockk
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import org.junit.After
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.annotation.Config

/** US-328: where the plan comes from, and that nothing else can hand one out. */
@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(AndroidJUnit4::class)
@Config(application = Application::class)
class EntitlementRepositoryTest {

    private val context = ApplicationProvider.getApplicationContext<Context>()
    private val database = Room.inMemoryDatabaseBuilder(context, LociateDatabase::class.java)
        .allowMainThreadQueries()
        .setQueryExecutor { it.run() }
        .setTransactionExecutor { it.run() }
        .build()
    private val preferences = inMemoryPreferences()
    private val widget = mockk<WidgetUpdater>(relaxed = true)
    private val store = FakeStore()
    private var serverPlan = "free"
    private var questions = 0
    private val edge = object : EdgeApi {
        override suspend fun post(path: String, body: Map<String, String>): JsonObject {
            assertThat(path).isEqualTo("api/subscription/refresh")
            questions++
            if (serverPlan.isEmpty()) throw ApiException(ApiFailure.OFFLINE)
            return JsonObject(mapOf("tier" to JsonPrimitive(serverPlan)))
        }
    }
    private val auth = MutableStateFlow<AuthState>(AuthState.Loading)
    private val ana = AuthState.Authenticated("AUTH-ANA", "ana@b.co")
    private val ben = AuthState.Authenticated("auth-ben", "ben@b.co")

    @After
    fun tearDown() = database.close()

    /** What a cold start creates. */
    private fun launchApp() =
        EntitlementRepository(store, database.householdDao(), preferences, widget, edge)

    private fun test(block: suspend TestScope.() -> Unit) =
        runTest(UnconfinedTestDispatcher()) { block() }

    private fun TestScope.following() = launchApp().also { repository ->
        backgroundScope.launch { repository.follow(auth) }
    }

    @Test
    fun theCustomerIsTheSignedInAccount() = test {
        store.tiers["auth-ana"] = PREMIUM
        val repository = following()
        auth.value = ana

        assertThat(store.customerId).isEqualTo("auth-ana")
        assertThat(repository.tier.value).isEqualTo(PREMIUM)
        coVerify { widget.requestUpdate() }
    }

    @Test
    fun aPaidPlanSurvivesAnOfflineRestart() = test {
        store.tiers["auth-ana"] = FAMILY
        following()
        auth.value = ana

        store.offline = true
        auth.value = AuthState.Loading
        val restarted = following()
        assertThat(restarted.tier.value).isEqualTo(FAMILY)
        auth.value = ana
        assertThat(restarted.tier.value).isEqualTo(FAMILY)
    }

    @Test
    fun aPlanDoesNotPassToTheNextAccountEvenOffline() = test {
        store.tiers["auth-ana"] = FAMILY
        val repository = following()
        auth.value = ana

        store.offline = true
        auth.value = AuthState.Unauthenticated
        assertThat(repository.tier.value).isEqualTo(FREE)

        store.offline = false
        auth.value = ben
        assertThat(store.customerId).isEqualTo("auth-ben")
        assertThat(repository.tier.value).isEqualTo(FREE)
    }

    @Test
    fun aFailedLookupIsRepeatedOnTheNextForeground() = test {
        store.tiers["auth-ana"] = PREMIUM
        store.offline = true
        val repository = following()
        auth.value = ana
        assertThat(repository.tier.value).isEqualTo(FREE)

        store.offline = false
        repository.refresh()
        assertThat(repository.tier.value).isEqualTo(PREMIUM)
    }

    @Test
    fun anExpiryReportedByTheStoreEndsThePlan() = test {
        store.tiers["auth-ana"] = PREMIUM
        val repository = following()
        auth.value = ana
        database.householdDao().insertUserProfile(
            UserProfileEntity("p1", "AUTH-ANA", "Ana", subscriptionTier = "PREMIUM")
        )

        store.tierUpdates.emit(FREE)

        assertThat(repository.tier.value).isEqualTo(FREE)
        assertThat(database.householdDao().getUserProfile()?.subscriptionTier).isEqualTo("FREE")
    }

    @Test
    fun aLaggingServerRowDoesNotTakeAwayAPurchase() = test {
        store.tiers["auth-ana"] = PREMIUM
        val repository = following()
        auth.value = ana

        assertThat(repository.acceptServerTier("AUTH-ANA", FREE)).isEqualTo(PREMIUM)
        assertThat(repository.tier.value).isEqualTo(PREMIUM)
    }

    /** The purchase was made before signing in, so its receipt named no account. */
    @Test
    fun theServerIsAskedToLookAPlanUpUntilItKnowsIt() = test {
        store.tiers["auth-ana"] = PREMIUM
        serverPlan = ""
        val repository = following()
        auth.value = ana
        assertThat(questions).isEqualTo(1)

        serverPlan = "premium"
        repository.refresh()
        repository.refresh()
        assertThat(questions).isEqualTo(2)

        // It refused something the plan allows, so what it said before does not count.
        assertThat(repository.confirmRefusedPlan()).isTrue()
        assertThat(questions).isEqualTo(3)

        store.tiers["auth-ana"] = FAMILY
        assertThat(repository.restore()).isEqualTo(FAMILY)
        assertThat(questions).isEqualTo(4)
        assertThat(repository.confirmRefusedPlan()).isFalse()
    }

    @Test
    fun thereIsNothingToLookUpWithoutAPlanOrAnAccount() = test {
        store.tiers[null] = PREMIUM
        val repository = following()
        auth.value = AuthState.Unauthenticated
        assertThat(repository.tier.value).isEqualTo(PREMIUM)
        auth.value = ben
        assertThat(repository.confirmRefusedPlan()).isFalse()
        assertThat(questions).isEqualTo(0)
    }

    @Test
    fun withoutAStoreTheServerDecides() = test {
        store.isConfigured = false
        val repository = following()
        // The profile can arrive before the auth state has been seen here.
        assertThat(repository.acceptServerTier("AUTH-ANA", PREMIUM)).isEqualTo(PREMIUM)
        auth.value = ana
        assertThat(repository.tier.value).isEqualTo(PREMIUM)

        assertThat(repository.acceptServerTier("AUTH-ANA", FREE)).isEqualTo(FREE)
        auth.value = AuthState.Unauthenticated
        assertThat(repository.tier.value).isEqualTo(FREE)
    }
}
