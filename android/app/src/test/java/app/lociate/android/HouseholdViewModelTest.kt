package app.lociate.android

import android.app.Activity
import android.app.Application
import android.content.Intent
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.lociate.android.data.remote.api.ApiException
import app.lociate.android.data.remote.api.ApiFailure
import app.lociate.android.data.remote.api.AuthRepository
import app.lociate.android.data.remote.api.AuthState
import app.lociate.android.data.remote.api.HouseholdError
import app.lociate.android.data.remote.api.SupabaseEdgeApi
import app.lociate.android.domain.model.SubscriptionTier
import app.lociate.android.ui.screen.household.HouseholdAccount
import app.lociate.android.ui.screen.household.HouseholdUiState
import app.lociate.android.ui.screen.household.HouseholdViewModel
import app.lociate.android.ui.screen.household.shareInvite
import app.lociate.android.ui.screen.household.text
import com.google.common.truth.Truth.assertThat
import io.mockk.coEvery
import io.mockk.every
import io.mockk.mockk
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

/** US-326, US-327, US-235. */
@RunWith(AndroidJUnit4::class)
@Config(application = Application::class)
class HouseholdViewModelTest {

    @get:Rule
    val main = MainDispatcherRule()

    private val f = ServerFixture()
    private val auth = MutableStateFlow<AuthState>(AuthState.Authenticated(AUTH, "me@example.org"))

    @Before
    fun setUp() = runBlocking {
        f.tier.value = SubscriptionTier.FAMILY
        f.profiles.refresh(AUTH)
    }

    @After
    fun tearDown() {
        models.forEach { it.stop() }
        f.close()
    }

    private val models = mutableListOf<HouseholdViewModel>()

    /** Waits for the database, which answers on a thread of its own. */
    private fun HouseholdViewModel.await(
        isReached: (HouseholdUiState) -> Boolean
    ): HouseholdUiState = runBlocking { withTimeout(5_000) { uiState.first(isReached) } }

    private fun HouseholdViewModel.awaitError() = await { it.action.error != null }.action.error
    private fun HouseholdViewModel.awaitDone() = await { it.action.isDone && !it.action.isBusy }

    private fun viewModel() = HouseholdViewModel(
        f.households,
        f.profiles,
        f.entitlements,
        mockk<AuthRepository> { every { authState } returns auth }
    ).also(models::add)

    private fun inHousehold(ownerId: String): HouseholdViewModel {
        f.householdRemote.snapshot = household(ownerId)
        return viewModel().apply {
            refresh()
            await { it.household != null && it.members.size == 2 && it.currentUserId != null }
        }
    }

    private fun refused(code: String) = ApiException(ApiFailure.REFUSED, code)

    @Test
    fun theOwnerIsWhoeverTheHouseholdNames() {
        with(inHousehold(ownerId = ME).uiState.value) {
            assertThat(isOwner).isTrue()
            assertThat(members.map { isMe(it) }).containsExactly(true, false)
            assertThat(canInvite).isTrue()
        }
    }

    /** There is an owner in the list, but it is somebody else. */
    @Test
    fun aMemberIsNotTheOwner() {
        with(inHousehold(ownerId = OTHER).uiState.value) {
            assertThat(isOwner).isFalse()
            assertThat(canInvite).isFalse()
            assertThat(members).hasSize(2)
        }
    }

    @Test
    fun leavingIsDoneOnlyWhenTheServerSaysSo() {
        val model = inHousehold(ownerId = OTHER)
        f.householdRemote.failure = ApiException(ApiFailure.OFFLINE)
        model.leaveHousehold()
        assertThat(model.awaitError()).isEqualTo(HouseholdError.OFFLINE)
        assertThat(model.uiState.value.action.isDone).isFalse()
        assertThat(model.uiState.value.household).isNotNull()

        // A delete that was not allowed is a success with no rows.
        f.householdRemote.failure = null
        f.householdRemote.removesNothing = true
        model.leaveHousehold()
        assertThat(model.await { it.action.error == HouseholdError.FAILED }.household).isNotNull()
        assertThat(model.uiState.value.action.isDone).isFalse()

        f.householdRemote.removesNothing = false
        model.leaveHousehold()
        model.awaitDone()
        model.await { it.household == null }
    }

    @Test
    fun theOwnerCanRemoveInviteAndDelete() {
        val model = inHousehold(ownerId = ME)
        model.removeMember(model.uiState.value.members.first { it.userId == OTHER })
        model.await { !it.action.isBusy }
        assertThat(f.householdRemote.calls).contains("remove $OTHER")

        model.createInvite()
        val invited = model.await { it.household?.inviteCode == "ABC234" && !it.action.isBusy }
        assertThat(invited.household!!.inviteExpiresAt).isEqualTo(4_000_000_000_000)

        model.deleteHousehold()
        model.awaitDone()
        model.await { it.household == null }
    }

