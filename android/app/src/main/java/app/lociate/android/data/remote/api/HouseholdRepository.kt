package app.lociate.android.data.remote.api

import app.lociate.android.data.local.dao.HouseholdDao
import app.lociate.android.data.local.entity.HouseholdEntity
import app.lociate.android.data.remote.SupabaseClientProvider
import io.github.jan.supabase.postgrest.from
import io.github.jan.supabase.postgrest.query.Columns
import java.time.OffsetDateTime
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.Flow
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import timber.log.Timber

@Serializable
private data class MembershipRow(@SerialName("household_id") val householdId: String)

@Serializable
internal data class HouseholdRow(
    val id: String,
    val name: String,
    @SerialName("owner_id") val ownerId: String,
    @SerialName("invite_code") val inviteCode: String? = null,
    @SerialName("invite_expires_at") val inviteExpiresAt: String? = null,
    @SerialName("created_at") val createdAt: String
) {
    /** The cache has no null for "no invite", so that is an empty code that has expired. */
    fun toEntity() = HouseholdEntity(
        id = id,
        name = name,
        ownerId = ownerId,
        inviteCode = inviteCode.orEmpty(),
        inviteExpiresAt = inviteExpiresAt?.let(::epochMillis) ?: 0L,
        createdAt = epochMillis(createdAt)
    )

    private fun epochMillis(timestamp: String): Long =
        OffsetDateTime.parse(timestamp).toInstant().toEpochMilli()
}

/** The household the signed-in user belongs to, cached so sharing works offline (US-321). */
@Singleton
class HouseholdRepository @Inject constructor(
    private val supabaseProvider: SupabaseClientProvider,
    private val householdDao: HouseholdDao
) {
    val household: Flow<HouseholdEntity?> = householdDao.observeHousehold()

    /**
     * @param userId `public.users.id`, not the auth id. On failure the cached household
     *   stays; only an answer without a membership clears it.
     */
    suspend fun refresh(userId: String) {
        try {
            val postgrest = supabaseProvider.client
            val membership = postgrest.from("household_members")
                .select(Columns.list("household_id")) { filter { eq("user_id", userId) } }
                .decodeList<MembershipRow>()
                .firstOrNull()
            if (membership == null) {
                householdDao.clearHouseholds()
                return
            }
            val columns = Columns.list(
                "id", "name", "owner_id", "invite_code", "invite_expires_at", "created_at"
            )
            postgrest.from("households")
                .select(columns) { filter { eq("id", membership.householdId) } }
                .decodeSingleOrNull<HouseholdRow>()
                ?.let { householdDao.replaceHousehold(it.toEntity()) }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            Timber.w("Household refresh failed (${e.javaClass.simpleName})")
        }
    }

    suspend fun clear() = householdDao.clearHouseholds()
}
