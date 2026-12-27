import Foundation
import os.log
import SwiftData
import WidgetKit

extension Notification {
    /// Set on `.lociDidChange` when sync made the change, so that sync does not answer
    /// its own notification with another pass.
    static let isFromSyncKey = "isFromSync"

    var isFromSync: Bool {
        userInfo?[Self.isFromSyncKey] as? Bool ?? false
    }
}

/// Pushes and pulls note rows. All store access goes through `SyncStore`; this class only
/// ever holds copies.
///
/// Its methods throw when the server cannot be reached. A single note the server turns
/// down does not stop the rest; it is reported in `problem`.
@MainActor
final class SyncService {
    /// Rows per request.
    static let pageSize = 500
    /// Transactions can commit out of order, so each pass looks back this far.
    private static let cursorOverlap: TimeInterval = 60

    private let store: SyncStore
    private let remote: any SyncRemote
    private let states: SyncStateStore
    private let editedTranscriptions: EditedTranscriptions
    private let removeFile: (String) -> Void
    private let logger = Logger(subsystem: "app.lociate.ios", category: "Sync")

    /// The first thing that went wrong with a single note since `beginPass()`.
    private(set) var problem: SyncProblem?
    /// The server refused a note's household, so the membership here is out of date.
    private(set) var isMembershipStale = false

    /// - Parameter removeFile: Deletes a recording by file name.
    init(
        store: SyncStore,
        remote: (any SyncRemote)? = nil,
        defaults: UserDefaults = .standard,
        removeFile: @escaping (String) -> Void = SyncService.removeRecording(named:)
    ) {
        self.store = store
        self.remote = remote ?? SupabaseSyncRemote()
        states = SyncStateStore(defaults: defaults)
        editedTranscriptions = EditedTranscriptions(defaults: defaults)
        self.removeFile = removeFile
    }

