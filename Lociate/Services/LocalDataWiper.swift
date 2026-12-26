import Foundation
import SwiftData
import WidgetKit

/// Removes a user's data from this phone after their account has been deleted.
///
/// What goes: their notes, notes that belong to nobody, notes their household shared with
/// them, the recordings of all those, and their session, household, log and widget data.
/// Notes that another account recorded on this phone stay, with everything they need. If
/// there are none, nothing is left.
///
/// Each step runs even if an earlier one failed: the account is gone, so whatever can be
/// removed should be. The one exception is that nothing is removed on a guess. If the notes
/// cannot be read, the recordings stay until a later try can tell whose they are.
///
/// Every step can be repeated. The notes go first, and which files stay is always worked
/// out from the notes that are left.
@MainActor
struct LocalDataWiper {
    let container: ModelContainer
    var documentsDirectory: URL = .documentsDirectory
    var temporaryDirectory: URL = FileManager.default.temporaryDirectory
    var defaults: UserDefaults = .standard
    var widgetDefaults = UserDefaults(suiteName: ModelContainerConfiguration.appGroupIdentifier)
    var keychain = KeychainService.store

    /// - Parameters:
    ///   - isRetry: An earlier try did not finish. The phone may have been used since, so
    ///     what is newer than the deletion stays.
    ///   - isSomeoneElseSignedIn: The session, household, widget and received notes are
    ///     theirs by now.
    /// - Returns: Whether all of it is gone. If not, call this again later.
    @discardableResult
    func wipe(_ account: DeletedAccount, isRetry: Bool = false, isSomeoneElseSignedIn: Bool = false) -> Bool {
        let job = Job(account: account, isRetry: isRetry, isSomeoneElseSignedIn: isSomeoneElseSignedIn)
        var isComplete = true

        if let notes = sortNotes(job) {
            let areNotesGone = deleteRows(job, notes)
            let areFilesGone = deleteRecordings(job, notes)
            deleteNoteSettings(job, notes)
            isComplete = areNotesGone && areFilesGone
        } else {
            isComplete = false
        }

        AudioEncryptionService.cleanupTempFiles()
        DataExportService(temporaryDirectory: temporaryDirectory).deleteExports()
        defaults.removeObject(forKey: Self.pendingProfilePrefix + account.authId.uuidString)
        if !isSomeoneElseSignedIn {
            isComplete = deleteSession() && isComplete
        }

        // Refreshes geofences and pending alerts. Not a change to sync.
        NotificationCenter.default.post(
            name: .lociDidChange, object: nil, userInfo: [Notification.isFromSyncKey: true]
        )
        WidgetCenter.shared.reloadAllTimelines()
        return isComplete
    }

    private struct Job {
        let account: DeletedAccount
        let isRetry: Bool
        let isSomeoneElseSignedIn: Bool

        func removes(_ locus: Locus) -> Bool {
            guard let owner = locus.ownerUserId else {
                return !isRetry || locus.createdAt <= account.date
            }
            if isSomeoneElseSignedIn { return owner == account.userId }
            return locus.leaves(withAccountOf: account.userId)
        }
    }

    // MARK: - Notes

    private struct SortedNotes {
        var removed: Set<UUID> = []
        var kept: Set<UUID> = []
        /// Lowercase, because not every disk tells upper case from lower.
        var keptFileNames: Set<String> = []
    }

    /// Nil if the notes cannot be read.
    private func sortNotes(_ job: Job) -> SortedNotes? {
        do {
            // Its own context: the one the screens use may not have heard yet of what sync
            // stored a moment ago.
            try container.mainContext.save()
            var notes = SortedNotes()
            for locus in try ModelContext(container).fetch(FetchDescriptor<Locus>()) {
                if job.removes(locus) {
                    notes.removed.insert(locus.id)
                } else {
                    notes.kept.insert(locus.id)
                    notes.keptFileNames.insert((locus.audioFileURL as NSString).lastPathComponent.lowercased())
                }
            }
            return notes
        } catch {
            container.mainContext.rollback()
            CrashReportingService.capture(error, context: ["operation": "wipe_read_store"])
            return nil
        }
    }

    private func deleteRows(_ job: Job, _ notes: SortedNotes) -> Bool {
        let context = container.mainContext
        // With nobody else's notes here, no trace of another account is worth keeping.
        let isEverything = notes.kept.isEmpty && !job.isSomeoneElseSignedIn
        let account = job.account
        var isSaved = true
        do {
            try delete(Locus.self, in: context) { notes.removed.contains($0.id) }
            try delete(UserProfile.self, in: context) {
                isEverything || $0.authId == account.authId || $0.id == account.userId
            }
            try delete(AuditLogEntry.self, in: context) {
                isEverything || $0.emailHash == account.emailDigest
                    || (!job.isSomeoneElseSignedIn && $0.emailHash == SecurityAuditLogger.noAddress)
            }
            if !job.isSomeoneElseSignedIn {
                try delete(Household.self, in: context) { _ in true }
                try delete(HouseholdMember.self, in: context) { _ in true }
            }
            try context.save()
        } catch {
            context.rollback()
            CrashReportingService.capture(error, context: ["operation": "wipe_store"])
            isSaved = false
        }
        // Stores that would not open are renamed, and still hold the user's notes. Nothing
        // in them can be shown or played any more, whoever recorded it.
        for configuration in container.configurations {
            StoreFiles.deleteStoresSetAside(nextTo: configuration.url)
        }
        return isSaved
    }

