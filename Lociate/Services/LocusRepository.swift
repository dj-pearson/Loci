import Foundation
import SwiftData
import WidgetKit

/// Every change a user makes to a note goes through here.
///
/// The rules it exists to keep:
/// - Save first, touch files second. An audio file is removed only once the change that
///   makes it unnecessary is on disk.
/// - A failed save is rolled back. Otherwise the pending change would still be written by
///   SwiftData's autosave, after the user was told it failed.
/// - Every change marks the note as needing sync, and a synced note is deleted by
///   tombstone so the server and other devices can be told.
@MainActor
struct LocusRepository {
    private let modelContext: ModelContext
    private let documentsDirectory: URL
    /// Injected so tests can make a save fail.
    private let save: @MainActor (ModelContext) throws -> Void

    init(
        modelContext: ModelContext,
        documentsDirectory: URL = .documentsDirectory,
        save: @escaping @MainActor (ModelContext) throws -> Void = { try $0.save() }
    ) {
        self.modelContext = modelContext
        self.documentsDirectory = documentsDirectory
        self.save = save
    }

    /// The fields the edit sheet can change.
    struct Edit {
        var category: LocusCategory
        var transcription: String
        var sharing: Sharing
    }

    /// A shared note always says with which household and by whom.
    enum Sharing: Equatable {
        case unchanged
        case off
        case on(householdId: UUID, createdByName: String)

        /// Sharing with `household`, or off when `isShared` is false. Nil when there is
        /// no household to share with.
        @MainActor
        init?(isShared: Bool, household: Household?, author: UserProfile?) {
            guard isShared else {
                self = .off
                return
            }
            guard let household else { return nil }
            self = .on(
                householdId: household.id,
                createdByName: author?.displayName ?? String(localized: "User")
            )
        }
    }

    // MARK: - Files

    /// Where a note's recording lives. Only the file name is stored, because the path to
    /// the app's container changes on update; older rows may hold a full path.
    static func audioURL(for fileName: String, in documentsDirectory: URL = .documentsDirectory) -> URL? {
        let name = (fileName as NSString).lastPathComponent
        guard !name.isEmpty else { return nil }
        return documentsDirectory.appendingPathComponent(name)
    }

    func audioURL(for locus: Locus) -> URL? {
        Self.audioURL(for: locus.audioFileURL, in: documentsDirectory)
    }

