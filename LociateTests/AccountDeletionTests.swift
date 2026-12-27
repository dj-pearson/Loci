import AVFoundation
import SwiftData
import XCTest

@testable import Lociate

/// US-292: Ben deletes his account on a phone that Ann has used too. Her notes stay, with
/// everything they need. His go, and so do nobody's and his household's.
final class AccountDeletionTests: XCTestCase {
    override func tearDown() {
        AudioEncryptionService.keyStoreForTesting = nil
        super.tearDown()
    }

    @MainActor
    private final class SharedPhone {
        let ann = UUID()
        let annAccount = UUID()
        let ben = UUID()
        let household = UUID()
        let container: ModelContainer
        let documents: URL
        let defaults: UserDefaults
        let widget: UserDefaults
        let keychain = FakeKeychain()
        let account: DeletedAccount

        var context: ModelContext { container.mainContext }
        let audioKey = KeychainItemID(service: nil, account: KeychainService.audioEncryptionKey)

        init() throws {
            container = try TestSupport.makeContainer()
            documents = try TestSupport.makeDirectory()
            defaults = try TestSupport.makeDefaults()
            widget = try TestSupport.makeDefaults()
            account = DeletedAccount(
                authId: UUID(), userId: ben,
                emailDigest: SecurityAuditLogger.digest(ofEmail: "ben@example.com"), date: Date()
            )
            // The recordings are encrypted with the very key the deletion may destroy.
            AudioEncryptionService.keyStoreForTesting = KeychainItemStore(backend: keychain)
        }

        var wiper: LocalDataWiper {
            LocalDataWiper(
                container: container,
                documentsDirectory: documents,
                temporaryDirectory: documents,
                defaults: defaults,
                widgetDefaults: widget,
                keychain: KeychainItemStore(backend: keychain)
            )
        }

        /// A note the server has, with half a second of a tone.
        @discardableResult
        func add(_ text: String, by owner: UUID?, isReceived: Bool = false, at date: Date = Date()) throws -> Locus {
            let id = UUID()
            let fileName = "locus_\(id.uuidString).m4a"
            try Self.writeTone(to: documents.appendingPathComponent(fileName))
            try AudioEncryptionService.encryptFile(at: documents.appendingPathComponent(fileName))
            let locus = Locus(
                id: id, latitude: 0.01, longitude: 0, audioFileURL: fileName, transcription: text,
                createdAt: date, updatedAt: date
            )
            locus.ownerUserId = owner
            locus.isFromHousehold = isReceived
            if owner != nil {
                locus.remoteAudioPath = "\(id).m4a"
                locus.markSynced(serverUpdatedAt: date)
            }
            context.insert(locus)
            try context.save()
            return locus
        }

