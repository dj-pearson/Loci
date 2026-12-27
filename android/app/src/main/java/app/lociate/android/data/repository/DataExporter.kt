package app.lociate.android.data.repository

import android.content.Context
import android.net.Uri
import app.lociate.android.data.local.dao.LocusDao
import app.lociate.android.data.local.entity.LocusEntity
import app.lociate.android.service.AudioRecorderService
import dagger.hilt.android.qualifiers.ApplicationContext
import java.io.File
import java.io.IOException
import java.io.OutputStream
import java.time.Instant
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json

@Serializable
data class ExportedNotes(val exportedAt: String, val notes: List<ExportedNote>)

@Serializable
data class ExportedNote(
    val id: String,
    val text: String,
    val category: String,
    val latitude: Double,
    val longitude: Double,
    val place: String?,
    val recordedAt: String,
    val changedAt: String,
    val isArchived: Boolean,
    val isShared: Boolean,
    /** Set for a note another household member recorded. */
    val recordedBy: String?,
    /** The file in this archive, or null when this phone does not have the recording. */
    val audio: String?
)

/** Writes every note, with its recording, to a zip file (US-240, US-330). */
@Singleton
class DataExporter @Inject constructor(
    @ApplicationContext private val context: Context,
    private val locusDao: LocusDao
) {
    /**
     * @param destination a document the user has just created.
     * @return how many notes were written.
     */
    suspend fun export(destination: Uri): Int = withContext(Dispatchers.IO) {
        val output = context.contentResolver.openOutputStream(destination, "wt")
            ?: throw IOException("The chosen file cannot be written")
        output.use { write(locusDao.getAllForExport(), it) }
    }

    /** What the recordings take up on this phone, in bytes. */
    suspend fun recordingsSize(): Long = withContext(Dispatchers.IO) {
        AudioRecorderService.audioDirectory(context).walk().filter { it.isFile }.sumOf { it.length() }
    }

    internal fun write(notes: List<LocusEntity>, output: OutputStream): Int {
        ZipOutputStream(output.buffered()).use { zip ->
            val exported = notes.map { note ->
                val file = File(note.audioFilePath)
                val name = "audio/${note.id}.m4a".takeIf { file.isFile }
                if (name != null) {
                    zip.putNextEntry(ZipEntry(name))
                    file.inputStream().use { it.copyTo(zip) }
                    zip.closeEntry()
                }
                note.toExport(name)
            }
            zip.putNextEntry(ZipEntry(NOTES_FILE))
            val content = ExportedNotes(Instant.now().toString(), exported)
            zip.write(json.encodeToString(content).toByteArray())
            zip.closeEntry()
        }
        return notes.size
    }

    private fun LocusEntity.toExport(audio: String?) = ExportedNote(
        id = id,
        text = transcription,
        category = category.lowercase(),
        latitude = latitude,
        longitude = longitude,
        place = locationName,
        recordedAt = Instant.ofEpochMilli(createdAt).toString(),
        changedAt = Instant.ofEpochMilli(updatedAt).toString(),
        isArchived = isArchived,
        isShared = isShared,
        recordedBy = createdByName,
        audio = audio
    )

    companion object {
        const val NOTES_FILE = "notes.json"
        private val json = Json { prettyPrint = true }
    }
}