    nonisolated static func removeRecording(named fileName: String) {
        guard let url = LocusRepository.audioURL(for: fileName) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    func beginPass() {
        problem = nil
        isMembershipStale = false
    }

    private func report(_ newProblem: SyncProblem) {
        problem = problem ?? newProblem
    }

    /// Whether anything on this phone is waiting for a pass with `scope`. Asks only the store.
    func hasPendingUploads(userId: UUID?, scope: SyncScope) async -> Bool {
        guard scope != .none else { return false }
        // Before the user id is known, only notes without an owner can match.
        let uploads = try? await store.pendingUploads(currentUserId: userId ?? UUID(), scope: scope)
        return uploads?.isEmpty == false
    }

    // MARK: - Upload (US-074)

    /// Uploads every note with local changes, including deletions.
    func uploadPendingLoci(userId: UUID, scope: SyncScope) async throws {
        var state = states.load(userId: userId)
        if scope == .everything {
            state.limitedNotes = [:]
        }

        let uploads = try await store.pendingUploads(currentUserId: userId, scope: scope)
        for upload in uploads where state.limitedNotes[upload.id] != upload.updatedAt {
            try Task.checkCancellation()
            do {
                try await send(upload, userId: userId, store: store, state: &state)
            } catch let rejection as SyncRejection {
                if rejection.kind == .sessionEnded { throw rejection }
                try await handle(rejection, for: upload, scope: scope, store: store, state: &state)
            }
            states.save(state)
        }
        states.save(state)
        try await removeDeletedAudio(userId: userId)
    }

    private func send(
        _ upload: LocusUpload,
        userId: UUID,
        store: SyncStore,
        state: inout SyncState
    ) async throws {
        let isTextEdit = editedTranscriptions.contains(upload.id)
        guard let saved = try await remote.push(LocusUploadPayload(upload, userId: userId)).remoteLocus else {
            // Saved, but the answer makes no sense. The next pull gets another look.
            throw SyncRejection(message: "The server returned a note without a position or dates")
        }

        guard let result = try await store.didUpload(upload, saved: saved, keepingText: isTextEdit) else {
            // Deleted here while the request was in flight, before this device knew the
            // server had it. Take it back.
            _ = try await remote.push(LocusUploadPayload(upload, userId: userId, deletedAt: Date()))
            return
        }
        if !result.needsAnotherPush {
            editedTranscriptions.remove(upload.id)
        }
        finish(result, state: &state)
        state.limitedNotes[upload.id] = nil

        if saved.deletedAt != nil {
            state.audioToRemove.insert(AudioSyncService.remotePath(userId: userId, locusId: upload.id))
            state.sharesToAnnounce.remove(upload.id)
        }
        if saved.deletedAt != nil || saved.isArchived {
            // That frees a place, so a note refused at the limit may fit now.
            state.limitedNotes = [:]
        }
        if saved.deletedAt == nil, saved.isShared, let household = saved.householdId,
           !state.announcedShares.contains(SyncState.shareKey(note: saved.id, household: household)) {
            state.sharesToAnnounce.insert(saved.id)
        }
    }

    private func handle(
        _ rejection: SyncRejection,
        for upload: LocusUpload,
        scope: SyncScope,
        store: SyncStore,
        state: inout SyncState
    ) async throws {
        logger.error("Upload refused: \(rejection.code ?? "none", privacy: .public)")
        switch rejection.kind {
        case .tierLimit where scope == .everything:
            // Paid for here, so this is only a matter of time.
            report(.planPending)
        case .tierLimit:
            state.limitedNotes[upload.id] = upload.updatedAt
            report(.tierLimit)
        case .notAMember where upload.householdId != nil:
            // The next push, without the household, goes through.
            try await store.stopSharing(noteWithID: upload.id)
            finish(MergeResult(changedCount: 1), state: &state)
            isMembershipStale = true
        case .invalid:
            CrashReportingService.capture(rejection, context: ["operation": "sync_push"])
            report(.server)
        case .notAMember, .sessionEnded, .other:
            report(.server)
        }
    }

    /// Deletes the recordings of deleted notes from storage.
    private func removeDeletedAudio(userId: UUID) async throws {
        var state = states.load(userId: userId)
        guard !state.audioToRemove.isEmpty else { return }
        do {
            try await remote.removeAudio(at: state.audioToRemove.sorted())
            state.audioToRemove = []
            states.save(state)
        } catch let rejection as SyncRejection {
            // Kept for the next pass. The server also removes them after 30 days.
            logger.error("Audio removal refused: \(rejection.code ?? "none", privacy: .public)")
            report(.server)
        }
    }

    // MARK: - Shares

    /// Tells the household about newly shared notes. Runs last, so that the recording is
    /// there when someone opens the note.
    func announceShares(userId: UUID) async throws {
        var state = states.load(userId: userId)
        for id in state.sharesToAnnounce {
            try Task.checkCancellation()
            do {
                if let household = try await store.sharedHousehold(ofNoteWithID: id) {
                    try await remote.announceShare(of: id)
                    state.announcedShares.insert(SyncState.shareKey(note: id, household: household))
                }
            } catch let rejection as SyncRejection {
                // The note itself has synced; only the notification is lost.
                logger.error("Share notice refused: \(rejection.code ?? "none", privacy: .public)")
            }
            state.sharesToAnnounce.remove(id)
            states.save(state)
        }
    }

    // MARK: - Download & Merge (US-075)

    /// Downloads notes changed since the last pass and merges them.
    func downloadRemoteLoci(userId: UUID, scope: SyncScope, householdIds: [UUID]) async throws {
        var state = states.load(userId: userId)
        // A household left behind must start over if the user ever rejoins it.
        state.sharedCursors = state.sharedCursors.filter { householdIds.contains($0.key) }
        states.save(state)

        if scope == .everything {
            try await pull(from: state.ownCursor, userId: userId) { remote, since, offset in
                try await remote.notes(of: userId, since: since, offset: offset, limit: Self.pageSize)
            } saveCursor: { state, cursor in
                state.ownCursor = cursor
            }
        }

        for householdId in householdIds {
            try await pull(from: state.sharedCursors[householdId], userId: userId) { remote, since, offset in
                try await remote.sharedNotes(in: householdId, since: since, offset: offset, limit: Self.pageSize)
            } saveCursor: { state, cursor in
                state.sharedCursors[householdId] = cursor
            }
            try await reconcile(householdId: householdId, userId: userId)
        }
    }

    /// Reads every page and merges it.
    ///
    /// Each page starts at the last date of the one before, not at an offset: a note that
    /// changes during the download moves to the end, and with offsets that would push
    /// another one out of sight. Offsets are only used within one instant.
    private func pull(
        from cursor: Date?,
        userId: UUID,
        page fetch: (any SyncRemote, Date?, Int) async throws -> [LocusRemotePayload],
        saveCursor: (inout SyncState, Date) -> Void
    ) async throws {
        var since = cursor
        var newest = cursor
        var offset = 0

        while true {
            try Task.checkCancellation()
            let rows = try await fetch(remote, since, offset)
            let notes = rows.compactMap(\.remoteLocus)
            if notes.count < rows.count {
                logger.error("Skipped \(rows.count - notes.count) notes that could not be read")
                CrashReportingService.capture(
                    SyncRejection(message: "Notes without a position or dates"),
                    context: ["operation": "sync_pull"]
                )
            }

            // Leaving a household stops the pass, and these could be its notes.
            try Task.checkCancellation()
            let result = try await store.merge(notes, currentUserId: userId)
            var state = states.load(userId: userId)
            finish(result, state: &state)
            if let last = notes.map(\.updatedAt).max() {
                newest = max(newest ?? last, last)
                // Never backwards: a quiet pass sees only the overlap.
                let next = max(cursor ?? .distantPast, last.addingTimeInterval(-Self.cursorOverlap))
                saveCursor(&state, next)
            }
            states.save(state)

            guard rows.count >= Self.pageSize else { return }
            // A millisecond earlier, because that is all the request can express.
            let next = newest?.addingTimeInterval(-0.001)
            if let next, next > since ?? .distantPast {
                since = next
                offset = 0
            } else {
                offset += rows.count
            }
        }
    }

    /// Un-sharing leaves no trace in the download, so compare the full list of ids.
    private func reconcile(householdId: UUID, userId: UUID) async throws {
        var ids: Set<UUID> = []
        var last: UUID?
        while true {
            try Task.checkCancellation()
            let page = try await remote.sharedNoteIds(in: householdId, after: last, limit: Self.pageSize)
            ids.formUnion(page)
            guard page.count >= Self.pageSize, page.last != last else { break }
            last = page.last
        }
        try Task.checkCancellation()
        let result = try await store.reconcileShared(
            householdId: householdId, sharedIds: ids, currentUserId: userId
        )
        var state = states.load(userId: userId)
        finish(result, state: &state)
        states.save(state)
    }

    // MARK: - Households

    /// Drops notes received from other people, and their recordings, once the user has left
    /// their household or been removed from it.
    func applyMembership(userId: UUID, householdIds: [UUID]) async throws {
        let result = try await store.applyMembership(currentUserId: userId, householdIds: householdIds)
        var state = states.load(userId: userId)
        state.sharedCursors = state.sharedCursors.filter { householdIds.contains($0.key) }
        finish(result, state: &state)
        states.save(state)
    }

    // MARK: - After a change

    private func finish(_ result: MergeResult, state: inout SyncState) {
        state.staleAudio.formUnion(result.staleAudio)
        result.orphanedAudio.forEach(removeFile)
        guard result.changedCount > 0 else { return }
        // Refreshes geofences, pending alerts and the screens.
        NotificationCenter.default.post(
            name: .lociDidChange, object: nil, userInfo: [Notification.isFromSyncKey: true]
        )
        WidgetCenter.shared.reloadAllTimelines()
    }
}

// MARK: - Upload Payload

struct LocusUploadPayload: Encodable, Sendable {
    let id: String
    let userId: String
    let householdId: String?
    let location: String
    let locationName: String?
    /// The storage object path. Never a path on this device.
    let audioURL: String?
    let transcription: String
    let category: String
    let isShared: Bool
    let isArchived: Bool
    let createdAt: String
    let clientUpdatedAt: String
    let deletedAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case userId = "user_id"
        case householdId = "household_id"
        case location
        case locationName = "location_name"
        case audioURL = "audio_url"
        case transcription
        case category
        case isShared = "is_shared"
        case isArchived = "is_archived"
        case createdAt = "created_at"
        case clientUpdatedAt = "client_updated_at"
        case deletedAt = "deleted_at"
    }

