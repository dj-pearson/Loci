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
    let createdByName: String?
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

/// The sync code's own view of the store.
///
/// It runs on its own context and executor, so sync never touches the context the UI is
/// using. Only the plain values above cross over, never a `Locus`.
@ModelActor
actor SyncStore {
    // MARK: - Notes

    /// Notes with local changes, tombstones included. Notes written by someone else are
    /// read-only here and never uploaded.
    func pendingUploads(currentUserId: UUID) throws -> [LocusUpload] {
        let descriptor = FetchDescriptor<Locus>(
            predicate: #Predicate { $0.needsSync },
            sortBy: [SortDescriptor(\.updatedAt)]
        )
        return try modelContext.fetch(descriptor)
            .filter { $0.ownerUserId == nil || $0.ownerUserId == currentUserId }
            .map {
                LocusUpload(
                    id: $0.id,
                    latitude: $0.latitude,
                    longitude: $0.longitude,
                    locationName: $0.locationName,
                    remoteAudioPath: $0.remoteAudioPath,
                    transcription: $0.transcription,
                    category: $0.categoryRawValue,
                    isShared: $0.isShared,
                    householdId: $0.householdId,
                    createdByName: $0.createdByName,
                    isArchived: $0.isArchived,
                    createdAt: $0.createdAt,
                    updatedAt: $0.updatedAt,
                    deletedAt: $0.deletedAt
                )
            }
    }

    /// Records that `upload` reached the server.
    ///
    /// If the note was edited while the request was in flight it stays marked as needing
    /// sync, so the newer edit goes out on the next pass.
    ///
    /// - Returns: False if the note no longer exists here.
    func didUpload(_ upload: LocusUpload, ownerUserId: UUID, serverUpdatedAt: Date?) throws -> Bool {
        guard let locus = try locus(withID: upload.id) else { return false }
        locus.ownerUserId = ownerUserId

        if locus.updatedAt != upload.updatedAt {
            // At least this much is known to the server, so a delete needs a tombstone.
            locus.serverUpdatedAt = serverUpdatedAt ?? locus.serverUpdatedAt
            locus.syncStatus = .modified
        } else if locus.deletedAt != nil {
            modelContext.delete(locus)
        } else {
            locus.markSynced(serverUpdatedAt: serverUpdatedAt)
        }
        try save()
        return true
    }

    /// Applies server rows. A note with local changes keeps them; pushing those first is
    /// what settles a conflict.
    ///
    /// - Returns: File names of recordings that no longer belong to a note.
    func merge(_ remoteLoci: [RemoteLocus]) throws -> [String] {
        var orphanedAudio: [String] = []

        for remote in remoteLoci {
            let existing = try locus(withID: remote.id)

            if remote.deletedAt != nil {
                if let existing, !existing.needsSync {
                    orphanedAudio.append(existing.audioFileURL)
                    modelContext.delete(existing)
                }
                continue
            }

            guard let existing else {
                modelContext.insert(Self.makeLocus(from: remote))
                continue
            }
            guard !existing.needsSync else { continue }

            Self.update(existing, from: remote)
        }

        try save()
        return orphanedAudio.filter { !$0.isEmpty }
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
        locus.ownerUserId = remote.ownerUserId
        locus.householdId = remote.householdId
        locus.latitude = remote.latitude
        locus.longitude = remote.longitude
        locus.locationName = remote.locationName
        locus.remoteAudioPath = remote.remoteAudioPath
        locus.transcription = remote.transcription
        locus.categoryRawValue = remote.category.lowercased()
        locus.isShared = remote.isShared
        locus.createdByName = remote.createdByName
        locus.isArchived = remote.isArchived
        locus.updatedAt = remote.updatedAt
        locus.markSynced(serverUpdatedAt: remote.updatedAt)
    }

    // MARK: - Audio

    /// The user's own recordings that the server does not have.
    func audioToUpload(currentUserId: UUID) throws -> [LocusAudio] {
        let descriptor = FetchDescriptor<Locus>(
            predicate: #Predicate { $0.remoteAudioPath == nil && $0.deletedAt == nil }
        )
        return try modelContext.fetch(descriptor)
            // The row has to exist on the server before its audio is worth sending.
            .filter { $0.ownerUserId == currentUserId && !$0.audioFileURL.isEmpty }
            .map { LocusAudio(locusId: $0.id, fileName: $0.audioFileURL, remotePath: nil) }
    }

    /// Recordings the server has and this device may not. Archived notes are left out:
    /// theirs are what `AudioCacheManager` evicts to stay under its limit.
    func remoteAudio() throws -> [LocusAudio] {
        let descriptor = FetchDescriptor<Locus>(
            predicate: #Predicate { $0.remoteAudioPath != nil && $0.deletedAt == nil && !$0.isArchived }
        )
        return try modelContext.fetch(descriptor)
            .map { LocusAudio(locusId: $0.id, fileName: $0.audioFileURL, remotePath: $0.remoteAudioPath) }
    }

    /// Records an uploaded recording. The path is part of the row, so the row syncs again.
    ///
    /// - Parameter fileName: The file that was sent. If the user re-recorded meanwhile,
    ///   nothing is recorded and the new file goes out on the next pass.
    func didUploadAudio(for locusId: UUID, fileName: String, remotePath: String) throws {
        guard let locus = try locus(withID: locusId), locus.audioFileURL == fileName else { return }
        locus.remoteAudioPath = remotePath
        locus.markChangedLocally()
        try save()
    }

    /// Points a note at a recording that was just downloaded. Not a change to sync.
    ///
    /// - Returns: False if the note is gone or now has different audio.
    func didDownloadAudio(for locusId: UUID, remotePath: String, fileName: String) throws -> Bool {
        guard let locus = try locus(withID: locusId), locus.remoteAudioPath == remotePath else { return false }
        locus.audioFileURL = fileName
        try save()
        return true
    }

    // MARK: - Helpers

    private func locus(withID id: UUID) throws -> Locus? {
        var descriptor = FetchDescriptor<Locus>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try modelContext.fetch(descriptor).first
    }

    private func save() throws {
        do {
            try modelContext.save()
        } catch {
            modelContext.rollback()
            throw error
        }
    }
}
