import Foundation
import SwiftData

/// The store as it shipped before sync fields existed.
///
/// `Locus` is frozen here exactly as it was, because SwiftData identifies a store by
/// hashing its entities and an edited copy would no longer match. The other four models
/// have not changed since, so all versions share the live classes. Before changing one
/// of those, freeze its old shape here first and add a V4.
enum LociateSchemaV1: VersionedSchema {
    static let versionIdentifier = Schema.Version(1, 0, 0)

    static var models: [any PersistentModel.Type] {
        [
            LociateSchemaV1.Locus.self,
            Household.self,
            HouseholdMember.self,
            UserProfile.self,
            AuditLogEntry.self,
        ]
    }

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

        init(id: UUID, latitude: Double, longitude: Double, audioFileURL: String, transcription: String) {
            self.id = id
            self.latitude = latitude
            self.longitude = longitude
            self.audioFileURL = audioFileURL
            self.transcription = transcription
            self.categoryRawValue = "general"
            self.isShared = false
            self.createdAt = Date()
            self.updatedAt = Date()
            self.isArchived = false
            self.syncStatusRawValue = "pending"
        }
    }
}

/// Adds owner, tombstone, server timestamp, remote audio path and dirty flag to `Locus`.
enum LociateSchemaV2: VersionedSchema {
    static let versionIdentifier = Schema.Version(2, 0, 0)

    static var models: [any PersistentModel.Type] {
        [
            LociateSchemaV2.Locus.self,
            Household.self,
            HouseholdMember.self,
            UserProfile.self,
            AuditLogEntry.self,
        ]
    }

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
        var ownerUserId: UUID?
        var deletedAt: Date?
        var serverUpdatedAt: Date?
        var remoteAudioPath: String?
        var needsSync: Bool = true

        init(id: UUID, latitude: Double, longitude: Double, audioFileURL: String, transcription: String) {
            self.id = id
            self.latitude = latitude
            self.longitude = longitude
            self.audioFileURL = audioFileURL
            self.transcription = transcription
            self.categoryRawValue = "general"
            self.isShared = false
            self.createdAt = Date()
            self.updatedAt = Date()
            self.isArchived = false
            self.syncStatusRawValue = "pending"
        }
    }
}

/// Adds `isFromHousehold` to `Locus`, which tells a note that someone shares from one that
/// another account recorded on this phone.
enum LociateSchemaV3: VersionedSchema {
    static let versionIdentifier = Schema.Version(3, 0, 0)

    static var models: [any PersistentModel.Type] {
        [
            Locus.self,
            Household.self,
            HouseholdMember.self,
            UserProfile.self,
            AuditLogEntry.self,
        ]
    }
}

enum LociateMigrationPlan: SchemaMigrationPlan {
    /// Written to the App Group once the app has opened the store at this version. The
    /// widget compares against it. Bump it with every new schema version.
    static let currentVersionLabel = "3.0.0"

    static var schemas: [any VersionedSchema.Type] {
        [LociateSchemaV1.self, LociateSchemaV2.self, LociateSchemaV3.self]
    }

    static var stages: [MigrationStage] {
        // Every added property is optional or has a default, so SwiftData fills them in.
        [
            .lightweight(fromVersion: LociateSchemaV1.self, toVersion: LociateSchemaV2.self),
            .custom(
                fromVersion: LociateSchemaV2.self,
                toVersion: LociateSchemaV3.self,
                willMigrate: nil,
                didMigrate: { markReceivedNotes(in: $0) }
            ),
        ]
    }

    /// Finds the notes that came from the household before there was a flag for it.
    ///
    /// A downloaded recording is named after its note and one made here is not. When in
    /// doubt a note counts as recorded here, because those are never removed.
    private static func markReceivedNotes(in context: ModelContext) {
        do {
            guard let me = try context.fetch(FetchDescriptor<UserProfile>()).first?.id else { return }
            for locus in try context.fetch(FetchDescriptor<Locus>()) {
                guard let owner = locus.ownerUserId, owner != me, locus.isShared,
                      locus.serverUpdatedAt != nil, !locus.needsSync,
                      locus.audioFileURL.isEmpty
                      || locus.audioFileURL.hasPrefix(locus.id.uuidString.lowercased()) else { continue }
                locus.isFromHousehold = true
            }
            try context.save()
        } catch {
            // Not worth refusing to open the notes. Unmarked ones just stay on the phone.
            context.rollback()
        }
    }
}
