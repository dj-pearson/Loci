import Foundation
import SwiftData

/// A note on its way to the server, copied out of the store.
struct LocusUpload: Sendable {
    let id: UUID
    let latitude: Double
    let longitude: Double
    let locationName: String?
    let remoteAudioPath: String?
    let transcription: String
    let category: String
    let isShared: Bool
    let householdId: UUID?
    let isArchived: Bool
    let createdAt: Date
    let updatedAt: Date
    let deletedAt: Date?
}

/// A note as the server has it.
struct RemoteLocus: Sendable {
    let id: UUID
    let ownerUserId: UUID
    let householdId: UUID?
    let latitude: Double
    let longitude: Double
    let locationName: String?
    let remoteAudioPath: String?
    let transcription: String
    let category: String
    let isShared: Bool
    let createdByName: String?
    let isArchived: Bool
    let createdAt: Date
    let updatedAt: Date
    let deletedAt: Date?
}

/// A recording to upload or download.
struct LocusAudio: Sendable {
    let locusId: UUID
    /// File name in the Documents directory. Empty when nothing is stored locally.
    let fileName: String
    let remotePath: String?
}

/// What a merge did.
struct MergeResult: Equatable, Sendable {
    var changedCount = 0
    /// File names of recordings that no longer belong to a note.
    var orphanedAudio: [String] = []
    /// Notes whose recording was probably replaced elsewhere. The storage path stays the
    /// same, so this is inferred.
    var staleAudio: Set<UUID> = []
    /// After an upload: the note changed again and has to go out once more.
    var needsAnotherPush = false

    static func += (total: inout MergeResult, next: MergeResult) {
        total.changedCount += next.changedCount
        total.orphanedAudio += next.orphanedAudio
        total.staleAudio.formUnion(next.staleAudio)
    }
}