    private func delete<T: PersistentModel>(
        _ type: T.Type, in context: ModelContext, where isRemoved: (T) -> Bool
    ) throws {
        for object in try context.fetch(FetchDescriptor<T>()) where isRemoved(object) {
            context.delete(object)
        }
    }

    // MARK: - Recordings

    /// Deletes every recording that does not belong to a note that stays, and then the key,
    /// if there is nothing left for it to open. The next recording gets a new one.
    private func deleteRecordings(_ job: Job, _ notes: SortedNotes) -> Bool {
        do {
            var problem: (any Error)?
            for file in try recordings() where !notes.keptFileNames.contains(file.lastPathComponent.lowercased()) {
                if job.isRetry, isNewer(file, than: job.account.date) { continue }
                do {
                    try FileManager.default.removeItem(at: file)
                } catch {
                    problem = error
                }
            }
            if let problem { throw problem }
            if try recordings().isEmpty {
                try keychain.delete(KeychainItemID(service: nil, account: KeychainService.audioEncryptionKey))
            }
            return true
        } catch {
            CrashReportingService.capture(error, context: ["operation": "wipe_recordings"])
            return false
        }
    }

    private func recordings() throws -> [URL] {
        // Earlier versions kept recordings in a folder of their own.
        try [documentsDirectory, documentsDirectory.appendingPathComponent("audio", isDirectory: true)]
            .filter { FileManager.default.fileExists(atPath: $0.path) }
            .flatMap { try FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) }
            .filter { AppConstants.Audio.allExtensions.contains($0.pathExtension) }
    }

    private func isNewer(_ file: URL, than date: Date) -> Bool {
        let values = try? file.resourceValues(forKeys: [.contentModificationDateKey])
        return values?.contentModificationDate.map { $0 > date } ?? false
    }

    // MARK: - Settings

    private static let editedTextPrefix = "loci_edited_transcription_"
    private static let pendingProfilePrefix = "loci_pending_profile_"

    /// What is remembered about notes from launch to launch. Choices about the app, such as
    /// quiet hours, stay.
    private func deleteNoteSettings(_ job: Job, _ notes: SortedNotes) {
        let isEverything = notes.kept.isEmpty && !job.isSomeoneElseSignedIn
        for key in defaults.dictionaryRepresentation().keys {
            if key.hasPrefix(Self.editedTextPrefix) {
                // Says that a note's text still has to be sent.
                let id = UUID(uuidString: String(key.dropFirst(Self.editedTextPrefix.count)))
                if let id, notes.kept.contains(id) { continue }
                defaults.removeObject(forKey: key)
            } else if isEverything, key.hasPrefix(Self.pendingProfilePrefix) {
                defaults.removeObject(forKey: key)
            }
        }

        AlertHistory(defaults: defaults).forgetAll(except: notes.kept)

        let drafts = RecordingDraftStore(defaults: defaults)
        if job.isRetry {
            for draft in drafts.all where draft.startedAt <= job.account.date {
                drafts.remove(fileName: draft.fileName)
            }
        } else {
            drafts.removeAll()
        }

        let syncStates = SyncStateStore(defaults: defaults)
        if !job.isSomeoneElseSignedIn {
            syncStates.forget(userId: job.account.userId, keepsOthers: !isEverything)
        }
    }

    /// What belongs to whoever is signed in, and to the phone's last place.
    private func deleteSession() -> Bool {
        for key in ["loci_geofence_last_place", "loci_account_link_purpose"] {
            defaults.removeObject(forKey: key)
        }
        for key in WidgetSettings.Key.allCases {
            widgetDefaults?.removeObject(forKey: key.rawValue)
        }
        do {
            try keychain.delete(KeychainItemID(service: KeychainService.authService, account: nil))
            return true
        } catch {
            CrashReportingService.capture(error, context: ["operation": "wipe_session"])
            return false
        }
    }

    // MARK: - Before deleting

    /// Whether another account's notes would still be here after the user's account is
    /// deleted, for the question that comes first.
    ///
    /// - Parameter userId: The user's `public.users.id`.
    static func hasNotesOfOthers(than userId: UUID?, in context: ModelContext) -> Bool {
        let descriptor = FetchDescriptor<Locus>(predicate: #Predicate { $0.deletedAt == nil })
        // If they cannot be read, do not promise that they will go.
        guard let loci = try? context.fetch(descriptor) else { return true }
        return loci.contains { !$0.leaves(withAccountOf: userId) }
    }
}

extension Locus {
    /// Whether the note goes when this user's account is deleted: it is theirs or nobody's,
    /// or someone shares it with their household.
    ///
    /// Received notes are read-only, so unsent work on one comes from its author, who has
    /// used this phone too. That one stays, as it does when the user leaves the household.
    func leaves(withAccountOf userId: UUID?) -> Bool {
        isWritten(by: userId) || (isFromHousehold && !hasUnsentWork)
    }
}
