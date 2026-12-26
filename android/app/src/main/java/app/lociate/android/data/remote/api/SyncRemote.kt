package app.lociate.android.data.remote.api

import app.lociate.android.data.remote.SupabaseClientProvider
import app.lociate.android.data.remote.dto.LocusRow
import app.lociate.android.data.remote.dto.LocusUpload
import app.lociate.android.util.CrashReporting
import io.github.jan.supabase.postgrest.from
import io.github.jan.supabase.postgrest.query.Columns
import io.github.jan.supabase.postgrest.query.Order
import io.github.jan.supabase.postgrest.query.filter.PostgrestFilterBuilder
import io.github.jan.supabase.storage.storage
import io.ktor.http.ContentType
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.decodeFromJsonElement
import timber.log.Timber

/** One page of a download. [size] counts unreadable rows too, or paging would stop early. */
data class LocusPage(val rows: List<LocusRow>, val size: Int)

/**
 * The server side of sync. Everything throws [ApiException].
 *
 * User ids are `public.users.id`, except [authId].
 */
interface SyncRemote {
    /** The signed-in user's auth id, with a session good for this pass. Null: signed out. */
    suspend fun authId(): String?

    /** Writes the note and returns the row the server ended up with, which may be newer. */
    suspend fun push(note: LocusUpload): LocusRow

    /** @param since the earliest `updated_at` wanted, exactly as the server wrote it. */
    suspend fun ownNotes(userId: String, since: String?, offset: Int): LocusPage
    suspend fun sharedNotes(householdId: String, since: String?, offset: Int): LocusPage

    /** Every note shared with the household, by id. */
    suspend fun sharedNoteIds(householdId: String): Set<String>

    suspend fun uploadAudio(path: String, audio: ByteArray)
    suspend fun downloadAudio(path: String): ByteArray
    suspend fun removeAudio(paths: Collection<String>)

    /** Tells the household about a newly shared note. */
    suspend fun announceShare(locusId: String)

    companion object {
        const val PAGE_SIZE = 500
    }
}

@Singleton
class SupabaseSyncRemote @Inject constructor(
    private val supabaseProvider: SupabaseClientProvider,
    private val session: RemoteSession,
    private val edgeApi: EdgeApi
) : SyncRemote {

    @Serializable
    private data class IdRow(@SerialName("id") val id: String)

    private val audio get() = supabaseProvider.client.storage.from(SyncRepository.AUDIO_BUCKET)

    override suspend fun authId(): String? = apiCall { session.authId() }

    override suspend fun push(note: LocusUpload): LocusRow = apiCall {
        supabaseProvider.client.from("loci")
            .upsert(note) {
                onConflict = "id"
                select(Columns.list(LocusRow.COLUMNS))
            }
            .decodeSingle<LocusRow>()
    }

    override suspend fun ownNotes(userId: String, since: String?, offset: Int) =
        page(since, offset) { eq("user_id", userId) }

    override suspend fun sharedNotes(householdId: String, since: String?, offset: Int) =
        page(since, offset) {
            eq("household_id", householdId)
            eq("is_shared", true)
        }

    private suspend fun page(
        since: String?,
        offset: Int,
        ofWhom: PostgrestFilterBuilder.() -> Unit
    ): LocusPage = apiCall {
        val rows = supabaseProvider.client.from("loci")
            .select(Columns.list(LocusRow.COLUMNS)) {
                // One block: a second one would replace the first.
                filter {
                    ofWhom()
                    if (since != null) gte("updated_at", since)
                }
                order("updated_at", Order.ASCENDING)
                order("id", Order.ASCENDING)
                range(offset.toLong(), offset + SyncRemote.PAGE_SIZE - 1L)
            }
            .decodeList<JsonObject>()
        LocusPage(rows.mapNotNull(::readRow), rows.size)
    }

    override suspend fun sharedNoteIds(householdId: String): Set<String> = apiCall {
        val ids = mutableSetOf<String>()
        while (true) {
            val page = supabaseProvider.client.from("loci")
                .select(Columns.list("id")) {
                    filter {
                        eq("household_id", householdId)
                        eq("is_shared", true)
                        ids.lastOrNull()?.let { gt("id", it) }
                    }
                    order("id", Order.ASCENDING)
                    limit(SyncRemote.PAGE_SIZE.toLong())
                }
                .decodeList<IdRow>()
            ids += page.map { it.id }
            if (page.size < SyncRemote.PAGE_SIZE) return@apiCall ids
        }
        @Suppress("UNREACHABLE_CODE")
        ids
    }

    override suspend fun uploadAudio(path: String, audio: ByteArray) {
        apiCall {
            this.audio.upload(path, audio) {
                // A repeat after a lost answer must not fail with "already exists".
                upsert = true
                contentType = ContentType("audio", "mp4")
            }
        }
    }

    override suspend fun downloadAudio(path: String): ByteArray = apiCall {
        audio.downloadAuthenticated(path)
    }

    override suspend fun removeAudio(paths: Collection<String>) {
        apiCall { audio.delete(paths) }
    }

    override suspend fun announceShare(locusId: String) {
        edgeApi.post("api/household/notify-share", mapOf("locusId" to locusId))
    }

    companion object {
        private val json = Json { ignoreUnknownKeys = true }

        /** Null for a row without a usable position or date. One must not stop the others. */
        internal fun readRow(row: JsonObject): LocusRow? = try {
            json.decodeFromJsonElement<LocusRow>(row).also {
                LocusRow.millis(it.updatedAt)
                LocusRow.millis(it.createdAt)
                it.clientUpdatedAt?.let(LocusRow::millis)
            }
        } catch (e: RuntimeException) {
            Timber.w("Skipped a note that cannot be read (${e.javaClass.simpleName})")
            CrashReporting.captureException(
                ApiException(ApiFailure.INVALID),
                mapOf("operation" to "sync_pull")
            )
            null
        }
    }
}