    init(_ upload: LocusUpload, userId: UUID, deletedAt: Date? = nil) {
        id = upload.id.uuidString.lowercased()
        self.userId = userId.uuidString.lowercased()
        householdId = upload.householdId?.uuidString.lowercased()
        location = "SRID=4326;POINT(\(upload.longitude) \(upload.latitude))"
        locationName = upload.locationName
        audioURL = upload.remoteAudioPath
        transcription = upload.transcription
        category = upload.category.lowercased()
        isShared = upload.isShared
        isArchived = upload.isArchived
        createdAt = ServerTimestamp.string(from: upload.createdAt)
        clientUpdatedAt = ServerTimestamp.string(roundingUp: max(deletedAt ?? upload.updatedAt, upload.updatedAt))
        self.deletedAt = (deletedAt ?? upload.deletedAt).map(ServerTimestamp.string(from:))
    }

    /// Nil is sent as null. Left out, PostgREST would keep the old value, so un-sharing
    /// or clearing a name would never reach the server.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(userId, forKey: .userId)
        try container.encode(householdId, forKey: .householdId)
        try container.encode(location, forKey: .location)
        try container.encode(locationName, forKey: .locationName)
        try container.encode(audioURL, forKey: .audioURL)
        try container.encode(transcription, forKey: .transcription)
        try container.encode(category, forKey: .category)
        try container.encode(isShared, forKey: .isShared)
        try container.encode(isArchived, forKey: .isArchived)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(clientUpdatedAt, forKey: .clientUpdatedAt)
        try container.encode(deletedAt, forKey: .deletedAt)
    }
}