    private func removeAudioFile(at url: URL?) {
        guard let url else { return }
        // If this fails the file is an orphan, which Clear Cache removes later.
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: - Create

    func create(_ locus: Locus) throws {
        locus.needsSync = true
        modelContext.insert(locus)
        try commit()
    }

    // MARK: - Edit

    func apply(_ edit: Edit, to locus: Locus) throws {
        try change([locus]) {
            locus.category = edit.category
            locus.transcription = InputSanitizer.sanitizeTranscription(edit.transcription)
            set(edit.sharing, on: locus)
            locus.markChangedLocally()
        }
    }

    func setSharing(_ sharing: Sharing, for locus: Locus) throws {
        guard sharing != .unchanged else { return }
        try change([locus]) {
            set(sharing, on: locus)
            locus.markChangedLocally()
        }
    }

    private func set(_ sharing: Sharing, on locus: Locus) {
        switch sharing {
        case .unchanged:
            break
        case .off:
            locus.isShared = false
            locus.householdId = nil
            locus.createdByName = nil
        case .on(let householdId, let createdByName):
            locus.isShared = true
            locus.householdId = householdId
            locus.createdByName = InputSanitizer.sanitizeDisplayName(createdByName)
        }
    }

    /// Fills in the place name when geocoding finishes after the note was saved.
    func setLocationName(_ name: String, forLocusWithID id: UUID) throws {
        var descriptor = FetchDescriptor<Locus>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        guard let locus = try modelContext.fetch(descriptor).first, locus.deletedAt == nil else { return }
        try change([locus]) {
            locus.locationName = name
            locus.markChangedLocally()
        }
    }

    /// Swaps in a new recording. The old file goes only after the note points at the new one.
    func replaceAudio(of locus: Locus, with newFileURL: URL, transcription: String) throws {
        let oldURL = audioURL(for: locus)
        try change([locus]) {
            locus.audioFileURL = newFileURL.lastPathComponent
            locus.transcription = InputSanitizer.sanitizeTranscription(transcription)
            // The uploaded object is the old recording.
            locus.remoteAudioPath = nil
            locus.markChangedLocally()
        }

        if oldURL?.lastPathComponent != newFileURL.lastPathComponent {
            removeAudioFile(at: oldURL)
        }
    }

    // MARK: - Archive

    func setArchived(_ isArchived: Bool, for loci: [Locus]) throws {
        let now = Date()
        try change(loci) {
            for locus in loci {
                locus.isArchived = isArchived
                locus.markChangedLocally(at: now)
            }
        }
    }

    // MARK: - Delete

    /// Deletes notes and their recordings.
    ///
    /// A note the server has seen stays as a tombstone, hidden from every query, until
    /// the deletion has been pushed. It keeps its household so co-members get it too.
    func delete(_ loci: [Locus]) throws {
        let audioURLs = loci.map(audioURL(for:))
        let now = Date()

        try change(loci.filter(\.hasReachedServer)) {
            for locus in loci {
                if locus.hasReachedServer {
                    locus.deletedAt = now
                    locus.markChangedLocally(at: now)
                } else {
                    modelContext.delete(locus)
                }
            }
        }

        audioURLs.forEach(removeAudioFile(at:))
    }

    // MARK: - Commit

    /// Makes `changes` and saves them. If the save fails, `loci` get their old values back.
    ///
    /// `ModelContext.rollback()` drops the pending change but leaves the new values on a
    /// model that is already in memory, so a retry would start from an edit that was never
    /// saved, and the screen would show it.
    private func change(_ loci: [Locus], _ changes: () -> Void) throws {
        let before = loci.map(LocusSnapshot.init)
        changes()
        do {
            try commit()
        } catch {
            zip(loci, before).forEach { locus, snapshot in snapshot.restore(to: locus) }
            throw error
        }
    }

    private func commit() throws {
        do {
            try save(modelContext)
        } catch {
            modelContext.rollback()
            CrashReportingService.capture(error, context: ["operation": "save_locus"])
            throw error
        }
        NotificationCenter.default.post(name: .lociDidChange, object: nil)
        WidgetCenter.shared.reloadAllTimelines()
    }
}

/// Every field `LocusRepository` can change, as it was before a change.
@MainActor
private struct LocusSnapshot {
    private let locationName: String?
    private let audioFileURL: String
    private let transcription: String
    private let categoryRawValue: String
    private let isShared: Bool
    private let createdByName: String?
    private let householdId: UUID?
    private let updatedAt: Date
    private let isArchived: Bool
    private let syncStatusRawValue: String
    private let deletedAt: Date?
    private let remoteAudioPath: String?
    private let needsSync: Bool

    init(_ locus: Locus) {
        locationName = locus.locationName
        audioFileURL = locus.audioFileURL
        transcription = locus.transcription
        categoryRawValue = locus.categoryRawValue
        isShared = locus.isShared
        createdByName = locus.createdByName
        householdId = locus.householdId
        updatedAt = locus.updatedAt
        isArchived = locus.isArchived
        syncStatusRawValue = locus.syncStatusRawValue
        deletedAt = locus.deletedAt
        remoteAudioPath = locus.remoteAudioPath
        needsSync = locus.needsSync
    }

    func restore(to locus: Locus) {
        locus.locationName = locationName
        locus.audioFileURL = audioFileURL
        locus.transcription = transcription
        locus.categoryRawValue = categoryRawValue
        locus.isShared = isShared
        locus.createdByName = createdByName
        locus.householdId = householdId
        locus.updatedAt = updatedAt
        locus.isArchived = isArchived
        locus.syncStatusRawValue = syncStatusRawValue
        locus.deletedAt = deletedAt
        locus.remoteAudioPath = remoteAudioPath
        locus.needsSync = needsSync
    }
}
