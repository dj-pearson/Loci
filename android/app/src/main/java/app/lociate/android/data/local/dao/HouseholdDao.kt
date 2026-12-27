package app.lociate.android.data.local.dao

import androidx.room.Dao
import androidx.room.Insert
import androidx.room.OnConflictStrategy
import androidx.room.Query
import androidx.room.Transaction
import app.lociate.android.data.local.entity.HouseholdEntity
import app.lociate.android.data.local.entity.HouseholdMemberEntity
import app.lociate.android.data.local.entity.UserProfileEntity
import kotlinx.coroutines.flow.Flow

@Dao
interface HouseholdDao {

    @Query("SELECT * FROM households LIMIT 1")
    fun observeHousehold(): Flow<HouseholdEntity?>

    @Query("SELECT * FROM household_members WHERE household_id = :householdId ORDER BY role DESC, display_name")
    fun observeMembers(householdId: String): Flow<List<HouseholdMemberEntity>>

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun insertHousehold(household: HouseholdEntity)

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun insertMembers(members: List<HouseholdMemberEntity>)

    @Query("DELETE FROM households")
    suspend fun clearHouseholds()

    @Query("DELETE FROM household_members")
    suspend fun clearMembers()

    /** A user belongs to one household at a time. Null: to none. */
    @Transaction
    suspend fun replaceHousehold(
        household: HouseholdEntity?,
        members: List<HouseholdMemberEntity> = emptyList()
    ) {
        clearHouseholds()
        clearMembers()
        if (household != null) insertHousehold(household)
        insertMembers(members)
    }

    @Query("UPDATE households SET invite_code = :code, invite_expires_at = :expiresAt WHERE id = :id")
    suspend fun setInvite(id: String, code: String, expiresAt: Long)

    // User Profile
    @Query("SELECT * FROM user_profile LIMIT 1")
    fun observeUserProfile(): Flow<UserProfileEntity?>

    @Query("SELECT * FROM user_profile LIMIT 1")
    suspend fun getUserProfile(): UserProfileEntity?

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun insertUserProfile(profile: UserProfileEntity)

    @Query("UPDATE user_profile SET subscription_tier = :tier WHERE id = :id")
    suspend fun updateSubscriptionTier(id: String, tier: String)

    @Query("DELETE FROM user_profile")
    suspend fun clearUserProfile()

    @Query("UPDATE user_profile SET display_name = :name WHERE id = :id")
    suspend fun setDisplayName(id: String, name: String)

    @Query("UPDATE user_profile SET digest_enabled = :isEnabled WHERE id = :id")
    suspend fun setDigestEnabled(id: String, isEnabled: Boolean)
}
