package app.lociate.android.service

import app.lociate.android.data.local.entity.LocusEntity
import app.lociate.android.domain.model.SubscriptionTier
import kotlinx.serialization.Serializable

/** Which of the user's own notes may leave this phone. The same rules as iOS. */
enum class SyncScope {
    /**
     * Free, in no household: nothing syncs, but a note the server still holds from a paid
     * period is deleted there when the user deletes it here.
     */
    DELETIONS,

    /** Free, in someone's Family household: shared notes sync, private ones do not. */
    SHARED,

    /** Premium and Family. */
    EVERYTHING;

    fun covers(note: LocusEntity): Boolean = when (this) {
        DELETIONS -> note.deletedAt != null
        // A note that is no longer shared still goes up once, or nobody else would know.
        SHARED -> note.isShared || note.deletedAt != null || note.serverUpdatedAt != null
        EVERYTHING -> true
    }

    companion object {
        fun of(tier: SubscriptionTier, isInHousehold: Boolean) = when {
            tier.hasCloudSync -> EVERYTHING
            isInHousehold -> SHARED
            else -> DELETIONS
        }
    }
}

/** Why the last pass did not finish everything. */
@Serializable
enum class SyncProblem {
    OFFLINE,
    SESSION_ENDED,

    /** The free plan's limit on the server. */
    TIER_LIMIT,

    /** Paid for here, but the server has not heard from Google yet. */
    PLAN_PENDING,
    SERVER
}

/**
 * What sync has to remember between passes. It belongs to one account; another one starts
 * over, because its notes may never have been on this phone.
 */
@Serializable
data class SyncState(
    val userId: String,
    /** Largest server `updated_at` seen for the user's own notes, less the overlap. */
    val ownCursor: String? = null,
    /** The same for the shared notes of each household. */
    val sharedCursors: Map<String, String> = emptyMap(),
    /** Notes refused at the free limit, with the version that was refused. */
    val limited: Map<String, Long> = emptyMap(),
    /** Recordings of deleted notes, still to be removed from storage. */
    val audioToRemove: Set<String> = emptySet(),
    val sharesToAnnounce: Set<String> = emptySet(),
    /** `<note>/<household>` of shares already announced. */
    val announcedShares: Set<String> = emptySet(),
    val lastSyncedAt: Long? = null
)
