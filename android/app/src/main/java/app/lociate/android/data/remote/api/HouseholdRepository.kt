package app.lociate.android.data.remote.api

import app.lociate.android.data.local.dao.HouseholdDao
import app.lociate.android.data.local.entity.HouseholdEntity
import app.lociate.android.data.local.entity.HouseholdMemberEntity
import app.lociate.android.data.repository.LocalNoteRemover
import app.lociate.android.service.SyncScheduler
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.flatMapLatest
import kotlinx.coroutines.flow.flowOf
import timber.log.Timber

/** What stopped a household action, for the screens to put into words. */
enum class HouseholdError {
    INVALID_CODE,
    EXPIRED_CODE,
    HOUSEHOLD_FULL,
    ALREADY_IN_HOUSEHOLD,

    /** The household's owner no longer has the Family plan. */
    OWNER_PLAN_INACTIVE,
    FAMILY_PLAN_NEEDED,

    /** Bought here, but the server has not heard from Google yet. */
    PLAN_PENDING,
    INVALID_NAME,
    NOT_OWNER,
    OFFLINE,
    SESSION_ENDED,
    RATE_LIMITED,

    /** The server left everything as it was, or did not say why. */
    FAILED;

    companion object {
        /** From the codes and hints in docs/API_CONTRACT.md. */
        fun from(e: ApiException): HouseholdError = when (e.code) {
            "invalid_code" -> INVALID_CODE
            "expired" -> EXPIRED_CODE
            "full" -> HOUSEHOLD_FULL
            "already_in_household" -> ALREADY_IN_HOUSEHOLD
            "owner_plan_inactive" -> OWNER_PLAN_INACTIVE
            "family_required" -> FAMILY_PLAN_NEEDED
            "invalid_name" -> INVALID_NAME
            "not_owner", "household_not_found" -> NOT_OWNER
            else -> when (e.failure) {
                ApiFailure.OFFLINE -> OFFLINE
                ApiFailure.SESSION_ENDED -> SESSION_ENDED
                ApiFailure.RATE_LIMITED -> RATE_LIMITED
                else -> FAILED
            }
        }
    }
}

/**
 * The household the signed-in user belongs to, cached so sharing works offline (US-321).
 *
 * The server decides who is a member and what a code is worth. Nothing here changes the
 * cache before it has agreed (US-326).
 */
@OptIn(ExperimentalCoroutinesApi::class)
@Singleton
class HouseholdRepository @Inject constructor(
    private val remote: HouseholdRemote,
    private val householdDao: HouseholdDao,
    private val remover: LocalNoteRemover,
    private val syncScheduler: SyncScheduler
) {
    val household: Flow<HouseholdEntity?> = householdDao.observeHousehold()

    val members: Flow<List<HouseholdMemberEntity>> = household.flatMapLatest {
        if (it == null) flowOf(emptyList()) else householdDao.observeMembers(it.id)
    }

    /**
     * Reads the membership from the server and removes what it no longer allows the user to
     * see (US-234).
     *
     * @param userId `public.users.id`, not the auth id.
     * @return the household's id, or null when the user is in none.
     * @throws ApiException when there was no answer. The cached household then stays.
     */
    suspend fun refresh(userId: String): String? {
        val current = remote.current(userId)
        householdDao.replaceHousehold(current?.household, current?.members.orEmpty())
        remover.applyMembership(userId, current?.household?.id)
        return current?.household?.id
    }

    /** @throws ApiException with a hint of `create_household` as its code. */
    suspend fun create(name: String) {
        remote.create(name)
        onMembershipChanged()
    }

    suspend fun previewInvite(code: String): InvitePreview = remote.previewInvite(code)

    suspend fun join(code: String) {
        remote.acceptInvite(code)
        onMembershipChanged()
    }

    suspend fun createInvite(householdId: String) {
        val invite = remote.createInvite(householdId)
        householdDao.setInvite(householdId, invite.code, invite.expiresAt)
    }

    /** Leaves the household. What others shared goes from this phone at once. */
    suspend fun leave(householdId: String, userId: String) {
        if (!remote.removeMember(householdId, userId)) throw ApiException(ApiFailure.REFUSED)
        onLeft(userId)
    }

    /** The owner takes someone else out. */
    suspend fun removeMember(member: HouseholdMemberEntity) {
        if (!remote.removeMember(member.householdId, member.userId)) {
            throw ApiException(ApiFailure.REFUSED)
        }
        onMembershipChanged()
    }

    /** The owner ends the household for everybody. */
    suspend fun delete(householdId: String, userId: String) {
        if (!remote.delete(householdId)) throw ApiException(ApiFailure.REFUSED)
        onLeft(userId)
    }

    private suspend fun onLeft(userId: String) {
        householdDao.replaceHousehold(null)
        remover.applyMembership(userId, householdId = null)
        syncScheduler.requestSync()
    }

    /** The change itself is done, so a failure here only delays what the screen shows. */
    private suspend fun onMembershipChanged() {
        try {
            householdDao.getUserProfile()?.let { refresh(it.id) }
        } catch (e: ApiException) {
            Timber.w("Household not re-read: ${e.message}")
        }
        syncScheduler.requestSync()
    }

    /** Signing out. The user's own notes stay, other people's do not. */
    suspend fun clear() {
        householdDao.getUserProfile()?.let { remover.removeSharedByOthers(it.id) }
        householdDao.replaceHousehold(null)
    }
}