// MARK: - Remote Payload

struct LocusRemotePayload: Decodable, Sendable {
    let id: UUID
    let userId: UUID
    let householdId: UUID?
    let latitude: Double?
    let longitude: Double?
    let locationName: String?
    let audioURL: String?
    let transcription: String?
    let category: String
    let isShared: Bool
    let createdByName: String?
    let isArchived: Bool
    let createdAt: String
    let updatedAt: String
    let deletedAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case userId = "user_id"
        case householdId = "household_id"
        case latitude
        case longitude
        case locationName = "location_name"
        case audioURL = "audio_url"
        case transcription
        case category
        case isShared = "is_shared"
        case createdByName = "created_by_name"
        case isArchived = "is_archived"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case deletedAt = "deleted_at"
    }

    /// Nil when the row has no usable position or dates. Such a row is skipped, because
    /// guessing would pin the note at 0,0 or let it win every conflict.
    var remoteLocus: RemoteLocus? {
        guard let latitude, let longitude,
              let created = ServerTimestamp.date(from: createdAt),
              let updated = ServerTimestamp.date(from: updatedAt) else { return nil }
        return RemoteLocus(
            id: id,
            ownerUserId: userId,
            householdId: householdId,
            latitude: latitude,
            longitude: longitude,
            locationName: locationName,
            remoteAudioPath: audioURL,
            transcription: transcription ?? "",
            category: category,
            isShared: isShared,
            createdByName: createdByName,
            isArchived: isArchived,
            createdAt: created,
            updatedAt: updated,
            deletedAt: deletedAt.map { ServerTimestamp.date(from: $0) ?? updated }
        )
    }
}
