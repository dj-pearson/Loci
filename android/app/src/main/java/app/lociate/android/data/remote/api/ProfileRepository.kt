package app.lociate.android.data.remote.api

import app.lociate.android.data.local.dao.HouseholdDao
import app.lociate.android.data.local.entity.UserProfileEntity
import app.lociate.android.data.repository.EntitlementRepository
import java.util.TimeZone
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.flow.Flow
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import timber.log.Timber

/**
 * The signed-in user's `public.users` row, cached in Room.
 *
 * The tier gates and the account header read the cache, so both work offline. Its `id`
 * is the user id everything else is keyed on, which is not the auth id.
 */
@Singleton
class ProfileRepository @Inject constructor(
    private val remote: ProfileRemote,
    private val householdDao: HouseholdDao,
    private val householdRepository: HouseholdRepository,
    private val entitlements: EntitlementRepository
) {
    val profile: Flow<UserProfileEntity?> = householdDao.observeUserProfile()

    /**
     * `public.users.id` of the account, or null when the server has no profile for it.
     *
     * @throws ApiException when it is not known here and could not be asked for.
     */
    suspend fun userIdOf(authId: String): String? =
        householdDao.getUserProfile()?.takeIf { it.authId == authId }?.id
            ?: remote.fetch(authId)?.id

    /** Best effort: on failure the cached profile stays and the next launch tries again. */
    suspend fun refresh(authId: String) {
        val cached = householdDao.getUserProfile()
        // Never show one account's name and tier to another while the request runs.
        if (cached != null && cached.authId != authId) clear()

        try {
            val dto = remote.fetch(authId) ?: return
            val tier = entitlements.acceptServerTier(authId, dto.tier)
            householdDao.insertUserProfile(
                dto.toEntity(authId).copy(subscriptionTier = tier.name)
            )
            updateTimezone(authId, dto.timezone)
            householdRepository.refresh(dto.id)
        } catch (e: ApiException) {
            Timber.w("Profile refresh failed: ${e.message}")
        }
    }

    /**
     * US-239: the name the household sees. The server copies it to the member list and to
     * the notes this user shared.
     *
     * @throws ApiException and keeps the old name when the server did not take it.
     */
    suspend fun updateDisplayName(name: String) {
        val current = householdDao.getUserProfile() ?: throw ApiException(ApiFailure.SESSION_ENDED)
        val authId = current.authId ?: throw ApiException(ApiFailure.SESSION_ENDED)
        remote.update(authId, buildJsonObject { put("display_name", name) })
        householdDao.setDisplayName(current.id, name)
    }

    /** US-245: the weekly summary. Shows at once, and goes back when the server says no. */
    suspend fun setDigestEnabled(isEnabled: Boolean) {
        val current = householdDao.getUserProfile() ?: throw ApiException(ApiFailure.SESSION_ENDED)
        val authId = current.authId ?: throw ApiException(ApiFailure.SESSION_ENDED)
        householdDao.setDigestEnabled(current.id, isEnabled)
        try {
            remote.update(authId, buildJsonObject { put("digest_enabled", isEnabled) })
        } catch (e: ApiException) {
            householdDao.setDigestEnabled(current.id, current.digestEnabled)
            throw e
        }
    }

    /** The summary goes out on Sunday morning where the user is. */
    private suspend fun updateTimezone(authId: String, known: String?) {
        val here = TimeZone.getDefault().id
        if (here == known) return
        try {
            remote.update(authId, buildJsonObject { put("timezone", JsonPrimitive(here)) })
        } catch (e: ApiException) {
            // Android also knows a few names the server does not, such as "GMT+02:00".
            Timber.w("Time zone not stored: ${e.message}")
        }
    }

    suspend fun clear() {
        // First: it needs to know whose phone this was.
        householdRepository.clear()
        householdDao.clearUserProfile()
    }
}
