package app.lociate.android.ui.screen.household

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import app.lociate.android.data.local.entity.HouseholdEntity
import app.lociate.android.data.local.entity.HouseholdMemberEntity
import app.lociate.android.data.remote.api.ApiException
import app.lociate.android.data.remote.api.AuthRepository
import app.lociate.android.data.remote.api.AuthState
import app.lociate.android.data.remote.api.HouseholdError
import app.lociate.android.data.remote.api.HouseholdRepository
import app.lociate.android.data.remote.api.InvitePreview
import app.lociate.android.data.remote.api.ProfileRepository
import app.lociate.android.data.repository.EntitlementRepository
import app.lociate.android.domain.model.SubscriptionTier
import app.lociate.android.util.AppConstants
import app.lociate.android.util.InputSanitizer
import dagger.hilt.android.lifecycle.HiltViewModel
import javax.inject.Inject
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

/** Who the screens are talking to. */
enum class HouseholdAccount { LOADING, SIGNED_OUT, SIGNED_IN }

data class HouseholdUiState(
    val account: HouseholdAccount = HouseholdAccount.LOADING,
    val tier: SubscriptionTier = SubscriptionTier.FREE,
    /** `public.users.id`, which `ownerId` and `userId` are compared with. */
    val currentUserId: String? = null,
    val household: HouseholdEntity? = null,
    val members: List<HouseholdMemberEntity> = emptyList(),
    val action: HouseholdAction = HouseholdAction()
) {
    /** US-327: only the household itself says who owns it. */
    val isOwner: Boolean
        get() = household != null && household.ownerId.equals(currentUserId, ignoreCase = true)

    fun isMe(member: HouseholdMemberEntity) = member.userId.equals(currentUserId, ignoreCase = true)

    val canInvite: Boolean get() = isOwner && members.size < SubscriptionTier.FAMILY.maxHouseholdMembers
}

/** The request the user is waiting for, and what came of the last one. */
data class HouseholdAction(
    val isBusy: Boolean = false,
    val error: HouseholdError? = null,
    /** What the entered code leads to, for the user to confirm. */
    val invite: InvitePreview? = null,
    /** The screen has done what it was opened for. */
    val isDone: Boolean = false
)

@HiltViewModel
class HouseholdViewModel @Inject constructor(
    private val households: HouseholdRepository,
    private val profiles: ProfileRepository,
    private val entitlements: EntitlementRepository,
    authRepository: AuthRepository
) : ViewModel() {

    private val action = MutableStateFlow(HouseholdAction())

    private val membership = combine(households.household, households.members, ::Pair)

    val uiState: StateFlow<HouseholdUiState> = combine(
        authRepository.authState,
        profiles.profile,
        entitlements.tier,
        membership,
        action
    ) { auth, profile, tier, (household, members), action ->
        HouseholdUiState(
            account = when (auth) {
                AuthState.Loading -> HouseholdAccount.LOADING
                AuthState.Unauthenticated -> HouseholdAccount.SIGNED_OUT
                is AuthState.Authenticated -> HouseholdAccount.SIGNED_IN
            },
            tier = tier,
            currentUserId = profile?.id,
            household = household,
            members = members,
            action = action
        )
    }.stateIn(viewModelScope, SharingStarted.Eagerly, HouseholdUiState())

    /** Someone may have joined or left since. Offline the cached list stays, silently. */
    fun refresh() {
        viewModelScope.launch {
            val userId = profiles.profile.first()?.id ?: return@launch
            try {
                households.refresh(userId)
            } catch (e: ApiException) {
                if (HouseholdError.from(e) != HouseholdError.OFFLINE) showError(e)
            }
        }
    }

    fun createHousehold(name: String) = act {
        val cleaned = InputSanitizer.sanitize(name, MAX_NAME_LENGTH).trim()
        try {
            households.create(cleaned)
        } catch (e: ApiException) {
            val isPlanUnknown = HouseholdError.from(e) == HouseholdError.FAMILY_PLAN_NEEDED &&
                entitlements.tier.value.hasFamilySharing
            if (!isPlanUnknown || !entitlements.confirmRefusedPlan()) throw e
            households.create(cleaned)
        }
        done()
    }

    /** Looks the code up first, so nobody joins the wrong family over a typo. */
    fun checkInvite(code: String) = act {
        val invite = households.previewInvite(code)
        action.update { it.copy(invite = invite) }
    }

    fun forgetInvite() = action.update { it.copy(invite = null, error = null) }

    fun joinHousehold(code: String) = act {
        households.join(code)
        done()
    }

    fun createInvite() = act {
        uiState.value.household?.let { households.createInvite(it.id) }
    }

    fun removeMember(member: HouseholdMemberEntity) = act { households.removeMember(member) }

    fun leaveHousehold() = withHousehold { household, userId ->
        households.leave(household.id, userId)
        done()
    }

    fun deleteHousehold() = withHousehold { household, userId ->
        households.delete(household.id, userId)
        done()
    }

    private fun done() = action.update { it.copy(isDone = true) }

    private fun withHousehold(block: suspend (HouseholdEntity, String) -> Unit) = act {
        val state = uiState.value
        block(state.household ?: return@act, state.currentUserId ?: return@act)
    }

    private fun act(block: suspend () -> Unit) {
        if (action.value.isBusy) return
        action.update { it.copy(isBusy = true, error = null) }
        viewModelScope.launch {
            try {
                block()
            } catch (e: ApiException) {
                showError(e)
            } finally {
                action.update { it.copy(isBusy = false) }
            }
        }
    }

    private fun showError(e: ApiException) {
        val error = HouseholdError.from(e).let {
            // The purchase is real; the server just has not been told about it.
            if (it == HouseholdError.FAMILY_PLAN_NEEDED && entitlements.tier.value.hasFamilySharing) {
                HouseholdError.PLAN_PENDING
            } else {
                it
            }
        }
        action.update { it.copy(error = error) }
    }

    companion object {
        const val MAX_NAME_LENGTH = 50

        /** Without the letters and digits that look alike, which is what the server uses. */
        private const val CODE_ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"

        fun cleanCode(input: String): String = input.uppercase()
            .filter { it in CODE_ALPHABET }
            .take(AppConstants.INVITE_CODE_LENGTH)
    }
}
