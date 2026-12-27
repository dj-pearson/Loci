package app.lociate.android

import android.content.Context
import androidx.room.Room
import androidx.room.testing.MigrationTestHelper
import androidx.sqlite.db.SupportSQLiteDatabase
import androidx.sqlite.db.framework.FrameworkSQLiteOpenHelperFactory
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import app.lociate.android.data.local.LociateDatabase
import app.lociate.android.data.local.LociateDatabaseMigrations
import app.lociate.android.data.local.entity.LocusEntity
import com.google.common.truth.Truth.assertThat
import java.io.IOException
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.annotation.Config

/**
 * US-208/US-216/US-316: proves every migration keeps existing rows and ends at exactly
 * the schema Room expects. `fallbackToDestructiveMigration()` used to drop every table on
 * a schema change, which destroys voice notes that had not synced yet.
 *
 * Runs on the JVM: Robolectric's native SQLite reads the exported JSON in app/schemas,
 * so CI covers it without an emulator.
 */
@RunWith(AndroidJUnit4::class)
@Config(application = android.app.Application::class)
class LociateDatabaseMigrationTest {

    private val databaseName = "migration-test.db"

    @get:Rule
    val helper = MigrationTestHelper(
        InstrumentationRegistry.getInstrumentation(),
        LociateDatabase::class.java,
        emptyList(),
        FrameworkSQLiteOpenHelperFactory()
    )

    @Test
    @Throws(IOException::class)
    fun migrate1To2_preservesExistingLoci() {
        // A version-1 database holding one unsynced recording — exactly the row a
        // destructive migration would have thrown away.
        helper.createDatabase(databaseName, 1).use { db ->
            db.execSQL(
                """
                INSERT INTO loci (
                    id, latitude, longitude, location_name, audio_file_path,
                    transcription, category, is_shared, created_by_name, household_id,
                    created_at, updated_at, is_archived, sync_status
                ) VALUES (
                    'locus-1', 40.7608, -111.8910, 'Home', '/data/audio/locus-1.m4a',
                    'spare key under the mat', 'HOME', 0, NULL, NULL,
                    1700000000000, 1700000000000, 0, 'PENDING'
                )
                """.trimIndent()
            )
        }

        val migrated = helper.runMigrationsAndValidate(
            databaseName,
            2,
            true,
            *LociateDatabaseMigrations.ALL
        )

        migrated.query("SELECT transcription, sync_status FROM loci WHERE id = 'locus-1'")
            .use { cursor ->
                assertThat(cursor.moveToFirst()).isTrue()
                assertThat(cursor.getString(0)).isEqualTo("spare key under the mat")
                // Still unsynced: the migration must not have altered sync state.
                assertThat(cursor.getString(1)).isEqualTo("PENDING")
            }
    }

    @Test
    @Throws(IOException::class)
    fun migrate1To2_createsTheAuditLogTable() {
        helper.createDatabase(databaseName, 1).close()

        val migrated = helper.runMigrationsAndValidate(
            databaseName,
            2,
            true,
            *LociateDatabaseMigrations.ALL
        )

        migrated.query(
            "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'audit_log'"
        ).use { cursor ->
            assertThat(cursor.moveToFirst()).isTrue()
        }
    }

    @Test
    fun migrate2To3_queuesOnlyNotesTheServerHasNotSeen() {
        helper.createDatabase(databaseName, 2).use { db ->
            insertLocus(db, id = "synced", syncStatus = "SYNCED")
            insertLocus(db, id = "pending", syncStatus = "PENDING")
            insertLocus(db, id = "modified", syncStatus = "MODIFIED")
        }

        val migrated = helper.runMigrationsAndValidate(
            databaseName,
            3,
            true,
            *LociateDatabaseMigrations.ALL
        )

        val needsSync = mutableMapOf<String, Int>()
        migrated.query(
            "SELECT id, needs_sync, owner_user_id, deleted_at, server_updated_at, " +
                "remote_audio_path, audio_file_path FROM loci"
        ).use { cursor ->
            while (cursor.moveToNext()) {
                needsSync[cursor.getString(0)] = cursor.getInt(1)
                (2..5).forEach { assertThat(cursor.isNull(it)).isTrue() }
                assertThat(cursor.getString(6)).isEqualTo("/data/audio/note.m4a")
            }
        }
        assertThat(needsSync).containsExactly("synced", 0, "pending", 1, "modified", 1)
    }

