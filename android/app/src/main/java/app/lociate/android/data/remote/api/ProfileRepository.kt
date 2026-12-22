package app.lociate.android.data.remote.api

import app.lociate.android.data.local.dao.HouseholdDao
import app.lociate.android.data.local.entity.UserProfileEntity
import app.lociate.android.data.remote.SupabaseClientProvider
import app.lociate.android.data.repository.EntitlementRepository
import app.lociate.android.domain.model.SubscriptionTier
import io.github.jan.supabase.postgrest.from
import io.github.jan.supabase.postgrest.query.Columns
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.Flow
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import timber.log.Timber

@Serializable
data class ProfileDto(
    val id: String,
    @SerialName("display_name") val displayName: String? = null,
    @SerialName("subscription_tier") val subscriptionTier: String = "free"
) {
    /** An unknown tier must not unlock anything, and must not crash the tier gates. */
    val tier: SubscriptionTier
        get() = SubscriptionTier.entries.find { it.name.equals(subscriptionTier, ignoreCase = true) }
            ?: SubscriptionTier.FREE

    fun toEntity(authId: String): UserProfileEntity = UserProfileEntity(
        id = id,
        authId = authId,
        displayName = displayName.orEmpty(),
        subscriptionTier = tier.name
    )
}

/**
 * The signed-in user's `public.users` row, cached in Room.
 *
 * The tier gates and the account header read the cache, so both work offline. Its `id`
 * is the user id everything else is keyed on, which is not the auth id.
 */
@Singleton
class ProfileRepository @Inject constructor(
    private val supabaseProvider: SupabaseClientProvider,
    private val householdDao: HouseholdDao,
    private val householdRepository: HouseholdRepository,
    private val entitlements: EntitlementRepository
) {
    val profile: Flow<UserProfileEntity?> = householdDao.observeUserProfile()

    /** Best effort: on failure the cached profile stays and the next launch tries again. */
    suspend fun refresh(authId: String) {
        val cached = householdDao.getUserProfile()
        // Never show one account's name and tier to another while the request runs.
        if (cached != null && cached.authId != authId) clear()

        try {
            val dto = supabaseProvider.client.from("users")
                .select(Columns.list("id", "display_name", "subscription_tier")) {
                    filter { eq("auth_id", authId) }
                }
                .decodeSingleOrNull<ProfileDto>() ?: return
            val tier = entitlements.acceptServerTier(authId, dto.tier)
            householdDao.insertUserProfile(
                dto.toEntity(authId).copy(
                    subscriptionTier = tier.name,
                    fcmToken = cached?.takeIf { it.id == dto.id }?.fcmToken
                )
            )
            householdRepository.refresh(dto.id)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            Timber.w("Profile refresh failed (${e.javaClass.simpleName})")
        }
    }

    suspend fun clear() {
        householdDao.clearUserProfile()
        householdRepository.clear()
    }
}
