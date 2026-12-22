import Foundation
import os.log
import Supabase
import SwiftData

/// Pushes and pulls note rows. All store access goes through `SyncStore`; this class only
/// ever holds copies.
@MainActor
@Observable
final class SyncService {
    // MARK: - Published State

    private(set) var isSyncing = false
    private(set) var pendingCount = 0

    private let store: SyncStoreProvider
    private let supabase = SupabaseClientProvider.shared
    private let logger = Logger(subsystem: "app.lociate.ios", category: "Sync")

    /// Newest server `updated_at` seen, less an overlap for rows that committed out of
    /// order. Always a server time, never this device's clock.
    @ObservationIgnored private var cursor: Date?
    private static let cursorOverlap: TimeInterval = 60

    init(store: SyncStoreProvider) {
        self.store = store
    }

    // MARK: - Upload (US-074)

    /// Uploads every note with local changes, including deletions.
    func uploadPendingLoci() async {
        guard let userId = await CurrentUserLookup.userId(using: supabase) else { return }
        let store = await store.store()

        isSyncing = true
        defer { isSyncing = false }

        do {
            let uploads = try await store.pendingUploads(currentUserId: userId)
            pendingCount = uploads.count

            for upload in uploads {
                try Task.checkCancellation()
                do {
                    let saved = try await push(LocusUploadPayload(upload, userId: userId))
                    let stillExists = try await store.didUpload(
                        upload,
                        ownerUserId: userId,
                        serverUpdatedAt: ServerTimestamp.date(from: saved.updatedAt)
                    )
                    if !stillExists {
                        // Deleted here while the request was in flight, before this
                        // device knew the server had it. Take it back.
                        _ = try await push(LocusUploadPayload(upload, userId: userId, deletedAt: Date()))
                    }
                    pendingCount = max(0, pendingCount - 1)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    // Still marked as needing sync, so the next pass retries it.
                    logger.error("Upload failed: \(error.localizedDescription, privacy: .public)")
                }
            }
        } catch {
            logger.error("Upload pass stopped: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func push(_ payload: LocusUploadPayload) async throws -> LocusRemotePayload {
        let supabase = supabase
        return try await RetryHelper.withRetry(shouldRetry: RetryHelper.isTransientError) {
            try await supabase
                .from("loci")
                .upsert(payload, onConflict: "id")
                .select()
                .single()
                .execute()
                .value
        }
    }

    // MARK: - Download & Merge (US-075)

    /// Downloads notes changed since the last pass and merges them.
    func downloadRemoteLoci() async {
        guard await CurrentUserLookup.userId(using: supabase) != nil else { return }
        let store = await store.store()

        isSyncing = true
        defer { isSyncing = false }

        do {
            var query = supabase.from("loci").select()
            if let cursor {
                query = query.gte("updated_at", value: ServerTimestamp.string(from: cursor))
            }
            let request = query
            let rows: [LocusRemotePayload] = try await RetryHelper.withRetry(
                shouldRetry: RetryHelper.isTransientError
            ) {
                try await request.execute().value
            }

            let remoteLoci = rows.compactMap(\.remoteLocus)
            if remoteLoci.count < rows.count {
                logger.error("Skipped \(rows.count - remoteLoci.count) notes that could not be read")
            }

            let orphanedAudio = try await store.merge(remoteLoci)
            for fileName in orphanedAudio {
                if let url = LocusRepository.audioURL(for: fileName) {
                    try? FileManager.default.removeItem(at: url)
                }
            }

            if let newest = remoteLoci.map(\.updatedAt).max() {
                cursor = newest.addingTimeInterval(-Self.cursorOverlap)
            }

            // Trigger geofence refresh after download
            NotificationCenter.default.post(name: .locusDidCreate, object: nil)
        } catch {
            // Will retry on next sync cycle
            logger.error("Download failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}

// MARK: - Store Access

/// Creates the one `SyncStore` the sync services share.
@MainActor
final class SyncStoreProvider {
    private let task: Task<SyncStore, Never>

    init(container: ModelContainer) {
        // A model actor takes on the queue it is created on, so it must not be the main one.
        task = Task.detached { SyncStore(modelContainer: container) }
    }

    func store() async -> SyncStore {
        await task.value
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
        clientUpdatedAt = ServerTimestamp.string(from: deletedAt ?? upload.updatedAt)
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
