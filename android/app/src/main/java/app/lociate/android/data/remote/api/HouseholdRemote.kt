package app.lociate.android.data.remote.api

import app.lociate.android.data.local.entity.HouseholdEntity
import app.lociate.android.data.local.entity.HouseholdMemberEntity
import app.lociate.android.data.remote.SupabaseClientProvider
import app.lociate.android.data.remote.dto.LocusRow
import io.github.jan.supabase.postgrest.from
import io.github.jan.supabase.postgrest.postgrest
import io.github.jan.supabase.postgrest.query.Columns
import io.github.jan.supabase.postgrest.query.filter.PostgrestFilterBuilder
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put

/** A household and everyone in it. */
data class HouseholdSnapshot(
    val household: HouseholdEntity,
    val members: List<HouseholdMemberEntity>
)

data class InvitePreview(val householdName: String, val memberCount: Int)
data class Invite(val code: String, val expiresAt: Long)

/** The server side of households. Everything throws [ApiException]. */
interface HouseholdRemote {
    /** @param userId `public.users.id`. Null when they are in no household. */
    suspend fun current(userId: String): HouseholdSnapshot?
    suspend fun create(name: String)
    suspend fun previewInvite(code: String): InvitePreview
    suspend fun acceptInvite(code: String)
    suspend fun createInvite(householdId: String): Invite

    /** @return false when the server removed nothing, which it does not report as an error. */
    suspend fun removeMember(householdId: String, userId: String): Boolean
    suspend fun delete(householdId: String): Boolean
}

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
        inviteExpiresAt = inviteExpiresAt?.let(LocusRow::millis) ?: 0L,
        createdAt = LocusRow.millis(createdAt)
    )
}

@Serializable
internal data class HouseholdMemberRow(
    val id: String,
    @SerialName("household_id") val householdId: String,
    @SerialName("user_id") val userId: String,
    @SerialName("display_name") val displayName: String,
    val role: String
) {
    fun toEntity() = HouseholdMemberEntity(id, householdId, userId, displayName, role.uppercase())
}

@Singleton
class SupabaseHouseholdRemote @Inject constructor(
    private val supabaseProvider: SupabaseClientProvider,
    private val edgeApi: EdgeApi
) : HouseholdRemote {

    @Serializable
    private data class MembershipRow(@SerialName("household_id") val householdId: String)

    @Serializable
    private data class IdRow(@SerialName("id") val id: String)

    override suspend fun current(userId: String): HouseholdSnapshot? = apiCall {
        val client = supabaseProvider.client
        val householdId = client.from("household_members")
            .select(Columns.list("household_id")) { filter { eq("user_id", userId) } }
            .decodeList<MembershipRow>()
            .firstOrNull()
            ?.householdId
            ?: return@apiCall null

        val household = client.from("households")
            .select(
                Columns.list(
                    "id", "name", "owner_id", "invite_code", "invite_expires_at", "created_at"
                )
            ) { filter { eq("id", householdId) } }
            .decodeSingleOrNull<HouseholdRow>()
            // Deleted between the two requests.
            ?: return@apiCall null
        val members = client.from("household_members")
            .select(Columns.list("id", "household_id", "user_id", "display_name", "role")) {
                filter { eq("household_id", householdId) }
            }
            .decodeList<HouseholdMemberRow>()
        HouseholdSnapshot(household.toEntity(), members.map { it.toEntity() })
    }

    override suspend fun create(name: String) {
        apiCall {
            supabaseProvider.client.postgrest.rpc(
                "create_household",
                buildJsonObject { put("p_name", name) }
            )
        }
    }

    override suspend fun previewInvite(code: String): InvitePreview {
        val answer = edgeApi.post("api/household/invite/validate", mapOf("code" to code))
        return InvitePreview(
            householdName = answer.text("householdName"),
            memberCount = answer.value("memberCount").intOrNull ?: throw unreadable()
        )
    }

    override suspend fun acceptInvite(code: String) {
        edgeApi.post("api/household/invite/accept", mapOf("code" to code))
    }

    override suspend fun createInvite(householdId: String): Invite {
        val answer = edgeApi.post(
            "api/household/invite/generate",
            mapOf("householdId" to householdId)
        )
        return Invite(answer.text("code"), LocusRow.millis(answer.text("expiresAt")))
    }

    override suspend fun removeMember(householdId: String, userId: String): Boolean =
        deleteFrom("household_members") {
            eq("household_id", householdId)
            eq("user_id", userId)
        }

    override suspend fun delete(householdId: String): Boolean =
        deleteFrom("households") { eq("id", householdId) }

    private suspend fun deleteFrom(
        table: String,
        rows: PostgrestFilterBuilder.() -> Unit
    ): Boolean = apiCall {
        supabaseProvider.client.from(table)
            .delete {
                select(Columns.list("id"))
                filter { rows() }
            }
            .decodeList<IdRow>()
            .isNotEmpty()
    }

    private fun JsonObject.value(key: String): JsonPrimitive =
        get(key)?.jsonPrimitive ?: throw unreadable()

    private fun JsonObject.text(key: String): String =
        value(key).takeIf { it.isString }?.content ?: throw unreadable()

    private fun unreadable() = ApiException(ApiFailure.SERVER)
}