    @Test
    fun migrate3To4_keepsTheProfileAndTheSummaryOn() {
        helper.createDatabase(databaseName, 3).use { db ->
            db.execSQL(
                "INSERT INTO user_profile (id, display_name, subscription_tier) " +
                    "VALUES ('me', 'Ann', 'FAMILY')"
            )
        }
        helper.runMigrationsAndValidate(databaseName, 4, true, *LociateDatabaseMigrations.ALL)
            .query("SELECT display_name, digest_enabled FROM user_profile").use { cursor ->
                assertThat(cursor.moveToFirst()).isTrue()
                assertThat(cursor.getString(0)).isEqualTo("Ann")
                assertThat(cursor.getInt(1)).isEqualTo(1)
            }
    }

    @Test
    fun migrate4To5_tellsReceivedNotesFromThoseRecordedHereByAnEarlierAccount() {
        helper.createDatabase(databaseName, 4).use { db ->
            db.execSQL(
                "INSERT INTO user_profile (id, display_name, subscription_tier, digest_enabled) " +
                    "VALUES ('me', 'Ann', 'FAMILY', 1)"
            )
            for (id in listOf("received", "mine", "edited", "private")) {
                insertLocus(db, id, if (id == "edited") "MODIFIED" else "SYNCED")
            }
            db.execSQL("UPDATE loci SET server_updated_at = 5, is_shared = (id != 'private')")
            db.execSQL("UPDATE loci SET owner_user_id = CASE id WHEN 'mine' THEN 'me' ELSE 'ben' END")
            db.execSQL("UPDATE loci SET needs_sync = (id = 'edited')")
        }
        helper.runMigrationsAndValidate(databaseName, 5, true, *LociateDatabaseMigrations.ALL)
            .query("SELECT id FROM loci WHERE is_from_household = 1").use { cursor ->
                assertThat(cursor.count).isEqualTo(1)
                cursor.moveToFirst()
                assertThat(cursor.getString(0)).isEqualTo("received")
            }
    }

    @Test
    fun migrate1ToLatest_isReadableThroughTheCurrentDao() = runBlocking {
        helper.createDatabase(databaseName, 1).use { db ->
            insertLocus(db, id = "8d1f7c1e-3f0b-4a52-9d55-0c6d2a9f1b11", syncStatus = "PENDING")
        }

        val context = ApplicationProvider.getApplicationContext<Context>()
        val database = Room.databaseBuilder(context, LociateDatabase::class.java, databaseName)
            .addMigrations(*LociateDatabaseMigrations.ALL)
            .allowMainThreadQueries()
            .build()
        try {
            val queued = database.locusDao().getUnsynced()
            assertThat(queued.map { it.transcription }).containsExactly("spare key")

            database.locusDao().updateSyncStatus(queued.single().id, "SYNCED")
            assertThat(database.locusDao().getUnsynced()).isEmpty()

            database.locusDao().archive(queued.single().id)
            assertThat(database.locusDao().getUnsynced()).hasSize(1)
        } finally {
            database.close()
        }
    }

    @Test
    fun aTombstoneIsHiddenFromTheAppButStillQueuedForSync() = runBlocking {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val database = Room.inMemoryDatabaseBuilder(context, LociateDatabase::class.java)
            .allowMainThreadQueries()
            .build()
        try {
            val dao = database.locusDao()
            dao.insert(
                LocusEntity(
                    id = "gone",
                    latitude = 1.0,
                    longitude = 1.0,
                    audioFilePath = "/a.m4a",
                    deletedAt = 5L
                )
            )
            assertThat(dao.observeAllActiveOnce()).isEmpty()
            assertThat(dao.observeAllActive().first()).isEmpty()
            assertThat(dao.getNearby(1.0, 1.0)).isEmpty()
            assertThat(dao.getById("gone")).isNull()
            assertThat(dao.observeOwnActiveCount().first()).isEqualTo(0)
            assertThat(dao.getByIdIncludingDeleted("gone")).isNotNull()
            assertThat(dao.getUnsynced()).hasSize(1)
        } finally {
            database.close()
        }
    }

    private fun insertLocus(db: SupportSQLiteDatabase, id: String, syncStatus: String) {
        db.execSQL(
            """
            INSERT INTO loci (
                id, latitude, longitude, audio_file_path, transcription, category,
                is_shared, created_at, updated_at, is_archived, sync_status
            ) VALUES (?, 40.7, -111.8, '/data/audio/note.m4a', 'spare key', 'HOME', 0, 1, 1, 0, ?)
            """.trimIndent(),
            arrayOf<Any>(id, syncStatus)
        )
    }
}
