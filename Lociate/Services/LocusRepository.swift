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
/// - Notes other people share are read-only. One recorded on this phone by another account
///   can be changed here, but only its author can share it.
/// - A shared note always names its household and its author. `isShared` is set nowhere
///   else outside the models and sync.
@MainActor
struct LocusRepository {
    private let modelContext: ModelContext
    private let documentsDirectory: URL
    private let currentUserId: UUID?
    private let authorId: UUID?
    private let editedTranscriptions: EditedTranscriptions
    /// Injected so tests can make a save fail.
    private let save: @MainActor (ModelContext) throws -> Void

    /// - Parameters:
    ///   - currentUserId: Whose notes can be changed. Still the last user after signing out.
    ///   - authorId: Who new notes belong to. Nil when nobody is signed in.
    init(
        modelContext: ModelContext,
        documentsDirectory: URL = .documentsDirectory,
        currentUserId: @MainActor () -> UUID? = { ProfileService.shared.currentUserId },
        authorId: @MainActor () -> UUID? = { ProfileService.shared.signedInUserId },
        defaults: UserDefaults = .standard,
        save: @escaping @MainActor (ModelContext) throws -> Void = { try $0.save() }
    ) {
        self.modelContext = modelContext
        self.documentsDirectory = documentsDirectory
        self.currentUserId = currentUserId()
        self.authorId = authorId()
        editedTranscriptions = EditedTranscriptions(defaults: defaults)
        self.save = save
    }

    enum RepositoryError: Error {
        /// Someone else shares the note, or it would be shared from the wrong account.
        case readOnly
    }

    private func requireWritable(_ loci: [Locus]) throws {
        guard loci.allSatisfy({ $0.isEditable(by: currentUserId) }) else { throw RepositoryError.readOnly }
    }

    /// Sync sends only the user's own notes, so on another account's this would say
    /// something about sharing that never comes true.
    private func requireAuthor(of locus: Locus, for sharing: Sharing) throws {
        guard sharing == .unchanged || locus.isWritten(by: currentUserId) else { throw RepositoryError.readOnly }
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
    nonisolated static func audioURL(for fileName: String, in documentsDirectory: URL = .documentsDirectory) -> URL? {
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

    func create(_ locus: Locus, sharing: Sharing = .off) throws {
        set(sharing, on: locus)
        // Another account that signs in on this phone must not take it for its own.
        locus.ownerUserId = authorId
        locus.needsSync = true
        modelContext.insert(locus)
        try commit()
    }

    // MARK: - Edit

    func apply(_ edit: Edit, to locus: Locus) throws {
        try requireAuthor(of: locus, for: edit.sharing)
        try change([locus]) {
            locus.category = edit.category
            setTranscription(edit.transcription, on: locus)
            set(edit.sharing, on: locus)
            locus.markChangedLocally()
        }
    }

    private func setTranscription(_ text: String, on locus: Locus) {
        let text = InputSanitizer.sanitizeTranscription(text)
        guard text != locus.transcription else { return }
        locus.transcription = text
        editedTranscriptions.insert(locus.id)
    }

    func setSharing(_ sharing: Sharing, for locus: Locus) throws {
        guard sharing != .unchanged else { return }
        try requireAuthor(of: locus, for: sharing)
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
            let name = InputSanitizer.sanitizeDisplayName(createdByName)
            locus.isShared = true
            locus.householdId = householdId
            locus.createdByName = name.isEmpty ? String(localized: "User") : name
        }
    }

    /// Fills in the place name when geocoding finishes after the note was saved.
    func setLocationName(_ name: String, forLocusWithID id: UUID) throws {
        var descriptor = FetchDescriptor<Locus>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        guard let locus = try modelContext.fetch(descriptor).first, locus.deletedAt == nil,
              locus.isEditable(by: currentUserId) else { return }
        try change([locus]) {
            locus.locationName = name
            locus.markChangedLocally()
        }
    }

    /// Swaps in a new recording. The old file goes only after the note points at the new one.
    ///
    /// The category and sharing chosen in the same sheet are saved with it, so that the
    /// new recording is never shared with someone the user has just taken it from.
    func replaceAudio(
        of locus: Locus,
        with newFileURL: URL,
        transcription: String,
        category: LocusCategory? = nil,
        sharing: Sharing = .unchanged
    ) throws {
        try requireAuthor(of: locus, for: sharing)
        let oldURL = audioURL(for: locus)
        try change([locus]) {
            locus.audioFileURL = newFileURL.lastPathComponent
            setTranscription(transcription, on: locus)
            if let category {
                locus.category = category
            }
            set(sharing, on: locus)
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
        // Before the filter below, which would let one of someone else's through.
        try requireWritable(loci)
        catchUpWithSync(loci)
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
        try requireWritable(loci)
        catchUpWithSync(loci)
        let before = loci.map(LocusSnapshot.init)
        changes()
        do {
            try commit()
        } catch {
            zip(loci, before).forEach { locus, snapshot in snapshot.restore(to: locus) }
            throw error
        }
    }

    /// Takes over what sync has just stored about `loci`.
    ///
    /// Sync saves through its own context, and this one hears of it a moment later. Until
    /// then a note here still looks as if the server had never seen it, so deleting it
    /// would leave the server's copy behind. Saving first also matters: setting a field to
    /// the value this context already believes it has is not written.
    private func catchUpWithSync(_ loci: [Locus]) {
        let stored = ModelContext(modelContext.container)
        var isBehind = false
        for locus in loci where !locus.hasChanges {
            let id = locus.id
            var descriptor = FetchDescriptor<Locus>(predicate: #Predicate { $0.id == id })
            descriptor.fetchLimit = 1
            guard let saved = try? stored.fetch(descriptor).first,
                  saved.serverUpdatedAt != locus.serverUpdatedAt
                  || saved.remoteAudioPath != locus.remoteAudioPath
                  || saved.needsSync != locus.needsSync else { continue }
            isBehind = true
            locus.ownerUserId = saved.ownerUserId
            locus.isFromHousehold = saved.isFromHousehold
            locus.serverUpdatedAt = saved.serverUpdatedAt
            locus.updatedAt = max(locus.updatedAt, saved.updatedAt)
            locus.remoteAudioPath = saved.remoteAudioPath
            locus.syncStatusRawValue = saved.syncStatusRawValue
            locus.needsSync = saved.needsSync
        }
        guard isBehind else { return }
        // If this fails, so will the change that follows, and that one is reported.
        try? modelContext.save()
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

extension Locus {
    /// Whether the user of this phone wrote the note.
    @MainActor
    var isMine: Bool {
        isWritten(by: ProfileService.shared.currentUserId)
    }

    /// Whether someone else shares the note with the user of this phone.
    @MainActor
    var isReadOnly: Bool {
        !isEditable(by: ProfileService.shared.currentUserId)
    }

    /// Recorded here by an account that has signed out. It can be changed on this phone,
    /// but only that account can share it or send it to the server.
    @MainActor
    var isFromAnotherAccount: Bool {
        !isMine && !isReadOnly
    }

    /// Whether to say that the note is shared. Another account's sharing is not the user's
    /// to see to, and may be with a household they are not in.
    @MainActor
    var showsSharing: Bool {
        isShared && !isFromAnotherAccount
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
