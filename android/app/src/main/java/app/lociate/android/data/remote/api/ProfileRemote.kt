package app.lociate.android.data.remote.api

import app.lociate.android.data.local.entity.UserProfileEntity
import app.lociate.android.data.remote.SupabaseClientProvider
import app.lociate.android.domain.model.SubscriptionTier
import io.github.jan.supabase.postgrest.from
import io.github.jan.supabase.postgrest.query.Columns
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonObject

@Serializable
data class ProfileDto(
    val id: String,
    @SerialName("display_name") val displayName: String? = null,
    @SerialName("subscription_tier") val subscriptionTier: String = "free",
    @SerialName("digest_enabled") val digestEnabled: Boolean = true,
    val timezone: String? = null
) {
    /** An unknown tier must not unlock anything, and must not crash the tier gates. */
    val tier: SubscriptionTier
        get() = SubscriptionTier.entries.find { it.name.equals(subscriptionTier, ignoreCase = true) }
            ?: SubscriptionTier.FREE

    fun toEntity(authId: String): UserProfileEntity = UserProfileEntity(
        id = id,
        authId = authId,
        displayName = displayName.orEmpty(),
        subscriptionTier = tier.name,
        digestEnabled = digestEnabled
    )
}

/** The signed-in user's row in `public.users`. Everything throws [ApiException]. */
interface ProfileRemote {
    /** Null when there is no row, or none this session may see. */
    suspend fun fetch(authId: String): ProfileDto?

    /** @param values column names and what to write to them. */
    suspend fun update(authId: String, values: JsonObject)
}

@Singleton
class SupabaseProfileRemote @Inject constructor(
    private val supabaseProvider: SupabaseClientProvider
) : ProfileRemote {

    @Serializable
    private data class IdRow(@SerialName("id") val id: String)

    override suspend fun fetch(authId: String): ProfileDto? = apiCall {
        supabaseProvider.client.from("users")
            .select(
                Columns.list(
                    "id", "display_name", "subscription_tier", "digest_enabled", "timezone"
                )
            ) { filter { eq("auth_id", authId) } }
            .decodeSingleOrNull<ProfileDto>()
    }

    override suspend fun update(authId: String, values: JsonObject) {
        val changed = apiCall {
            supabaseProvider.client.from("users")
                .update(values) {
                    select(Columns.list("id"))
                    filter { eq("auth_id", authId) }
                }
                .decodeList<IdRow>()
        }
        // Row level security hides the row from a request without a session, so nothing is
        // changed and nothing is reported.
        if (changed.isEmpty()) throw ApiException(ApiFailure.SESSION_ENDED)
    }
}
