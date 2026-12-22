package app.lociate.android.data.remote.api

import android.content.Context
import app.lociate.android.data.local.dao.HouseholdDao
import app.lociate.android.data.local.dao.LocusDao
import app.lociate.android.data.local.entity.LocusEntity
import app.lociate.android.data.remote.dto.LocusRow
import app.lociate.android.data.remote.dto.LocusUpload
import app.lociate.android.data.repository.EntitlementRepository
import app.lociate.android.data.repository.LocalNoteRemover
import app.lociate.android.service.AudioRecorderService
import app.lociate.android.service.GeofenceService
import app.lociate.android.service.SyncProblem
import app.lociate.android.service.SyncScope
import app.lociate.android.service.SyncState
import app.lociate.android.util.CrashReporting
import app.lociate.android.util.SecurePreferences
import app.lociate.android.widget.WidgetUpdater
import dagger.hilt.android.qualifiers.ApplicationContext
import java.io.File
import java.io.IOException
import java.time.Instant
import javax.inject.Inject
import javax.inject.Singleton
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.SerializationException
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import timber.log.Timber

/**
 * Outcome of a pass, so [app.lociate.android.service.SyncWorker] can choose between
 * success, retry, and failure instead of guessing.
 */
data class SyncUploadResult(
    val uploaded: Int,
    val failed: Int,
    /** True when at least one locus failed and is worth retrying. */
    val retryable: Boolean
) {
    val attempted: Int get() = uploaded + failed
}

/** For the backup row in Settings. */
data class SyncProgress(
    val isRunning: Boolean = false,
    val lastSyncedAt: Long? = null,
    val problem: SyncProblem? = null
)

/**
 * Exchanges notes with the server (US-324, US-325). docs/API_CONTRACT.md, section 3, is the
 * reference for every rule here.
 *
 * A pass uploads first, so that the server settles conflicts before anything is downloaded
 * over a local edit.
 */
