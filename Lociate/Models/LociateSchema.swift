import Foundation
import SwiftData

/// The store as it shipped before sync fields existed.
///
/// `Locus` is frozen here exactly as it was, because SwiftData identifies a store by
/// hashing its entities and an edited copy would no longer match. The other four models
/// have not changed since, so both versions share the live classes. Before changing one
/// of those, freeze its old shape here first and add a V3.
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
    static let currentVersionLabel = "2.0.0"

    static var schemas: [any VersionedSchema.Type] {
        [LociateSchemaV1.self, LociateSchemaV2.self]
    }

    static var stages: [MigrationStage] {
        // Every added property is optional or has a default, so no custom step is needed.
        [.lightweight(fromVersion: LociateSchemaV1.self, toVersion: LociateSchemaV2.self)]
    }
}