/// The sync code's own view of the store.
///
/// It runs on its own contexts and off the main thread, so sync never touches the context
/// the UI is using. Only the plain values above cross over, never a `Locus`.
///
/// Every call reads through a new context. One that lives on keeps the values it has
/// already loaded, and would not see an edit the user made during a request.
actor SyncStore {
    private let modelContainer: ModelContainer

    init(modelContainer: ModelContainer) {
        self.modelContainer = modelContainer
    }

    // MARK: - Notes

    /// Notes with local changes, tombstones included. Those of another account wait until
    /// it signs in here again.
    func pendingUploads(currentUserId: UUID, scope: SyncScope = .everything) throws -> [LocusUpload] {
        let modelContext = ModelContext(modelContainer)
        let descriptor = FetchDescriptor<Locus>(
            predicate: #Predicate { $0.needsSync },
            sortBy: [SortDescriptor(\.updatedAt)]
        )
        return try modelContext.fetch(descriptor)
            .filter {
                ($0.ownerUserId == nil || $0.ownerUserId == currentUserId) && scope.covers(
                    isShared: $0.isShared,
                    isDeleted: $0.deletedAt != nil,
                    isOnServer: $0.serverUpdatedAt != nil
                )
            }
            .map {
                LocusUpload(
                    id: $0.id,
                    latitude: $0.latitude,
                    longitude: $0.longitude,
                    locationName: $0.locationName,
                    remoteAudioPath: $0.remoteAudioPath,
                    transcription: $0.transcription,
                    category: $0.categoryRawValue,
                    // The database refuses a shared note without a household.
                    isShared: $0.isShared && $0.householdId != nil,
                    householdId: $0.householdId,
                    isArchived: $0.isArchived,
                    createdAt: $0.createdAt,
                    updatedAt: $0.updatedAt,
                    deletedAt: $0.deletedAt
                )
            }
    }

    /// Records the server's answer to `upload` by taking over the row it returned.
    ///
    /// If the note was edited while the request was in flight it stays marked as needing
    /// sync, so the newer edit goes out on the next pass.
    ///
    /// - Parameter keepingText: The text in `upload` was the user's edit. If a newer edit
    ///   from elsewhere won, both texts are kept in the note.
    /// - Returns: Nil if the note no longer exists here.
    func didUpload(_ upload: LocusUpload, saved: RemoteLocus, keepingText: Bool = false) throws -> MergeResult? {
        let modelContext = ModelContext(modelContainer)
        guard let locus = try Self.locus(withID: upload.id, in: modelContext) else { return nil }
        var result = MergeResult()
        locus.ownerUserId = saved.ownerUserId
        locus.isFromHousehold = false

        if locus.updatedAt != upload.updatedAt {
            // At least this much is known to the server, so a delete needs a tombstone.
            locus.serverUpdatedAt = saved.updatedAt
            locus.syncStatus = .modified
        } else if saved.deletedAt != nil {
            remove(locus, into: &result)
        } else {
            apply(saved, to: locus, isAnswer: true, into: &result)
            if upload.remoteAudioPath != nil, saved.remoteAudioPath == nil {
                // Someone else's newer edit won before the server knew about the recording.
                locus.markChangedLocally()
            }
            if keepingText,
               let both = EditedTranscriptions.combine(winner: saved.transcription, loser: upload.transcription) {
                locus.transcription = InputSanitizer.sanitizeTranscription(both)
                locus.markChangedLocally()
            }
        }
        result.needsAnotherPush = locus.deletedAt == nil && locus.needsSync
        try Self.save(modelContext)
        return result
    }

    /// How often a merge starts over because the user edited a note it was changing.
    private static let mergeAttempts = 3

    /// Applies server rows. A note with local changes keeps them; pushing those first is
    /// what settles a conflict.
    ///
    /// The user can edit a note on the main context while this runs. Just before saving,
    /// every note it changed is read again from the store, and if one has been edited
    /// meanwhile the merge starts over without it, so the save cannot overwrite the edit.
    ///
    /// - Parameter beforeCheck: Test seam, run after the rows are applied and before they
    ///   are checked: where a concurrent edit lands.
    func merge(
        _ remoteLoci: [RemoteLocus],
        currentUserId: UUID,
        beforeCheck: @Sendable () throws -> Void = {}
    ) throws -> MergeResult {
        var editedMeanwhile: Set<UUID> = []
        for _ in 0..<Self.mergeAttempts {
            let modelContext = ModelContext(modelContainer)
            let (result, touched) = try applyRows(
                remoteLoci, currentUserId: currentUserId, skipping: editedMeanwhile, in: modelContext
            )
            try beforeCheck()
            let conflicts = try editedSince(touched)
                .union(editedMeanwhile)
            guard conflicts != editedMeanwhile else {
                try Self.save(modelContext)
                return result
            }
            modelContext.rollback()
            editedMeanwhile = conflicts
        }
        // Still being edited. Those notes wait for the next pass, which pushes them first.
        let modelContext = ModelContext(modelContainer)
        let (result, _) = try applyRows(
            remoteLoci, currentUserId: currentUserId, skipping: editedMeanwhile, in: modelContext
        )
        try Self.save(modelContext)
        return result
    }

    /// Which of these notes were edited locally after they were read, from a fresh context
    /// so that what the main context has saved is seen.
    ///
    /// - Parameter touched: Each changed note's `updatedAt` as the merge read it.
    private func editedSince(_ touched: [UUID: Date]) throws -> Set<UUID> {
        guard !touched.isEmpty else { return [] }
        let modelContext = ModelContext(modelContainer)
        var edited: Set<UUID> = []
        for (id, readAt) in touched {
            // A note deleted meanwhile is gone either way.
            guard let now = try Self.locus(withID: id, in: modelContext) else { continue }
            if now.needsSync || now.updatedAt != readAt {
                edited.insert(id)
            }
        }
        return edited
    }

    /// The body of `merge`, unsaved.
    ///
    /// - Returns: What it did, and the `updatedAt` it read for every existing note it changed.
    private func applyRows(
        _ remoteLoci: [RemoteLocus],
        currentUserId: UUID,
        skipping: Set<UUID>,
        in modelContext: ModelContext
    ) throws -> (MergeResult, touched: [UUID: Date]) {
        var result = MergeResult()
        var touched: [UUID: Date] = [:]

        for remote in remoteLoci where !skipping.contains(remote.id) {
            guard let existing = try Self.locus(withID: remote.id, in: modelContext) else {
                if remote.deletedAt == nil {
                    let locus = Self.makeLocus(from: remote)
                    locus.isFromHousehold = remote.ownerUserId != currentUserId
                    modelContext.insert(locus)
                    result.changedCount += 1
                }
                continue
            }
            guard !existing.needsSync else { continue }

            if remote.deletedAt != nil {
                touched[existing.id] = touched[existing.id] ?? existing.updatedAt
                remove(existing, into: &result)
            } else if existing.serverUpdatedAt.map({ $0 < remote.updatedAt }) ?? true {
                touched[existing.id] = touched[existing.id] ?? existing.updatedAt
                // Passes overlap, so most rows of a small one have been seen before.
                apply(remote, to: existing, into: &result)
                // Someone else's that was here already keeps what it had: it may have been
                // recorded on this phone.
                if remote.ownerUserId == currentUserId {
                    existing.isFromHousehold = false
                }
            }
        }

        return (result, touched)
    }

    private func remove(_ locus: Locus, into result: inout MergeResult) {
        result.changedCount += 1
        if !locus.audioFileURL.isEmpty {
            result.orphanedAudio.append(locus.audioFileURL)
        }
        locus.modelContext?.delete(locus)
    }

    /// - Parameter isAnswer: `remote` is what the server returned for an upload of this
    ///   very note. It is newer than what was here and otherwise the same, which says
    ///   nothing about the recording.
    private func apply(
        _ remote: RemoteLocus, to locus: Locus, isAnswer: Bool = false, into result: inout MergeResult
    ) {
        let isVisiblyDifferent = locus.latitude != remote.latitude
            || locus.longitude != remote.longitude
            || locus.locationName != remote.locationName
            || locus.transcription != remote.transcription
            || locus.categoryRawValue != remote.category.lowercased()
            || locus.isShared != remote.isShared
            || locus.householdId != remote.householdId
            || locus.createdByName != remote.createdByName
            || locus.isArchived != remote.isArchived
            || locus.deletedAt != nil
        // A new recording comes with a new text. If nothing at all looks different, the
        // recording is what changed. In an answer, only a different text means that an
        // edit from elsewhere won.
        let isUpdate = locus.serverUpdatedAt.map { $0 < remote.updatedAt } ?? false
        if isUpdate, locus.remoteAudioPath != nil, remote.remoteAudioPath != nil,
           locus.transcription != remote.transcription || (!isAnswer && !isVisiblyDifferent) {
            result.staleAudio.insert(locus.id)
        }
        if isVisiblyDifferent || locus.remoteAudioPath != remote.remoteAudioPath {
            result.changedCount += 1
        }
        Self.update(locus, from: remote)
    }

    private static func makeLocus(from remote: RemoteLocus) -> Locus {
        let locus = Locus(
            id: remote.id,
            latitude: remote.latitude,
            longitude: remote.longitude,
            audioFileURL: "",
            transcription: remote.transcription,
            createdAt: remote.createdAt
        )
        update(locus, from: remote)
        return locus
    }

    private static func update(_ locus: Locus, from remote: RemoteLocus) {
        // A file without a storage path is a recording the server does not have yet.
        // Taking over a path here would keep it from ever being uploaded.
        let hasUnsentAudio = locus.remoteAudioPath == nil && !locus.audioFileURL.isEmpty
        if !hasUnsentAudio, let path = remote.remoteAudioPath {
            locus.remoteAudioPath = path
        }
        locus.ownerUserId = remote.ownerUserId
        locus.householdId = remote.householdId
        locus.latitude = remote.latitude
        locus.longitude = remote.longitude
        locus.locationName = remote.locationName
        locus.transcription = remote.transcription
        locus.categoryRawValue = remote.category.lowercased()
        locus.isShared = remote.isShared
        locus.createdByName = remote.createdByName
        locus.isArchived = remote.isArchived
        locus.updatedAt = remote.updatedAt
        locus.deletedAt = nil
        locus.markSynced(serverUpdatedAt: remote.updatedAt)
    }

    // MARK: - Households

    /// Brings the notes in line with the households the user belongs to: notes received
    /// from other people go, and the user's own stop being shared with a household they left.
    ///
    /// What another account recorded on this phone stays as it is, for when it is back.
    ///
    /// Nothing is marked for sync. The server has done the same on its side.
    func applyMembership(currentUserId: UUID, householdIds: [UUID]) throws -> MergeResult {
        let modelContext = ModelContext(modelContainer)
        var result = MergeResult()
        for locus in try modelContext.fetch(FetchDescriptor<Locus>()) {
            let isInHousehold = locus.householdId.map(householdIds.contains) ?? false
            guard !isInHousehold else { continue }

            if locus.ownerUserId == nil || locus.ownerUserId == currentUserId {
                guard locus.isShared || locus.householdId != nil else { continue }
                stopSharing(locus)
                result.changedCount += 1
            } else if locus.isFromHousehold {
                // Other people's notes are read-only, so unsent changes or an unsent
                // recording come from the author, who has used this phone too. Keep those.
                guard !locus.hasUnsentWork else { continue }
                remove(locus, into: &result)
            }
        }
        try Self.save(modelContext)
        return result
    }

    /// Removes received notes that other people no longer share with `householdId`.
    ///
    /// - Parameter sharedIds: Every note shared with it, from a complete, successful fetch.
    func reconcileShared(
        householdId: UUID,
        sharedIds: Set<UUID>,
        currentUserId: UUID
    ) throws -> MergeResult {
        let modelContext = ModelContext(modelContainer)
        let descriptor = FetchDescriptor<Locus>(predicate: #Predicate { $0.householdId == householdId })
        var result = MergeResult()
        for locus in try modelContext.fetch(descriptor) {
            guard locus.isFromHousehold, !locus.isWritten(by: currentUserId),
                  !sharedIds.contains(locus.id), !locus.needsSync else { continue }
            remove(locus, into: &result)
        }
        try Self.save(modelContext)
        return result
    }

    /// The household a note is shared with, or nil if it is not shared any more.
    func sharedHousehold(ofNoteWithID id: UUID) throws -> UUID? {
        let modelContext = ModelContext(modelContainer)
        guard let locus = try Self.locus(withID: id, in: modelContext), locus.isShared, locus.deletedAt == nil else { return nil }
        return locus.householdId
    }

    /// The server says the author is not in the note's household.
    func stopSharing(noteWithID id: UUID) throws {
        let modelContext = ModelContext(modelContainer)
        guard let locus = try Self.locus(withID: id, in: modelContext) else { return }
        stopSharing(locus)
        try Self.save(modelContext)
    }

    private func stopSharing(_ locus: Locus) {
        locus.isShared = false
        locus.householdId = nil
        locus.createdByName = nil
    }

    // MARK: - Audio

    /// The user's own recordings that the server does not have.
    func audioToUpload(currentUserId: UUID, scope: SyncScope = .everything) throws -> [LocusAudio] {
        let modelContext = ModelContext(modelContainer)
        let descriptor = FetchDescriptor<Locus>(
            predicate: #Predicate { $0.remoteAudioPath == nil && $0.deletedAt == nil }
        )
        return try modelContext.fetch(descriptor)
            // The row has to exist on the server before its audio is worth sending.
            .filter {
                $0.ownerUserId == currentUserId && $0.serverUpdatedAt != nil && !$0.audioFileURL.isEmpty
                    && (scope == .everything || (scope == .shared && $0.isShared))
            }
            .map { LocusAudio(locusId: $0.id, fileName: $0.audioFileURL, remotePath: nil) }
    }

    /// Recordings the server has and this device may not. Leaves out private notes of
    /// another account, whose recordings this one cannot read.
    ///
    /// - Parameter includingArchived: Left out by a normal pass, because archived recordings
    ///   are what `AudioCacheManager` evicts to stay under its limit. They are downloaded
    ///   when the note is played or the notes are exported.
    func remoteAudio(currentUserId: UUID, includingArchived: Bool = false) throws -> [LocusAudio] {
        let modelContext = ModelContext(modelContainer)
        let descriptor = FetchDescriptor<Locus>(
            predicate: #Predicate {
                $0.remoteAudioPath != nil && $0.deletedAt == nil && (includingArchived || !$0.isArchived)
            }
        )
        return try modelContext.fetch(descriptor)
            .filter { $0.isWritten(by: currentUserId) || $0.isShared }
            .map { LocusAudio(locusId: $0.id, fileName: $0.audioFileURL, remotePath: $0.remoteAudioPath) }
    }

    /// The server's copy of one note's recording. Nil when it has none.
    func remoteAudio(ofNoteWithID id: UUID) throws -> LocusAudio? {
        let modelContext = ModelContext(modelContainer)
        guard let locus = try Self.locus(withID: id, in: modelContext), locus.remoteAudioPath != nil,
              locus.deletedAt == nil else { return nil }
        return LocusAudio(locusId: locus.id, fileName: locus.audioFileURL, remotePath: locus.remoteAudioPath)
    }

    /// Records an uploaded recording. The path is part of the row, so the row syncs again,
    /// but as the same edit: a newer one made elsewhere must still win.
    ///
    /// - Parameter fileName: The file that was sent. If the user re-recorded meanwhile,
    ///   nothing is recorded and the new file goes out on the next pass.
    func didUploadAudio(for locusId: UUID, fileName: String, remotePath: String) throws {
        let modelContext = ModelContext(modelContainer)
        guard let locus = try Self.locus(withID: locusId, in: modelContext), locus.audioFileURL == fileName else { return }
        locus.remoteAudioPath = remotePath
        locus.needsSync = true
        locus.syncStatus = .modified
        try Self.save(modelContext)
    }

    enum DownloadResult: Equatable, Sendable {
        /// The note is gone or now has different audio.
        case unwanted
        /// Carries the file the download replaced, if it has a different name.
        case saved(replacing: String?)
    }

    /// Points a note at a recording that was just downloaded. Not a change to sync.
    func didDownloadAudio(for locusId: UUID, remotePath: String, fileName: String) throws -> DownloadResult {
        let modelContext = ModelContext(modelContainer)
        guard let locus = try Self.locus(withID: locusId, in: modelContext), locus.remoteAudioPath == remotePath else { return .unwanted }
        let previous = locus.audioFileURL
        locus.audioFileURL = fileName
        try Self.save(modelContext)
        return .saved(replacing: previous.isEmpty || previous == fileName ? nil : previous)
    }

    // MARK: - Helpers

    private static func locus(withID id: UUID, in modelContext: ModelContext) throws -> Locus? {
        var descriptor = FetchDescriptor<Locus>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try modelContext.fetch(descriptor).first
    }

    private static func save(_ modelContext: ModelContext) throws {
        do {
            try modelContext.save()
        } catch {
            modelContext.rollback()
            throw error
        }
    }
}
