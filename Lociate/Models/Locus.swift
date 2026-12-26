import CoreLocation
import Foundation
import SwiftData

@Model
final class Locus {
    @Attribute(.unique) var id: UUID
    var latitude: Double
    var longitude: Double
    var locationName: String?
    var audioFileURL: String
    var transcription: String
    var categoryRawValue: String
    var isShared: Bool
    var createdByName: String?
    var householdId: UUID?
    var createdAt: Date
    var updatedAt: Date
    var isArchived: Bool
    var syncStatusRawValue: String

    // Added in LociateSchemaV2. Each one needs a default (or to be optional) so an
    // existing store can migrate.

    /// `public.users.id` of the author, as the server reports it. Nil until the note has
    /// synced once, which for a note made on this device means "mine".
    var ownerUserId: UUID?
    /// Set when a synced note is deleted: the row stays until the server has been told.
    var deletedAt: Date?
    /// The server's `updated_at` for the version last exchanged. Nil if never synced.
    var serverUpdatedAt: Date?
    /// Storage object path, `<owner user id>/<locus id>.m4a`. Nil until uploaded.
    var remoteAudioPath: String?
    /// True while there are local changes the server has not accepted.
    var needsSync: Bool = true

    // Added in LociateSchemaV3.

    /// True for a note that another household member's sharing brought to this phone. It
    /// leaves again with the sharing. A note recorded here by an account that has since
    /// signed out does not have it, and stays.
    var isFromHousehold: Bool = false

    var category: LocusCategory {
        get { LocusCategory(rawValue: categoryRawValue) ?? .general }
        set { categoryRawValue = newValue.rawValue }
    }

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    var syncStatus: SyncStatus {
        get { SyncStatus(rawValue: syncStatusRawValue) ?? .pending }
        set { syncStatusRawValue = newValue.rawValue }
    }

    init(
        id: UUID = UUID(),
        latitude: Double,
        longitude: Double,
        locationName: String? = nil,
        audioFileURL: String,
        transcription: String = "",
        category: LocusCategory = .general,
        isShared: Bool = false,
        createdByName: String? = nil,
        householdId: UUID? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        isArchived: Bool = false,
        syncStatus: SyncStatus = .pending
    ) {
        self.id = id
        self.latitude = latitude
        self.longitude = longitude
        self.locationName = locationName
        self.audioFileURL = audioFileURL
        self.transcription = transcription
        self.categoryRawValue = category.rawValue
        self.isShared = isShared
        self.createdByName = createdByName
        self.householdId = householdId
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.isArchived = isArchived
        self.syncStatusRawValue = syncStatus.rawValue
        self.needsSync = syncStatus != .synced
    }

    /// Whether the server has ever seen this note. If not, deleting it is purely local.
    var hasReachedServer: Bool {
        serverUpdatedAt != nil || remoteAudioPath != nil || syncStatus != .pending
    }

    /// Whether this phone has something of the note that the server does not: a change, a
    /// deletion or the recording.
    var hasUnsentWork: Bool {
        needsSync || (remoteAudioPath == nil && !audioFileURL.isEmpty)
    }

    /// Whether the user wrote this note. Only the author can share it, and only the
    /// author's account sends it to the server.
    ///
    /// - Parameter userId: The user's `public.users.id`.
    func isWritten(by userId: UUID?) -> Bool {
        ownerUserId == nil || ownerUserId == userId
    }

    /// Whether the user can change this note. One received from someone else is read-only.
    /// One that another account recorded on this phone is not.
    ///
    /// - Parameter userId: The user's `public.users.id`.
    func isEditable(by userId: UUID?) -> Bool {
        isWritten(by: userId) || !isFromHousehold
    }

    /// Records a local change. Every edit goes through `LocusRepository`, which calls this.
    ///
    /// Always later than the version it changes, even when this device's clock runs slow.
    /// The server drops edits that look older than what it has.
    func markChangedLocally(at date: Date = Date()) {
        updatedAt = max(date, updatedAt.addingTimeInterval(0.001))
        needsSync = true
        if syncStatus == .synced {
            syncStatus = .modified
        }
    }

    /// Records that the server now has this version.
    func markSynced(serverUpdatedAt: Date?) {
        needsSync = false
        syncStatus = .synced
        if let serverUpdatedAt {
            self.serverUpdatedAt = serverUpdatedAt
        }
    }
}

enum SyncStatus: String, Codable {
    case pending
    case synced
    case modified
    case conflicted
}