@Singleton
class SyncRepository @Inject constructor(
    @ApplicationContext private val context: Context,
    private val remote: SyncRemote,
    private val locusDao: LocusDao,
    private val householdDao: HouseholdDao,
    private val profiles: ProfileRepository,
    private val households: HouseholdRepository,
    private val entitlements: EntitlementRepository,
    private val remover: LocalNoteRemover,
    private val geofences: GeofenceService,
    private val widgetUpdater: WidgetUpdater,
    private val securePreferences: SecurePreferences
) {
    private val passes = Mutex()

    private val _progress = MutableStateFlow(
        SyncProgress(lastSyncedAt = storedState()?.lastSyncedAt)
    )
    val progress: StateFlow<SyncProgress> = _progress.asStateFlow()

    /**
     * One whole pass. Safe to call at any time; passes never overlap.
     *
     * @throws ApiException when it could not run or had to stop, and may be repeated.
     */
    suspend fun sync(): SyncUploadResult = passes.withLock {
        _progress.update { it.copy(isRunning = true) }
        try {
            val pass = withContext(Dispatchers.IO) { runPass() }
            _progress.value = SyncProgress(
                lastSyncedAt = storedState()?.lastSyncedAt,
                problem = pass?.problem
            )
            pass?.result() ?: SyncUploadResult(0, 0, retryable = false)
        } catch (e: ApiException) {
            val problem = when (e.failure) {
                ApiFailure.OFFLINE -> SyncProblem.OFFLINE
                ApiFailure.SESSION_ENDED -> SyncProblem.SESSION_ENDED
                else -> SyncProblem.SERVER
            }
            _progress.update { it.copy(problem = problem) }
            throw e
        } finally {
            _progress.update { it.copy(isRunning = false) }
        }
    }

    /** `public.users.id` of the account whose sync state is stored. */
    fun stateOwner(): String? = storedState()?.userId

    /**
     * Runs [block] while no pass is running. The stored state is its to clear: it may belong
     * to an account that stays.
     */
    suspend fun resetWith(block: suspend () -> Unit) = passes.withLock {
        block()
        _progress.value = SyncProgress()
    }

    /** What a pass has done so far. */
    private class Pass(val userId: String, var scope: SyncScope, var householdId: String?) {
        var uploaded = 0
        var failed = 0
        var retryable = false
        var problem: SyncProblem? = null
        var isMembershipStale = false

        /** The version of each note this pass has tried to send. */
        val attempted = mutableMapOf<String, Long>()

        fun fail(problem: SyncProblem, retry: Boolean) {
            failed++
            retryable = retryable || retry
            this.problem = this.problem ?: problem
        }

        fun result() = SyncUploadResult(uploaded, failed, retryable)
    }

    private suspend fun runPass(): Pass? {
        // Signed out. Sync is additive, so everything simply stays queued.
        val authId = remote.authId() ?: return null
        val userId = profileId(authId)

        val householdId = households.refresh(userId)
        val pass = Pass(
            userId,
            SyncScope.of(entitlements.tier.value, householdId != null),
            householdId
        )

        uploadPending(pass)
        if (pass.isMembershipStale) {
            // The user was removed from the household a moment ago.
            pass.householdId = households.refresh(userId)
            pass.isMembershipStale = false
            uploadPending(pass)
        }
        downloadAndMerge(pass)
        downloadMissingAudio(pass)
        // What was changed here while the pass ran. Its own request was merged into this one,
        // so go on until nothing is left: a share taken back must not wait for the next pass.
        do {
            uploadPending(pass)
            // After the upload, so the recording is there when somebody opens the note.
            announceShares(pass)
        } while (pending(pass).any { state(pass).limited[it.id] != it.updatedAt })

        save(pass) { it.copy(lastSyncedAt = System.currentTimeMillis()) }
        return pass
    }

    private suspend fun profileId(authId: String): String {
        suspend fun cached() = householdDao.getUserProfile()?.takeIf { it.authId == authId }?.id
        cached()?.let { return it }
        profiles.refresh(authId)
        return cached() ?: throw ApiException(ApiFailure.SERVER)
    }

    // --- Upload ---

    /** What this pass may send and has not tried yet, in the version it has now. */
    private suspend fun pending(pass: Pass): List<LocusEntity> = locusDao.getUnsynced()
        .filter { it.ownerUserId == pass.userId && pass.scope.covers(it) }
        .filter { pass.attempted[it.id] != it.updatedAt }

    private suspend fun uploadPending(pass: Pass) {
        locusDao.claimUnowned(pass.userId)
        if (pass.scope == SyncScope.EVERYTHING) save(pass) { it.copy(limited = emptyMap()) }

        // Deletions and archiving make room under the free limit, so they go first.
        for (note in pending(pass).sortedByDescending { it.deletedAt != null || it.isArchived }) {
            if (state(pass).limited[note.id] == note.updatedAt) {
                pass.problem = pass.problem ?: SyncProblem.TIER_LIMIT
                continue
            }
            pass.attempted[note.id] = note.updatedAt
            try {
                upload(note, pass)
                pass.uploaded++
            } catch (e: ApiException) {
                onRefused(note, e, pass)
            } catch (e: IOException) {
                // One unreadable recording must not hold up the other notes.
                Timber.e(e, "Could not read a recording")
                pass.fail(SyncProblem.SERVER, retry = false)
            }
        }
        removeDeletedAudio(pass)
    }

    private suspend fun upload(note: LocusEntity, pass: Pass) {
        val audioUrl = if (note.deletedAt == null) uploadAudio(note, pass) else null
        val saved = remote.push(LocusUpload.from(note, pass.userId, audioUrl))

        if (!locusDao.applyPushed(note, saved.toEntity(note.audioFilePath))) {
            // Deleted here before this phone knew that the server had it. Take it back.
            val now = System.currentTimeMillis()
            remote.push(
                LocusUpload.from(
                    note.copy(deletedAt = now, updatedAt = maxOf(now, note.updatedAt + 1)),
                    pass.userId,
                    audioUrl = null
                )
            )
            save(pass) { it.withoutAudio(note, pass) }
            return
        }
        if (saved.isDeleted) {
            save(pass) { it.withoutAudio(note, pass) }
            // An edit made meanwhile lost against the deletion, as it would on the server.
            locusDao.getByIdIncludingDeleted(note.id)?.let { remover.remove(listOf(it)) }
            return
        }
        save(pass) { state ->
            // Archiving frees a place, so a note refused at the limit may fit now.
            val limited = if (saved.isArchived) emptyMap() else state.limited - note.id
            val key = "${note.id}/${saved.householdId}"
            val isNewShare = saved.isShared && saved.householdId != null &&
                key !in state.announcedShares
            state.copy(
                limited = limited,
                sharesToAnnounce = if (isNewShare) {
                    state.sharesToAnnounce + note.id
                } else {
                    state.sharesToAnnounce
                }
            )
        }
    }

    private fun SyncState.withoutAudio(note: LocusEntity, pass: Pass) = copy(
        audioToRemove = audioToRemove + remoteAudioPath(pass.userId, note.id),
        sharesToAnnounce = sharesToAnnounce - note.id,
        limited = emptyMap()
    )

    /**
     * A recording made here never changes, so it is sent once. It goes before the row that
     * names it.
     */
    private suspend fun uploadAudio(note: LocusEntity, pass: Pass): String? {
        note.remoteAudioPath?.let { return it }
        // Another device has a newer one and is still sending it. This one must not replace it.
        if (note.isAudioStale) return null
        val file = File(note.audioFilePath)
        if (!file.isFile) {
            Timber.w("A recording is missing; sending the note without it")
            return null
        }
        return remoteAudioPath(pass.userId, note.id).also { remote.uploadAudio(it, file.readBytes()) }
    }

    private suspend fun onRefused(note: LocusEntity, e: ApiException, pass: Pass) {
        when (e.failure) {
            // Every other note would fail in the same way.
            ApiFailure.OFFLINE, ApiFailure.SESSION_ENDED -> throw e
            ApiFailure.TIER_LIMIT -> if (pass.scope == SyncScope.EVERYTHING) {
                // The retry goes through once the server knows about the plan.
                if (pass.problem != SyncProblem.PLAN_PENDING) entitlements.confirmRefusedPlan()
                pass.fail(SyncProblem.PLAN_PENDING, retry = true)
            } else {
                save(pass) { it.copy(limited = it.limited + (note.id to note.updatedAt)) }
                pass.problem = pass.problem ?: SyncProblem.TIER_LIMIT
            }
            ApiFailure.NOT_ALLOWED -> if (note.householdId != null) {
                // Without the household it goes through.
                locusDao.stopSharing(note.id)
                pass.attempted.remove(note.id)
                pass.isMembershipStale = true
            } else {
                pass.fail(SyncProblem.SERVER, retry = true)
            }
            ApiFailure.INVALID -> {
                CrashReporting.captureException(e, mapOf("operation" to "sync_push"))
                pass.fail(SyncProblem.SERVER, retry = false)
            }
            ApiFailure.NOT_FOUND, ApiFailure.RATE_LIMITED, ApiFailure.REFUSED,
            ApiFailure.SERVER -> pass.fail(SyncProblem.SERVER, retry = true)
        }
    }

    private suspend fun removeDeletedAudio(pass: Pass) {
        val paths = state(pass).audioToRemove
        if (paths.isEmpty()) return
        try {
            remote.removeAudio(paths)
            save(pass) { it.copy(audioToRemove = it.audioToRemove - paths) }
        } catch (e: ApiException) {
            if (e.failure == ApiFailure.OFFLINE || e.failure == ApiFailure.SESSION_ENDED) throw e
            // Kept for the next pass. The server also removes them after 30 days.
            Timber.w("Could not remove deleted recordings: ${e.message}")
        }
    }

    private suspend fun announceShares(pass: Pass) {
        for (id in state(pass).sharesToAnnounce) {
            val householdId = locusDao.getById(id)?.takeIf { it.isShared }?.householdId
            if (householdId != null) {
                try {
                    remote.announceShare(id)
                } catch (e: ApiException) {
                    if (e.failure == ApiFailure.OFFLINE) throw e
                    // The note itself has synced; only the notification is lost.
                    Timber.w("Share notice refused: ${e.message}")
                }
            }
            save(pass) {
                it.copy(
                    sharesToAnnounce = it.sharesToAnnounce - id,
                    announcedShares = if (householdId != null) {
                        it.announcedShares + "$id/$householdId"
                    } else {
                        it.announcedShares
                    }
                )
            }
        }
    }

    // --- Download ---

    private suspend fun downloadAndMerge(pass: Pass) {
        val householdId = pass.householdId
        // A household left behind must start over if the user ever rejoins it.
        save(pass) { it.copy(sharedCursors = it.sharedCursors.filterKeys { id -> id == householdId }) }

        var changed = 0
        if (pass.scope == SyncScope.EVERYTHING) {
            changed += pull(
                userId = pass.userId,
                since = state(pass).ownCursor,
                fetch = { since, offset -> remote.ownNotes(pass.userId, since, offset) },
                saveCursor = { cursor -> save(pass) { it.copy(ownCursor = cursor) } }
            )
        }
        if (householdId != null) {
            changed += pullShared(pass, householdId, state(pass).sharedCursors[householdId])
            // A note that is no longer shared just stops appearing, so compare the full list.
            val shared = remote.sharedNoteIds(householdId)
            if (!locusDao.getAllIds().containsAll(shared)) {
                // Removed here when the user signed out or left, and visible to them again.
                changed += pullShared(pass, householdId, since = null)
            }
            remover.remove(locusDao.getSharedByOthers(pass.userId).filter { it.id !in shared })
        }
        if (changed > 0) {
            geofences.requestReconcile()
            widgetUpdater.requestUpdate()
        }
    }

    private suspend fun pullShared(pass: Pass, householdId: String, since: String?) = pull(
        userId = pass.userId,
        since = since,
        fetch = { from, offset -> remote.sharedNotes(householdId, from, offset) },
        saveCursor = { cursor ->
            save(pass) { it.copy(sharedCursors = it.sharedCursors + (householdId to cursor)) }
        }
    )

    /**
     * Reads and merges every page, and returns how many notes changed.
     *
     * Each page starts at the last date of the one before, not at an offset: a note that
     * changes meanwhile moves to the end, and with offsets that would push another one out
     * of sight. Offsets are only used among rows with the same date.
     */
    private suspend fun pull(
        userId: String,
        since: String?,
        fetch: suspend (since: String?, offset: Int) -> LocusPage,
        saveCursor: (String) -> Unit
    ): Int {
        var from = since
        var offset = 0
        var changed = 0
        while (true) {
            val page = fetch(from, offset)
            changed += page.rows.count { merge(it, userId) }
            val last = page.rows.lastOrNull()?.updatedAt
            if (last != null) cursorBefore(last, since)?.let(saveCursor)

            if (page.size < SyncRemote.PAGE_SIZE) return changed
            if (last != null && last != from) {
                from = last
                offset = 0
            } else {
                offset += page.size
            }
        }
    }

    private suspend fun merge(row: LocusRow, userId: String): Boolean {
        if (row.isDeleted) {
            val local = locusDao.getByIdIncludingDeleted(row.id) ?: return false
            // The edit has been offered already and will be again; the server decides.
            if (local.needsSync) return false
            remover.remove(listOf(local))
            return true
        }
        return locusDao.applyPulled(row.toEntity(localAudioFile(row.id).path), userId)
    }

    /**
     * Gets every recording that is on the server but not here, including after a reinstall,
     * and those that may have been replaced on another device. Until then the old one stays.
     */
    private suspend fun downloadMissingAudio(pass: Pass) {
        // Another account's notes may still be on this phone; their recordings are not ours.
        val notes = locusDao.getWithRemoteAudio()
            .filter { it.ownerUserId == pass.userId || it.isShared }
        for (note in notes) {
            val current = File(note.audioFilePath)
            if (current.exists() && !note.isAudioStale) continue
            val path = note.remoteAudioPath ?: continue
            try {
                val target = localAudioFile(note.id)
                val partial = File(context.cacheDir, "${note.id}.part")
                partial.writeBytes(fetchAudio(path))
                if (!partial.renameTo(target)) throw IOException("Could not store a recording")
                locusDao.setAudioFilePath(note.id, target.path)
                if (current != target) remover.deleteRecording(note)
            } catch (e: ApiException) {
                if (e.failure == ApiFailure.OFFLINE || e.failure == ApiFailure.SESSION_ENDED) throw e
                // Gone, or no longer shared. The next pass looks again.
                Timber.w("Could not download a recording: ${e.message}")
            } catch (e: IOException) {
                Timber.e(e, "Could not store a recording")
                pass.fail(SyncProblem.SERVER, retry = false)
            }
        }
    }

    private suspend fun fetchAudio(path: String): ByteArray = try {
        remote.downloadAudio(path)
    } catch (e: ApiException) {
        if (e.failure != ApiFailure.NOT_FOUND) throw e
        // Early iOS builds wrote the note's id in capitals and later ones only fixed the row.
        val folder = path.substringBeforeLast('/')
        val name = path.substringAfterLast('/').removeSuffix(".m4a").uppercase()
        remote.downloadAudio("$folder/$name.m4a")
    }

    private fun localAudioFile(locusId: String) =
        File(AudioRecorderService.audioDirectory(context), "$locusId.m4a")

    // --- What is remembered between passes ---

    private fun state(pass: Pass): SyncState =
        storedState()?.takeIf { it.userId == pass.userId } ?: SyncState(pass.userId)

    private fun save(pass: Pass, change: (SyncState) -> SyncState) =
        securePreferences.putString(KEY_STATE, Json.encodeToString(change(state(pass))))

    private fun storedState(): SyncState? = securePreferences.getString(KEY_STATE)?.let {
        try {
            Json.decodeFromString<SyncState>(it)
        } catch (e: SerializationException) {
            Timber.w("Sync starts over: its state could not be read")
            null
        }
    }

    companion object {
        const val KEY_STATE = "sync_state"

        /** Created by backend/migrations/005_storage_bucket.sql. */
        const val AUDIO_BUCKET = "loci-audio"

        /** Covers transactions that commit out of order. */
        private const val CURSOR_OVERLAP_MS = 60_000L

        /** Storage only accepts a path that starts with the owner's `public.users.id`. */
        fun remoteAudioPath(userId: String, locusId: String): String = "$userId/$locusId.m4a"

        /** Never moves back: a quiet pass sees only the overlap. */
        internal fun cursorBefore(updatedAt: String, previous: String?): String? {
            val next = LocusRow.millis(updatedAt) - CURSOR_OVERLAP_MS
            if (previous != null && LocusRow.millis(previous) >= next) return null
            return Instant.ofEpochMilli(next).toString()
        }
    }
}