        private static func writeTone(to url: URL) throws {
            let settings: [String: Any] = [
                AVFormatIDKey: AppConstants.Audio.formatID,
                AVSampleRateKey: AppConstants.Audio.sampleRate,
                AVNumberOfChannelsKey: AppConstants.Audio.numberOfChannels,
            ]
            let file = try AVAudioFile(forWriting: url, settings: settings)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 22_050))
            buffer.frameLength = 22_050
            let samples = try XCTUnwrap(buffer.floatChannelData?[0])
            for index in 0..<22_050 { samples[index] = sin(Float(index) * 0.06) * 0.5 }
            try file.write(from: buffer)
        }

        func texts() throws -> Set<String> {
            Set(try ModelContext(container).fetch(FetchDescriptor<Locus>()).map(\.transcription))
        }

        func recordings() throws -> Set<String> {
            Set(try FileManager.default.contentsOfDirectory(atPath: documents.path).filter { $0.hasSuffix(".m4a") })
        }

        func play(_ locus: Locus) -> Bool {
            let player = AudioPlayerService()
            defer { player.stop() }
            return player.load(url: documents.appendingPathComponent(locus.audioFileURL))
                && player.duration > 0.3 && player.playbackError == nil
        }
    }

    // MARK: - Whose notes go

    @MainActor
    func testAnotherAccountsNotesStayAndCanBePlayed() throws {
        let phone = try SharedPhone()
        let hers = try phone.add("Ann's", by: phone.ann)
        try phone.add("Ben's", by: phone.ben)
        try phone.add("nobody's", by: nil)
        try phone.add("from Ben's household", by: UUID(), isReceived: true)
        XCTAssertTrue(phone.play(hers))
        XCTAssertTrue(LocalDataWiper.hasNotesOfOthers(than: phone.ben, in: phone.context))

        XCTAssertTrue(phone.wiper.wipe(phone.account))

        XCTAssertEqual(try phone.texts(), ["Ann's"])
        XCTAssertEqual(try phone.recordings(), [hers.audioFileURL])
        XCTAssertNotNil(phone.keychain.items[phone.audioKey])
        XCTAssertTrue(phone.play(hers), "The key that opens it has to survive")
    }

    @MainActor
    func testWithNobodyElsesNotesNothingIsLeft() throws {
        let phone = try SharedPhone()
        try phone.add("Ben's", by: phone.ben)
        try phone.add("nobody's", by: nil)
        try phone.add("from Ben's household", by: UUID(), isReceived: true)
        phone.context.insert(UserProfile(id: phone.ann, authId: phone.annAccount, displayName: "Ann"))
        phone.context.insert(AuditLogEntry(eventType: .signInSuccess, emailHash: "somebody"))
        try phone.context.save()
        phone.defaults.set(Data([1]), forKey: "loci_pending_profile_\(phone.annAccount.uuidString)")
        SyncStateStore(defaults: phone.defaults).save(SyncState(userId: phone.ann))
        XCTAssertFalse(LocalDataWiper.hasNotesOfOthers(than: phone.ben, in: phone.context))

        XCTAssertTrue(phone.wiper.wipe(phone.account))

        XCTAssertEqual(try phone.texts(), [])
        XCTAssertEqual(try phone.recordings(), [])
        XCTAssertNil(phone.keychain.items[phone.audioKey])
        XCTAssertEqual(try phone.context.fetchCount(FetchDescriptor<UserProfile>()), 0)
        XCTAssertEqual(try phone.context.fetchCount(FetchDescriptor<AuditLogEntry>()), 0)
        XCTAssertNil(phone.defaults.data(forKey: "loci_pending_profile_\(phone.annAccount.uuidString)"))
        XCTAssertNil(phone.defaults.data(forKey: "loci_sync_state"))
    }

    // MARK: - What Ann had not sent yet

    @MainActor
    func testAnotherAccountsUnsentWorkIsKept() async throws {
        let phone = try SharedPhone()
        let edited = try phone.add("edited", by: phone.ann)
        edited.markChangedLocally()
        let deleted = try phone.add("deleted", by: phone.ann)
        deleted.deletedAt = Date()
        deleted.markChangedLocally()
        // Ben's household brought it here first, and then its author changed it here.
        let received = try phone.add("received, then edited by Ann", by: phone.ann, isReceived: true)
        received.markChangedLocally()
        try phone.add("Ben's", by: phone.ben).markChangedLocally()
        phone.context.insert(UserProfile(id: phone.ann, authId: phone.annAccount, displayName: "Ann"))
        phone.context.insert(UserProfile(id: phone.ben, authId: phone.account.authId, displayName: "Ben"))
        let annDigest = SecurityAuditLogger.digest(ofEmail: "ann@example.com")
        for digest in [annDigest, phone.account.emailDigest ?? "", SecurityAuditLogger.noAddress] {
            phone.context.insert(AuditLogEntry(eventType: .signInSuccess, emailHash: digest))
        }
        phone.context.insert(Household(name: "Smith", ownerId: phone.ben, inviteCode: "", inviteExpiresAt: .distantPast))
        try phone.context.save()

        let texts = EditedTranscriptions(defaults: phone.defaults)
        texts.insert(edited.id)
        texts.insert(UUID())
        let pending = [phone.annAccount, phone.account.authId].map { "loci_pending_profile_\($0.uuidString)" }
        for key in pending { phone.defaults.set(Data([1]), forKey: key) }
        var state = SyncState(userId: phone.ann)
        state.audioToRemove = ["ann/old.m4a"]
        state.sharedCursors = [phone.household: Date()]
        SyncStateStore(defaults: phone.defaults).save(state)

        XCTAssertTrue(phone.wiper.wipe(phone.account))

        let uploads = try await SyncStore(modelContainer: phone.container).pendingUploads(currentUserId: phone.ann)
        XCTAssertEqual(Set(uploads.map(\.id)), [edited.id, deleted.id, received.id])
        XCTAssertEqual(uploads.filter { $0.deletedAt != nil }.map(\.id), [deleted.id])
        XCTAssertEqual(try phone.texts().count, 3)
        XCTAssertTrue(texts.contains(edited.id))
        XCTAssertEqual(
            phone.defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix("loci_edited_transcription_") }.count, 1
        )
        XCTAssertNotNil(phone.defaults.data(forKey: pending[0]))
        XCTAssertNil(phone.defaults.data(forKey: pending[1]))

        let kept = SyncStateStore(defaults: phone.defaults).load(userId: phone.ann)
        XCTAssertEqual(kept.audioToRemove, ["ann/old.m4a"])
        XCTAssertTrue(kept.sharedCursors.isEmpty, "What her household shared was removed, so it has to come again")

        XCTAssertEqual(try phone.context.fetch(FetchDescriptor<UserProfile>()).map(\.id), [phone.ann])
        XCTAssertEqual(try phone.context.fetch(FetchDescriptor<AuditLogEntry>()).map(\.emailHash), [annDigest])
        XCTAssertEqual(try phone.context.fetchCount(FetchDescriptor<Household>()), 0)
    }

    // MARK: - Alerts

    @MainActor
    func testAnotherAccountsPlaceAlertsStay() async throws {
        let phone = try SharedPhone()
        let hers = try phone.add("Ann's", by: phone.ann)
        let his = try phone.add("Ben's", by: phone.ben)
        AlertSettings(defaults: phone.defaults).quietHoursEnabled = false
        let monitor = FakeRegionMonitor()
        let alerts = FakeAlertCenter()
        let geofences = GeofenceManager(monitor: monitor, defaults: phone.defaults)
        let coordinator = ProximityCoordinator(
            geofences: geofences,
            notifications: NotificationService(alertCenter: alerts, defaults: phone.defaults),
            placeProvider: { .init(latitude: 0, longitude: 0, accuracy: 10, date: Date()) }
        )
        coordinator.attach(phone.container)
        coordinator.start()
        await geofences.refresh()
        XCTAssertEqual(Set(monitor.current.keys), [hers.id.uuidString, his.id.uuidString])
        let history = AlertHistory(defaults: phone.defaults)
        history.setDeferred(.init(locusIds: [his.id, hers.id], deliverAt: Date().addingTimeInterval(3600)))
        history.recordAlert(his.id, now: Date())
        history.recordAlert(hers.id, now: Date())
        let (herId, hisId) = (hers.id, his.id)

        XCTAssertTrue(phone.wiper.wipe(phone.account))
        await coordinator.forgetDeletedNotes()

        XCTAssertEqual(Set(monitor.current.keys), [herId.uuidString])
        XCTAssertEqual(history.deferred(now: Date())?.locusIds, [herId])
        XCTAssertEqual(alerts.pending.count, 1)
        XCTAssertGreaterThan(alerts.deliveredRemovalCount, 0, "Delivered alerts quote Ben's notes")
        XCTAssertTrue(history.alertedRecently(herId, now: Date()))
        XCTAssertFalse(history.alertedRecently(hisId, now: Date()))
    }

    // MARK: - Later

    /// The next account, its household and its own deletion.
    @MainActor
    func testNothingRemovesTheKeptNotesLater() async throws {
        let phone = try SharedPhone()
        let hers = try phone.add("Ann's", by: phone.ann)
        try phone.add("Ben's", by: phone.ben)
        XCTAssertTrue(phone.wiper.wipe(phone.account))

        let next = UUID()
        _ = try await SyncStore(modelContainer: phone.container).applyMembership(currentUserId: next, householdIds: [])
        try phone.add("the next one's", by: next)
        let nextAccount = DeletedAccount(authId: UUID(), userId: next, emailDigest: nil, date: Date())
        XCTAssertTrue(phone.wiper.wipe(nextAccount))
        XCTAssertEqual(try phone.texts(), ["Ann's"])
        XCTAssertTrue(phone.play(hers))

        // The last one out takes the key along.
        let annsAccount = DeletedAccount(authId: phone.annAccount, userId: phone.ann, emailDigest: nil, date: Date())
        XCTAssertTrue(phone.wiper.wipe(annsAccount))
        XCTAssertEqual(try phone.recordings(), [])
        XCTAssertNil(phone.keychain.items[phone.audioKey])
    }

    // MARK: - Trying again

    /// The app was closed after the notes were removed and before their recordings were.
    @MainActor
    func testARemovalCutShortIsFinishedWithoutTouchingWhatIsNew() throws {
        let phone = try SharedPhone()
        let hers = try phone.add("Ann's", by: phone.ann)
        let early = phone.account.date.addingTimeInterval(-60)
        try phone.add("nobody's, from before", by: nil, at: early)
        let his = try phone.add("Ben's", by: phone.ben, at: early)
        for file in try phone.recordings() {
            try FileManager.default.setAttributes(
                [.modificationDate: early], ofItemAtPath: phone.documents.appendingPathComponent(file).path
            )
        }
        phone.context.delete(his)
        try phone.context.save()
        // Made since, by someone who has not signed in.
        let late = phone.account.date.addingTimeInterval(60)
        let new = try phone.add("made since", by: nil, at: late)
        try FileManager.default.setAttributes(
            [.modificationDate: late], ofItemAtPath: phone.documents.appendingPathComponent(new.audioFileURL).path
        )

        for _ in 0..<2 {
            XCTAssertTrue(phone.wiper.wipe(phone.account, isRetry: true))
            XCTAssertEqual(try phone.texts(), ["Ann's", "made since"])
            XCTAssertEqual(try phone.recordings(), [hers.audioFileURL, new.audioFileURL])
            XCTAssertTrue(phone.play(hers))
        }
    }

    @MainActor
    func testARetryLeavesWhoeverSignedInSinceAlone() throws {
        let phone = try SharedPhone()
        let next = UUID()
        try phone.add("Ben's", by: phone.ben)
        try phone.add("the next one's", by: next)
        try phone.add("from the next one's household", by: UUID(), isReceived: true)
        phone.context.insert(Household(name: "Jones", ownerId: next, inviteCode: "", inviteExpiresAt: .distantPast))
        try phone.context.save()
        let session = KeychainItemID(service: KeychainService.authService, account: nil)
        phone.keychain.items[session] = .init(data: Data([1]), accessibility: .afterFirstUnlock)
        phone.widget.set(1.5, forKey: "widget_last_latitude")
        SyncStateStore(defaults: phone.defaults).save(SyncState(userId: next))

        XCTAssertTrue(phone.wiper.wipe(phone.account, isRetry: true, isSomeoneElseSignedIn: true))

        XCTAssertEqual(try phone.texts(), ["the next one's", "from the next one's household"])
        XCTAssertEqual(try phone.context.fetchCount(FetchDescriptor<Household>()), 1)
        XCTAssertNotNil(phone.keychain.items[session])
        XCTAssertNotNil(phone.widget.object(forKey: "widget_last_latitude"))
        XCTAssertNotNil(phone.defaults.data(forKey: "loci_sync_state"))
    }

    /// A recording that cannot be deleted may still be read, so the key stays with it.
    @MainActor
    func testAFailureIsReportedAndTheNextTryFinishes() throws {
        let phone = try SharedPhone()
        try phone.add("Ben's", by: phone.ben)
        let fileManager = FileManager.default
        try fileManager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: phone.documents.path)
        defer { try? fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: phone.documents.path) }

        XCTAssertFalse(phone.wiper.wipe(phone.account))
        XCTAssertEqual(try phone.texts(), [])
        XCTAssertNotNil(phone.keychain.items[phone.audioKey])

        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: phone.documents.path)
        XCTAssertTrue(phone.wiper.wipe(phone.account))
        XCTAssertEqual(try phone.recordings(), [])
        XCTAssertNil(phone.keychain.items[phone.audioKey])
    }
}
