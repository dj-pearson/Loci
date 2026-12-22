package app.lociate.android.service

import android.content.Context
import app.lociate.android.data.local.dao.LocusDao
import app.lociate.android.util.SecurePreferences
import dagger.hilt.android.qualifiers.ApplicationContext
import java.io.File
import java.util.UUID
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import timber.log.Timber

/** A finished recording that has not been saved or discarded yet. */
@Serializable
data class RecordingDraft(
    val audioPath: String,
    /** Becomes the note's id, so saving the same draft twice cannot create two notes. */
    val id: String = UUID.randomUUID().toString(),
    val transcript: String = "",
    val latitude: Double? = null,
    val longitude: Double? = null,
    val isApproximate: Boolean = false,
    val recordedAt: Long = System.currentTimeMillis()
)

/**
 * Remembers the unsaved recording, so closing the app does not lose it (US-317, US-318).
 *
 * Encrypted because it holds what the user said and where.
 */
@Singleton
class RecordingDraftStore @Inject constructor(
    @ApplicationContext private val context: Context,
    private val securePreferences: SecurePreferences,
    private val locusDao: LocusDao
) {
    fun save(draft: RecordingDraft) =
        securePreferences.putString(KEY_DRAFT, Json.encodeToString(draft))

    fun clear() = securePreferences.remove(KEY_DRAFT)

    /** The draft, or null when there is none, its audio is gone, or it was saved after all. */
    suspend fun load(): RecordingDraft? {
        val draft = read() ?: return null
        val isPending = File(draft.audioPath).exists() &&
            locusDao.getByIdIncludingDeleted(draft.id) == null
        if (!isPending) clear()
        return draft.takeIf { isPending }
    }

    /**
     * Deletes recordings nothing refers to. The process can die mid-recording, which
     * leaves a file that was never finished and cannot be played.
     */
    suspend fun deleteOrphans(now: Long = System.currentTimeMillis()) = withContext(Dispatchers.IO) {
        val cutoff = now - ORPHAN_AGE_MS
        val candidates = AudioRecorderService.audioDirectory(context).listFiles()
            ?.filter { it.extension == "m4a" && it.lastModified() < cutoff }
            .orEmpty()
        if (candidates.isEmpty()) return@withContext

        val referenced = locusDao.getAudioFilePaths().toSet() + setOfNotNull(read()?.audioPath)
        val orphans = candidates.filter { it.absolutePath !in referenced }
        orphans.forEach { it.delete() }
        if (orphans.isNotEmpty()) Timber.i("Deleted ${orphans.size} unfinished recordings")
    }

    private fun read(): RecordingDraft? = securePreferences.getString(KEY_DRAFT)?.let { stored ->
        try {
            Json.decodeFromString<RecordingDraft>(stored)
        } catch (e: IllegalArgumentException) {
            Timber.w("Unreadable recording draft")
            null
        }
    }

    private companion object {
        const val KEY_DRAFT = "recording_draft"

        /** Longer than any recording or download in progress. */
        const val ORPHAN_AGE_MS = 60 * 60 * 1000L
    }
}