    @Test
    fun creatingAsksTheServerAndShowsWhatItMade() {
        val model = viewModel()
        model.createHousehold("  The Millers ")
        model.awaitDone()
        assertThat(f.householdRemote.calls).contains("create The Millers")
        model.await { it.household?.name == "The Millers" }
    }

    @Test
    fun aRefusedHouseholdIsNotShown() {
        val model = viewModel()
        f.householdRemote.failure = refused("family_required")
        model.createHousehold("Home")
        // Paid for on this phone, so "you need Family" would be wrong.
        assertThat(model.awaitError()).isEqualTo(HouseholdError.PLAN_PENDING)
        assertThat(model.uiState.value.household).isNull()

        f.tier.value = SubscriptionTier.FREE
        model.createHousehold("Home")
        model.await { it.action.error == HouseholdError.FAMILY_PLAN_NEEDED }
    }

    @Test
    fun aPlanTheServerMissedIsLookedUpAndTheHouseholdCreated() {
        f.tier.value = SubscriptionTier.FAMILY
        coEvery { f.entitlements.confirmRefusedPlan() } answers {
            f.householdRemote.failure = null
            true
        }
        val model = viewModel()
        f.householdRemote.failure = refused("family_required")
        model.createHousehold("Home")
        model.await { it.action.isDone }
    }

    @Test
    fun joiningShowsTheHouseholdFirst() {
        f.tier.value = SubscriptionTier.FREE
        val model = viewModel()
        model.checkInvite("ABC234")
        val invite = model.await { it.action.invite != null && !it.action.isBusy }.action.invite
        assertThat(invite!!.householdName).isEqualTo("The Millers")
        assertThat(f.householdRemote.calls).doesNotContain("accept ABC234")
        model.joinHousehold("ABC234")
        model.awaitDone()
        model.await { it.household?.ownerId == OTHER }
    }

    @Test
    fun everyRefusalHasItsOwnWords() {
        val errors = listOf(
            "invalid_code", "expired", "full", "already_in_household", "owner_plan_inactive",
            "family_required", "invalid_name", "not_owner"
        ).map { HouseholdError.from(refused(it)) }
        assertThat(errors).containsNoDuplicates()
        assertThat(errors).doesNotContain(HouseholdError.FAILED)
        assertThat(errors.map { it.text }).containsNoDuplicates()
    }

    @Test
    fun edgeErrorsAreReadByTheirCode() {
        val expired = SupabaseEdgeApi.edgeFailure(410, """{"error":"expired","message":"x"}""")
        assertThat(HouseholdError.from(expired)).isEqualTo(HouseholdError.EXPIRED_CODE)
        val limited = SupabaseEdgeApi.edgeFailure(429, """{"error":"rate_limited"}""")
        assertThat(HouseholdError.from(limited)).isEqualTo(HouseholdError.RATE_LIMITED)
        val gateway = SupabaseEdgeApi.edgeFailure(502, "<html>Bad gateway</html>")
        assertThat(gateway.failure).isEqualTo(ApiFailure.SERVER)
        assertThat(gateway.code).isNull()
    }

    @Test
    fun signedOutIsItsOwnState() {
        auth.value = AuthState.Unauthenticated
        viewModel().await { it.account == HouseholdAccount.SIGNED_OUT }
    }

    @Test
    fun codesAreTypedFreely() {
        assertThat(HouseholdViewModel.cleanCode(" abc-234 9")).isEqualTo("ABC234")
        // Not in the server's alphabet, so never part of a code.
        assertThat(HouseholdViewModel.cleanCode("O0I1")).isEmpty()
    }

    @Test
    fun anInviteIsSharedWithTheSystemSheet() {
        val activity = Robolectric.buildActivity(Activity::class.java).setup().get()
        activity.shareInvite(household(ME).household.copy(inviteCode = "ABC234"))
        val chooser = shadowOf(activity).nextStartedActivity
        assertThat(chooser.action).isEqualTo(Intent.ACTION_CHOOSER)
        @Suppress("DEPRECATION")
        val message = chooser.getParcelableExtra<Intent>(Intent.EXTRA_INTENT)!!
        assertThat(message.action).isEqualTo(Intent.ACTION_SEND)
        assertThat(message.getStringExtra(Intent.EXTRA_TEXT)).contains("ABC234")
    }
}
