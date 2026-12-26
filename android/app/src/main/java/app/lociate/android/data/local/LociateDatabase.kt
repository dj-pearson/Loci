package app.lociate.android.data.local

import androidx.room.Database
import androidx.room.RoomDatabase
import app.lociate.android.data.local.dao.AuditLogDao
import app.lociate.android.data.local.dao.HouseholdDao
import app.lociate.android.data.local.dao.LocusDao
import app.lociate.android.data.local.entity.AuditLogEntity
import app.lociate.android.data.local.entity.HouseholdEntity
import app.lociate.android.data.local.entity.HouseholdMemberEntity
import app.lociate.android.data.local.entity.LocusEntity
import app.lociate.android.data.local.entity.UserProfileEntity

@Database(
    entities = [
        LocusEntity::class,
        HouseholdEntity::class,
        HouseholdMemberEntity::class,
        UserProfileEntity::class,
        // US-216: security audit log, matching the iOS AuditLogEntry model.
        AuditLogEntity::class
    ],
    // 2 added audit_log, 3 the sync columns on loci, 4 digest_enabled, 5 is_from_household
    // and is_audio_stale. A destructive fallback
    // would wipe unsynced voice notes, so every bump needs a migration in
    // LociateDatabaseMigrations and its exported JSON committed under app/schemas.
    version = 5,
    exportSchema = true
)
abstract class LociateDatabase : RoomDatabase() {
    abstract fun locusDao(): LocusDao
    abstract fun householdDao(): HouseholdDao
    abstract fun auditLogDao(): AuditLogDao
}
