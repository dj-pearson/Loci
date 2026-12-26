package app.lociate.android.data.local

import androidx.room.migration.Migration
import androidx.sqlite.db.SupportSQLiteDatabase

/**
 * Room migrations (US-216).
 *
 * `fallbackToDestructiveMigration` is deliberately never used: an offline-first app
 * holds voice notes that may not have synced yet, and dropping the database would
 * destroy them irrecoverably.
 */
object LociateDatabaseMigrations {

    /** Adds the security audit log table. */
    val MIGRATION_1_2 = object : Migration(1, 2) {
        override fun migrate(db: SupportSQLiteDatabase) {
            db.execSQL(
                """
                CREATE TABLE IF NOT EXISTS `audit_log` (
                    `id` TEXT NOT NULL,
                    `eventType` TEXT NOT NULL,
                    `emailHash` TEXT NOT NULL,
                    `deviceInfo` TEXT NOT NULL,
                    `appVersion` TEXT NOT NULL,
                    `timestamp` INTEGER NOT NULL,
                    PRIMARY KEY(`id`)
                )
                """.trimIndent()
            )
            db.execSQL(
                "CREATE INDEX IF NOT EXISTS `index_audit_log_timestamp` ON `audit_log` (`timestamp`)"
            )
        }
    }

    /**
     * Adds what two-way sync needs on `loci` (US-316).
     *
     * `needs_sync` is derived from the old `sync_status` so a note that had not been
     * uploaded before the upgrade is still queued after it. The owner stays null until
     * the first sync resolves the account's profile id.
     */
    val MIGRATION_2_3 = object : Migration(2, 3) {
        override fun migrate(db: SupportSQLiteDatabase) {
            db.execSQL("ALTER TABLE `loci` ADD COLUMN `owner_user_id` TEXT")
            db.execSQL("ALTER TABLE `loci` ADD COLUMN `deleted_at` INTEGER")
            db.execSQL("ALTER TABLE `loci` ADD COLUMN `server_updated_at` INTEGER")
            db.execSQL("ALTER TABLE `loci` ADD COLUMN `remote_audio_path` TEXT")
            db.execSQL("ALTER TABLE `loci` ADD COLUMN `needs_sync` INTEGER NOT NULL DEFAULT 1")
            db.execSQL("UPDATE `loci` SET `needs_sync` = 0 WHERE `sync_status` = 'SYNCED'")
            listOf("owner_user_id", "deleted_at", "needs_sync").forEach { column ->
                db.execSQL(
                    "CREATE INDEX IF NOT EXISTS `index_loci_$column` ON `loci` (`$column`)"
                )
            }
        }
    }

    /** Adds the weekly summary setting to the cached profile (US-245). */
    val MIGRATION_3_4 = object : Migration(3, 4) {
        override fun migrate(db: SupportSQLiteDatabase) {
            db.execSQL(
                "ALTER TABLE `user_profile` ADD COLUMN `digest_enabled` INTEGER NOT NULL DEFAULT 1"
            )
        }
    }

    /**
     * Tells received notes from those an earlier account recorded here, and marks recordings
     * that were replaced elsewhere.
     *
     * A received note is never queued, so one with a change waiting was recorded here.
     */
    val MIGRATION_4_5 = object : Migration(4, 5) {
        override fun migrate(db: SupportSQLiteDatabase) {
            db.execSQL(
                "ALTER TABLE `loci` ADD COLUMN `is_from_household` INTEGER NOT NULL DEFAULT 0"
            )
            db.execSQL(
                "ALTER TABLE `loci` ADD COLUMN `is_audio_stale` INTEGER NOT NULL DEFAULT 0"
            )
            db.execSQL(
                """
                UPDATE `loci` SET `is_from_household` = 1
                WHERE `is_shared` = 1 AND `server_updated_at` IS NOT NULL AND `needs_sync` = 0
                AND `owner_user_id` != (SELECT `id` FROM `user_profile` LIMIT 1)
                """.trimIndent()
            )
        }
    }

    val ALL: Array<Migration> =
        arrayOf(MIGRATION_1_2, MIGRATION_2_3, MIGRATION_3_4, MIGRATION_4_5)
}
