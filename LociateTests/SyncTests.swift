import CryptoKit
import SwiftData
import XCTest

@testable import Lociate

/// One phone with everything between the store and the server, wired the way AppServices
/// does it. Only the server is fake.
@MainActor
private final class Phone {
    private(set) var account = UUID()
    private(set) var me = UUID()
    let container: ModelContainer
    let defaults: UserDefaults
    let documents: URL
    let server: FakeSyncServer
    let householdBackend: FakeHouseholdBackend
    let profileBackend = FakeProfileBackend()

    var state: AuthService.AccountState
    var tier = SubscriptionTier.premium
    private(set) var household: HouseholdViewModel!
    private(set) var manager: BackgroundSyncManager!
    private(set) var profile: ProfileService!

    init(server: FakeSyncServer? = nil, localChangeDelay: Duration = .seconds(60)) throws {
        container = try TestSupport.makeContainer()
        defaults = try TestSupport.makeDefaults()
        documents = try TestSupport.makeDirectory()
        self.server = server ?? FakeSyncServer(me: me)
        householdBackend = FakeHouseholdBackend(me: me)
        state = .signedIn(account)
        profileBackend.profile = RemoteProfile(
            id: me, displayName: "Me", subscriptionTier: "premium", digestEnabled: true, timezone: "Europe/Berlin"
        )
        relaunch(localChangeDelay: localChangeDelay)
    }

    func relaunch(localChangeDelay: Duration = .seconds(60)) {
        profile = ProfileService(backend: profileBackend, defaults: defaults) { "Europe/Berlin" }
        profile.attach(container.mainContext)
        profile.signedInAccount = { [unowned self] in
            if case .signedIn(let authId) = self.state { authId } else { nil }
        }
        household = HouseholdViewModel(backend: householdBackend, profile: profile)
        household.attach(container.mainContext)
        manager = BackgroundSyncManager(
            account: { [unowned self] in self.state },
            tier: { [unowned self] in self.tier },
            household: household,
            profile: profile,
            remote: server,
            defaults: defaults,
            documentsDirectory: documents,
            localChangeDelay: localChangeDelay
        )
        household.signedInAccount = { [unowned self] in self.account }
        household.applyMembership = { [unowned self] userId, ids in
            try await self.manager.applyMembership(userId: userId, householdIds: ids)
        }
        manager.attach(container)
    }

    /// Hands the phone to somebody else, who signs in.
    func signInAsSomeoneElse() async throws {
        try await signIn(account: UUID(), userId: UUID())
    }

    func signIn(account: UUID, userId: UUID) async throws {
        self.account = account
        me = userId
        householdBackend.me = userId
        state = .signedIn(account)
        profileBackend.profile = RemoteProfile(
            id: me, displayName: "Ben", subscriptionTier: "premium", digestEnabled: true, timezone: "Europe/Berlin"
        )
        try await profile.refresh(authId: account)
    }

    var repository: LocusRepository {
        let me = profile.currentUserId
        let author = profile.signedInUserId
        return LocusRepository(
            modelContext: container.mainContext, documentsDirectory: documents,
            currentUserId: { me }, authorId: { author }, defaults: defaults
        )
    }

    /// In a household, on the server and here.
    func joinHousehold(ownedBy owner: UUID? = nil) async throws -> UUID {
        let id = householdBackend.add(ownedBy: owner)
        server.households = [id]
        try await household.refresh(userId: me)
        return id
    }

    @discardableResult
    func record(_ text: String, sharing: LocusRepository.Sharing = .off, audio: Bool = false) throws -> Locus {
        let id = UUID()
        // Like a real one. A download is named after the note, in lowercase, and the
        // simulator's disk does not tell upper case from lower.
        let fileName = audio ? "locus_\(id.uuidString).m4a" : ""
        if audio {
            let data = try AudioEncryptionService.encrypt(data: Self.recording)
            try data.write(to: documents.appendingPathComponent(fileName))
        }
        let locus = Locus(id: id, latitude: 10, longitude: 20, audioFileURL: fileName, transcription: text)
        try repository.create(locus, sharing: sharing)
        return locus
    }

    /// The start of an M4A file.
    static let recording = Data([0, 0, 0, 0x1C]) + Data("ftypM4A ".utf8) + Data(repeating: 7, count: 64)

    func loci() throws -> [Locus] {
        try container.mainContext.fetch(FetchDescriptor<Locus>())
    }

    func locus(_ id: UUID) throws -> Locus? {
        try loci().first { $0.id == id }
    }
}

/// US-286 to US-289: what reaches the server, what comes back, and when.
final class SyncTests: XCTestCase {
    override func setUp() {
        super.setUp()
        AudioEncryptionService.keyOverrideForTesting = SymmetricKey(size: .bits256)
    }

    override func tearDown() {
        AudioEncryptionService.keyOverrideForTesting = nil
        super.tearDown()
    }

    // MARK: - Who syncs

    @MainActor
    func testFreeAccountsMakeNoRequests() async throws {
        let phone = try Phone()
        phone.tier = .free
        try phone.record("private")
        let didSync = await phone.manager.performFullSync()
        XCTAssertFalse(didSync)
        XCTAssertEqual(phone.server.requestCount, 0)
        XCTAssertEqual(phone.manager.scope, .deletions)
    }

    @MainActor
    func testSignedOutPhonesMakeNoRequests() async throws {
        let phone = try Phone()
        phone.state = .signedOut
        try phone.record("private")
        let didSync = await phone.manager.performFullSync()
        XCTAssertFalse(didSync)
        XCTAssertEqual(phone.server.requestCount, 0)
        XCTAssertEqual(phone.manager.scope, .none)
    }

    /// The owner's plan covers what members share, and nothing else of theirs.
    @MainActor
    func testFreeMemberSyncsOnlySharedNotes() async throws {
        let phone = try Phone()
        phone.tier = .free
        let household = try await phone.joinHousehold(ownedBy: UUID())
        let theirs = phone.server.add(owner: UUID(), household: household, text: "from Ann")
        try phone.record("private")
        let shared = try phone.record("shared", sharing: .on(householdId: household, createdByName: "Me"))

        let didSync = await phone.manager.performFullSync()
        XCTAssertTrue(didSync)
        XCTAssertEqual(Set(phone.server.rows.keys), [theirs, shared.id])
        XCTAssertEqual(try phone.loci().count, 3)
    }

    /// A lapsed plan must not keep a deleted note on the server.
    @MainActor
    func testDeletingAfterThePlanLapsedStillReachesTheServer() async throws {
        let phone = try Phone()
        let locus = try phone.record("secret")
        await phone.manager.performFullSync()
        phone.tier = .free
        try phone.repository.delete([locus])
        await phone.manager.performFullSync()
        XCTAssertNotNil(phone.server.rows.values.first?.deletedAt)
        XCTAssertEqual(try phone.loci().count, 0)
    }

    // MARK: - Two accounts on one phone

    /// Free accounts never sync, so nothing but the phone knows whose their notes are.
    @MainActor
    func testNotesStayWithTheAccountThatMadeThem() async throws {
        let phone = try Phone()
        phone.tier = .free
        let early = try phone.record("before the id was known")
        try await phone.profile.refresh(authId: phone.account)
        let ann = phone.me
        XCTAssertEqual(early.ownerUserId, ann)
        let hers = try phone.record("Ann's, with a recording", audio: true)

        phone.state = .signedOut
        let loose = try phone.record("made while signed out")
        XCTAssertNil(loose.ownerUserId)

        phone.tier = .premium
        try await phone.signInAsSomeoneElse()
        await phone.manager.performFullSync()

        XCTAssertEqual(Set(phone.server.rows.keys), [loose.id])
        XCTAssertEqual(phone.server.rows[loose.id]?.userId, phone.me)
        XCTAssertTrue(phone.server.audioUploads.isEmpty)
        XCTAssertEqual(try phone.locus(hers.id)?.ownerUserId, ann, "Still here for when Ann is back")

        // Ben can still clear her note off what is now his phone.
        try phone.repository.delete([hers])
        XCTAssertNil(try phone.locus(hers.id))
    }

    /// "Your notes stay on this iPhone", says the question about signing out.
    @MainActor
    func testSyncedNotesOutliveASwitchOfAccounts() async throws {
        let phone = try Phone()
        let household = try await phone.joinHousehold()
        let notes = [
            try phone.record("private", audio: true),
            try phone.record("shared", sharing: .on(householdId: household, createdByName: "Me"), audio: true),
        ]
        await phone.manager.performFullSync()
        XCTAssertEqual(phone.server.audioUploads.count, 2)
        let ids = notes.map(\.id)
        let files = notes.map { phone.documents.appendingPathComponent($0.audioFileURL) }

        phone.householdBackend.households = []
        phone.householdBackend.members = []
        phone.server.households = []
        try await phone.signInAsSomeoneElse()
        // What a free account does on signing in, then a whole pass on a paid plan.
        try await phone.household.refresh(userId: phone.me)
        await phone.manager.performFullSync()

        for (id, file) in zip(ids, files) {
            let note = try XCTUnwrap(try phone.locus(id))
            XCTAssertFalse(note.isFromHousehold)
            XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        }
        XCTAssertTrue(try XCTUnwrap(try phone.locus(ids[1])).isShared, "Unchanged for when Ann is back")
    }

    /// Two members of one household share a phone: received as well, but recorded here.
    @MainActor
    func testANoteRecordedHereOutlivesTheHouseholdItIsSharedWith() async throws {
        let phone = try Phone()
        let household = try await phone.joinHousehold()
        let shared = try phone.record("shared", sharing: .on(householdId: household, createdByName: "Me"))
        await phone.manager.performFullSync()
        let ann = phone.me

        try await phone.signInAsSomeoneElse()
        phone.householdBackend.members.append(RemoteMember(
            id: UUID(), householdId: household, userId: phone.me, displayName: "Ben", role: "member"
        ))
        phone.server.add(id: shared.id, owner: ann, household: household, text: "changed elsewhere")
        let received = phone.server.add(owner: ann, household: household)
        await phone.manager.performFullSync()
        XCTAssertEqual(try phone.locus(shared.id)?.transcription, "changed elsewhere")
        XCTAssertEqual(try phone.locus(shared.id)?.isFromHousehold, false)
        XCTAssertEqual(try phone.locus(received)?.isFromHousehold, true)

        phone.householdBackend.households = []
        phone.householdBackend.members = []
        await phone.manager.performFullSync()
        XCTAssertNotNil(try phone.locus(shared.id))
        XCTAssertNil(try phone.locus(received))
    }

    @MainActor
    func testAnotherAccountsNoteCanBeChangedHereButNotSentOrShared() async throws {
        let phone = try Phone()
        let edited = try phone.record("one")
        let deleted = try phone.record("two", audio: true)
        await phone.manager.performFullSync()
        let (annsAccount, ann) = (phone.account, phone.me)
        let pushes = phone.server.pushCount

        try await phone.signInAsSomeoneElse()
        let household = try await phone.joinHousehold()
        let sharing = LocusRepository.Sharing.on(householdId: household, createdByName: "Ben")
        XCTAssertThrowsError(try phone.repository.setSharing(sharing, for: edited))
        XCTAssertThrowsError(try phone.repository.apply(
            .init(category: .food, transcription: "x", sharing: sharing), to: edited
        ))
        XCTAssertEqual(edited.transcription, "one")

        try phone.repository.apply(.init(category: .food, transcription: "changed", sharing: .unchanged), to: edited)
        try phone.repository.setArchived(true, for: [edited])
        try phone.repository.setArchived(false, for: [edited])
        try phone.repository.setArchived(true, for: [edited])
        try phone.repository.delete([deleted])
        await phone.manager.performFullSync()
        XCTAssertEqual(phone.server.pushCount, pushes)
        XCTAssertTrue(phone.server.removedAudio.isEmpty)
        XCTAssertEqual(phone.server.rows[edited.id]?.transcription, "one")
        XCTAssertNil(phone.server.rows[deleted.id]?.deletedAt)

        try await phone.signIn(account: annsAccount, userId: ann)
        await phone.manager.performFullSync()
        XCTAssertEqual(phone.server.rows[edited.id]?.transcription, "changed")
        XCTAssertEqual(phone.server.rows[edited.id]?.isArchived, true)
        XCTAssertEqual(phone.server.rows[edited.id]?.userId, ann)
        XCTAssertNotNil(phone.server.rows[deleted.id]?.deletedAt)
    }

    /// The server makes the weekly summary, so Settings offers it only then.
    func testOnlyAccountsWhoseNotesSyncGetASummary() {
        func syncs(_ tier: SubscriptionTier, isSignedIn: Bool = true, isInHousehold: Bool = false) -> Bool {
            SyncScope(isSignedIn: isSignedIn, tier: tier, isInHousehold: isInHousehold).syncsNotes
        }
        XCTAssertFalse(syncs(.free))
        XCTAssertTrue(syncs(.free, isInHousehold: true))
        XCTAssertTrue(syncs(.premium))
        XCTAssertTrue(syncs(.family))
        XCTAssertFalse(syncs(.family, isSignedIn: false))
    }

    /// Notes are kept out of backups, so every plan without full sync is warned.
    func testOnlyFullSyncKeepsPrivateNotesOffThisPhoneAlone() {
        func atRisk(_ tier: SubscriptionTier, isSignedIn: Bool = true, isInHousehold: Bool = false) -> Bool {
            SyncScope(isSignedIn: isSignedIn, tier: tier, isInHousehold: isInHousehold)
                .leavesPrivateNotesOnlyOnThisPhone
        }
        XCTAssertTrue(atRisk(.free))
        XCTAssertTrue(atRisk(.free, isInHousehold: true), "Private notes in a household do not sync")
        XCTAssertTrue(atRisk(.premium, isSignedIn: false))
        XCTAssertFalse(atRisk(.premium))
        XCTAssertFalse(atRisk(.family))
    }

    /// The note went up, the connection broke, and the recording exists only here.
    @MainActor
    func testARecordingThatWasNeverUploadedOutlivesASwitchOfAccounts() async throws {
        let phone = try Phone()
        let locus = try phone.record("half sent", audio: true)
        await phone.manager.performFullSync()
        let context = ModelContext(phone.container)
        try XCTUnwrap(try context.fetch(FetchDescriptor<Locus>()).first).remoteAudioPath = nil
        try context.save()
        let file = phone.documents.appendingPathComponent(locus.audioFileURL)

        try await phone.signInAsSomeoneElse()
        await phone.manager.performFullSync()

        XCTAssertNotNil(try phone.locus(locus.id))
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }

    // MARK: - Up

    @MainActor
    func testEditsArchivingAndPlaceNamesArrive() async throws {
        let phone = try Phone()
        let locus = try phone.record("one")
        await phone.manager.performFullSync()
        XCTAssertEqual(phone.server.pushCount, 1)

        try phone.repository.apply(.init(category: .food, transcription: "two", sharing: .off), to: locus)
        try phone.repository.setArchived(true, for: [locus])
        try phone.repository.setLocationName("Cafe", forLocusWithID: locus.id)
        await phone.manager.performFullSync()

        let row = try XCTUnwrap(phone.server.rows[locus.id])
        XCTAssertEqual(row.transcription, "two")
        XCTAssertEqual(row.category, "food")
        XCTAssertTrue(row.isArchived)
        XCTAssertEqual(row.locationName, "Cafe")

        // Nothing changed since, so nothing is sent.
        let pushes = phone.server.pushCount
        await phone.manager.performFullSync()
        XCTAssertEqual(phone.server.pushCount, pushes)
    }

    /// The screen's copy of the note may not know yet that it has just been sent.
    @MainActor
    func testAnEditRightAfterTheUploadIsSent() async throws {
        let phone = try Phone()
        let locus = try phone.record("one", audio: true)
        await phone.manager.performFullSync()
        try phone.repository.apply(.init(category: .tip, transcription: "two", sharing: .off), to: locus)
        await phone.manager.performFullSync()
        XCTAssertEqual(phone.server.rows[locus.id]?.transcription, "two")
        XCTAssertNotNil(phone.server.rows[locus.id]?.audioURL)
    }

    @MainActor
    func testAnEditDuringTheUploadIsSentToo() async throws {
        let phone = try Phone()
        let locus = try phone.record("one")
        phone.server.duringPush = {
            guard phone.server.pushCount == 1 else { return }
            try phone.repository.apply(.init(category: .tip, transcription: "two", sharing: .off), to: locus)
        }
        await phone.manager.performFullSync()
        XCTAssertEqual(phone.server.rows[locus.id]?.transcription, "two")
        XCTAssertEqual(try phone.locus(locus.id)?.needsSync, false)
    }

    /// The first upload was still running, so nothing here knew of the server's copy.
    @MainActor
    func testANoteDeletedDuringItsFirstUploadIsDeletedThereToo() async throws {
        let phone = try Phone()
        let locus = try phone.record("oops")
        phone.server.duringPush = {
            guard phone.server.pushCount == 1 else { return }
            try phone.repository.delete([locus])
        }
        await phone.manager.performFullSync()
        XCTAssertNotNil(phone.server.rows.values.first?.deletedAt)
        XCTAssertEqual(try phone.loci().count, 0)
    }

    @MainActor
    func testTheFreeLimitIsReportedAndDoesNotStopTheRest() async throws {
        let phone = try Phone()
        phone.tier = .free
        let household = try await phone.joinHousehold(ownedBy: UUID())
        let sharing = LocusRepository.Sharing.on(householdId: household, createdByName: "Me")
        try phone.record("too many", sharing: sharing)
        try phone.record("fits", sharing: sharing)
        phone.server.pushErrors = [SyncRejection(code: "P0001", hint: "tier_limit")]

        await phone.manager.performFullSync()
        XCTAssertEqual(phone.manager.problem, .tierLimit)
        XCTAssertEqual(phone.server.rows.count, 1)
        XCTAssertEqual(try phone.loci().count, 2)

        // Not sent again until something changes.
        let pushes = phone.server.pushCount
        await phone.manager.performFullSync()
        XCTAssertEqual(phone.server.pushCount, pushes)
    }

    /// Bought before signing in: the server still counts the account as free.
    @MainActor
    func testAPaidPlanTheServerDoesNotKnowIsLookedUpAndTheNoteSentAgain() async throws {
        let phone = try Phone()
        let refusal = SyncRejection(code: "P0001", hint: "tier_limit")
        var questions = 0
        phone.manager.confirmPlan = {
            questions += 1
            return questions > 1
        }
        try phone.record("eleventh")

        phone.server.pushErrors = [refusal, refusal]
        await phone.manager.performFullSync()
        XCTAssertEqual(phone.manager.problem, .planPending)
        XCTAssertEqual(questions, 1)
        XCTAssertTrue(phone.server.rows.isEmpty)

        phone.server.pushErrors = [refusal, refusal]
        await phone.manager.performFullSync()
        XCTAssertNil(phone.manager.problem)
        XCTAssertEqual(phone.server.rows.count, 1)
    }

    @MainActor
    func testARefusedHouseholdUnsharesTheNote() async throws {
        let phone = try Phone()
        let household = try await phone.joinHousehold(ownedBy: UUID())
        let locus = try phone.record("shared", sharing: .on(householdId: household, createdByName: "Me"))
        phone.server.pushErrors = [SyncRejection(code: "42501")]
        await phone.manager.performFullSync()

        try await TestSupport.wait(for: { !locus.isShared && locus.householdId == nil })
        XCTAssertEqual(phone.server.rows[locus.id]?.isShared, false)
    }

    // MARK: - Down

    @MainActor
    func testEveryPageArrivesEvenWhenNotesChangeMeanwhile() async throws {
        let phone = try Phone()
        var ids: [UUID] = []
        for _ in 0..<2_500 { ids.append(phone.server.add()) }
        let first = ids[0]
        phone.server.duringPage = {
            // Moves to the end, which with plain offsets would hide another note.
            guard phone.server.pageCount == 2 else { return }
            phone.server.add(id: first, text: "edited")
        }
        await phone.manager.performFullSync()
        XCTAssertEqual(try phone.loci().count, 2_500)
        XCTAssertEqual(try phone.locus(first)?.transcription, "edited")

        // After a relaunch only the last minute is asked for again.
        let pages = phone.server.pageCount
        phone.relaunch()
        await phone.manager.performFullSync()
        XCTAssertEqual(phone.server.pageCount - pages, 1)
    }

    @MainActor
    func testAMovedNoteMovesAndOneWithoutAPlaceIsSkipped() async throws {
        let phone = try Phone()
        let moved = phone.server.add(latitude: 1)
        let broken = phone.server.add(latitude: nil)
        await phone.manager.performFullSync()
        XCTAssertNil(try phone.locus(broken))

        let didChange = expectation(forNotification: .lociDidChange, object: nil) { $0.isFromSync }
        phone.server.add(id: moved, latitude: 5)
        await phone.manager.performFullSync()
        XCTAssertEqual(try phone.locus(moved)?.latitude, 5)
        // This is what re-registers the geofence.
        await fulfillment(of: [didChange], timeout: 5)
    }

    @MainActor
    func testADeletedNoteStaysDeleted() async throws {
        let phone = try Phone()
        let locus = try phone.record("bye", audio: true)
        let id = locus.id
        await phone.manager.performFullSync()
        try phone.repository.delete([locus])
        await phone.manager.performFullSync()
        await phone.manager.performFullSync()
        XCTAssertNil(try phone.locus(id))
        XCTAssertNotNil(phone.server.rows[id]?.deletedAt)
        XCTAssertEqual(phone.server.removedAudio, [AudioSyncService.remotePath(userId: phone.me, locusId: id)])
    }

    // MARK: - Recordings

    @MainActor
    func testRecordingsGoUpPlainAndOnlyOnce() async throws {
        let phone = try Phone()
        let locus = try phone.record("with audio", audio: true)
        await phone.manager.performFullSync()

        let path = "\(phone.me.uuidString.lowercased())/\(locus.id.uuidString.lowercased()).m4a"
        XCTAssertEqual(phone.server.audioUploads, [path])
        XCTAssertEqual(phone.server.audio[path], Phone.recording)
        XCTAssertEqual(phone.server.rows[locus.id]?.audioURL, path)
        XCTAssertFalse(locus.audioFileURL.contains("/"))

        await phone.manager.performFullSync()
        XCTAssertEqual(phone.server.audioUploads.count, 1)
    }

    /// The server's answer is newer than what was sent and otherwise the same, which is
    /// also how a recording replaced on another device looks.
    @MainActor
    func testOwnUploadsAndEditsDownloadNothing() async throws {
        let phone = try Phone()
        let locus = try phone.record("mine", audio: true)
        let fileName = locus.audioFileURL
        await phone.manager.performFullSync()
        try phone.repository.apply(.init(category: .food, transcription: "mine", sharing: .off), to: locus)
        await phone.manager.performFullSync()
        try phone.repository.apply(.init(category: .food, transcription: "edited", sharing: .off), to: locus)
        try phone.repository.setLocationName("Cafe", forLocusWithID: locus.id)
        await phone.manager.performFullSync()

        XCTAssertEqual(phone.server.audioDownloads, [])
        XCTAssertEqual(try phone.locus(locus.id)?.audioFileURL, fileName)
    }

    @MainActor
    func testARecordingReplacedElsewhereIsDownloadedAgain() async throws {
        let phone = try Phone()
        let locus = try phone.record("old", audio: true)
        await phone.manager.performFullSync()

        let path = AudioSyncService.remotePath(userId: phone.me, locusId: locus.id)
        let replaced = Phone.recording + Data([9])
        phone.server.audio[path] = replaced
        phone.server.add(id: locus.id, text: "new", audioPath: path)
        let isFinished = await phone.manager.performFullSync()
        XCTAssertTrue(isFinished)

        XCTAssertEqual(phone.server.audioDownloads, [path])
        XCTAssertEqual(phone.server.audioUploads, [path])
        let saved = try XCTUnwrap(try phone.locus(locus.id))
        XCTAssertEqual(saved.transcription, "new")
        let file = phone.documents.appendingPathComponent(saved.audioFileURL)
        let files = try FileManager.default.contentsOfDirectory(atPath: phone.documents.path)
        XCTAssertEqual(files, [saved.audioFileURL])
        XCTAssertEqual(try AudioEncryptionService.decrypt(data: Data(contentsOf: file)), replaced)
    }

    @MainActor
    func testArchivedRecordingsComeWhenAskedFor() async throws {
        let phone = try Phone()
        let ids = [UUID(), UUID()]
        for id in ids {
            let path = AudioSyncService.remotePath(userId: phone.me, locusId: id)
            phone.server.audio[path] = Phone.recording
            phone.server.add(id: id, audioPath: path, isArchived: true)
        }
        await phone.manager.performFullSync()
        XCTAssertEqual(phone.server.audioDownloads, [], "Passes leave these out to save space")

        let played = try await phone.manager.downloadRecording(ofNoteWithID: ids[0])
        let file = try XCTUnwrap(played)
        XCTAssertEqual(try AudioEncryptionService.decrypt(data: Data(contentsOf: file)), Phone.recording)
        XCTAssertEqual(phone.server.audioDownloads.count, 1)

        // An export wants the rest.
        await phone.manager.downloadAllRecordings()
        XCTAssertEqual(phone.server.audioDownloads.count, 2)
        let stored = try ModelContext(phone.container).fetch(FetchDescriptor<Locus>())
        for locus in stored {
            let url = phone.documents.appendingPathComponent(locus.audioFileURL)
            XCTAssertFalse(locus.audioFileURL.isEmpty)
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        }

        phone.server.isOffline = true
        try FileManager.default.removeItem(at: file)
        do {
            _ = try await phone.manager.downloadRecording(ofNoteWithID: ids[0])
            XCTFail("The user has to be told that it did not work")
        } catch {}
    }

    @MainActor
    func testANewRecordingRightAfterTheUploadIsSent() async throws {
        let phone = try Phone()
        let locus = try phone.record("first", audio: true)
        await phone.manager.performFullSync()

        let changed = Phone.recording + Data([9])
        let file = phone.documents.appendingPathComponent("second.m4a")
        try AudioEncryptionService.encrypt(data: changed).write(to: file)
        try phone.repository.replaceAudio(of: locus, with: file, transcription: "second")
        await phone.manager.performFullSync()
        XCTAssertEqual(phone.server.audio[AudioSyncService.remotePath(userId: phone.me, locusId: locus.id)], changed)
        XCTAssertEqual(phone.server.rows[locus.id]?.transcription, "second")
    }

    @MainActor
    func testSharedRecordingsComeFromTheAuthorsFolder() async throws {
        let phone = try Phone()
        let household = try await phone.joinHousehold(ownedBy: UUID())
        let ann = UUID()
        let id = UUID()
        let path = AudioSyncService.remotePath(userId: ann, locusId: id)
        phone.server.audio[path] = Phone.recording
        phone.server.add(id: id, owner: ann, household: household, audioPath: path)
        await phone.manager.performFullSync()

        let fileName = try XCTUnwrap(try phone.locus(id)).audioFileURL
        XCTAssertFalse(fileName.contains("/"))
        let file = phone.documents.appendingPathComponent(fileName)
        XCTAssertEqual(try AudioEncryptionService.decrypt(data: Data(contentsOf: file)), Phone.recording)
        XCTAssertTrue(phone.server.audioUploads.isEmpty)
    }

    // MARK: - Shares

    @MainActor
    func testTheHouseholdIsToldOnceAboutAShare() async throws {
        let phone = try Phone()
        let household = try await phone.joinHousehold()
        let locus = try phone.record("shared", sharing: .on(householdId: household, createdByName: "Me"))
        await phone.manager.performFullSync()
        try phone.repository.setArchived(true, for: [locus])
        await phone.manager.performFullSync()
        XCTAssertEqual(phone.server.announced, [locus.id])
    }

    @MainActor
    func testOtherPeoplesNotesAreReadOnly() async throws {
        let phone = try Phone()
        let household = try await phone.joinHousehold(ownedBy: UUID())
        let id = phone.server.add(owner: UUID(), household: household)
        await phone.manager.performFullSync()
        let theirs = try XCTUnwrap(try phone.locus(id))

        XCTAssertFalse(theirs.isWritten(by: phone.me))
        XCTAssertThrowsError(try phone.repository.setArchived(true, for: [theirs]))
        XCTAssertThrowsError(try phone.repository.delete([theirs]))
        try phone.repository.setLocationName("Elsewhere", forLocusWithID: theirs.id)
        XCTAssertFalse(theirs.needsSync)
        await phone.manager.performFullSync()
        XCTAssertEqual(phone.server.pushCount, 0)
    }

    @MainActor
    func testAnUnsharedNoteDisappears() async throws {
        let phone = try Phone()
        let household = try await phone.joinHousehold(ownedBy: UUID())
        let ann = UUID()
        let id = phone.server.add(owner: ann, household: household)
        await phone.manager.performFullSync()
        XCTAssertNotNil(try phone.locus(id))

        phone.server.add(id: id, owner: ann, household: nil)
        await phone.manager.performFullSync()
        XCTAssertNil(try phone.locus(id))
    }

    @MainActor
    func testLeavingRemovesOtherPeoplesNotesAndRecordings() async throws {
        let phone = try Phone()
        let ann = UUID()
        let household = try await phone.joinHousehold(ownedBy: ann)
        let id = UUID()
        let path = AudioSyncService.remotePath(userId: ann, locusId: id)
        phone.server.audio[path] = Phone.recording
        phone.server.add(id: id, owner: ann, household: household, audioPath: path)
        let mine = try phone.record("mine", sharing: .on(householdId: household, createdByName: "Me"))
        await phone.manager.performFullSync()
        let file = phone.documents.appendingPathComponent(try XCTUnwrap(try phone.locus(id)).audioFileURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))

        try await phone.household.leaveHousehold()

        XCTAssertNil(try phone.locus(id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        try await TestSupport.wait(for: { !mine.isShared && mine.householdId == nil })
        XCTAssertFalse(phone.household.hasHousehold)
    }

    /// The owner removed them, and this phone hears of it on its next pass.
    @MainActor
    func testBeingRemovedHasTheSameEffect() async throws {
        let phone = try Phone()
        let household = try await phone.joinHousehold(ownedBy: UUID())
        let id = phone.server.add(owner: UUID(), household: household)
        await phone.manager.performFullSync()
        XCTAssertNotNil(try phone.locus(id))

        phone.householdBackend.households = []
        phone.householdBackend.members = []
        await phone.manager.performFullSync()
        XCTAssertNil(try phone.locus(id))
    }

    // MARK: - Passes

    @MainActor
    func testOverlappingTriggersShareOnePass() async throws {
        let phone = try Phone()
        phone.server.add()
        async let first = phone.manager.performFullSync()
        async let second = phone.manager.performFullSync()
        async let third = phone.manager.performFullSync()
        let results = await [first, second, third]
        XCTAssertEqual(results, [true, true, true])
        XCTAssertEqual(phone.server.pageCount, 1)
    }

    @MainActor
    func testSavingANoteStartsAPass() async throws {
        let phone = try Phone(localChangeDelay: .milliseconds(20))
        try phone.record("hello")
        try await TestSupport.wait(for: { phone.server.rows.count == 1 && !phone.manager.isSyncing })
        // Sync's own changes must not start another.
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(phone.server.pageCount, 1)
    }

    @MainActor
    func testFailuresAreShownAndCleared() async throws {
        let phone = try Phone()
        try phone.record("hello")
        phone.server.isOffline = true
        let didSync = await phone.manager.performFullSync()
        XCTAssertFalse(didSync)
        XCTAssertEqual(phone.manager.problem, .offline)
        XCTAssertNil(phone.manager.lastSyncDate)

        phone.relaunch()
        XCTAssertEqual(phone.manager.problem, .offline)

        phone.server.isOffline = false
        await phone.manager.performFullSync()
        XCTAssertNil(phone.manager.problem)
        XCTAssertNotNil(phone.manager.lastSyncDate)
        phone.relaunch()
        XCTAssertNotNil(phone.manager.lastSyncDate)
    }

    /// Reinstalled: free accounts have no passes, yet the household has to come back.
    @MainActor
    func testSigningInFindsTheHouseholdOnAnyPlan() async throws {
        let phone = try Phone()
        phone.tier = .free
        let household = phone.householdBackend.add(ownedBy: UUID())
        phone.server.households = [household]
        let id = phone.server.add(owner: UUID(), household: household)

        phone.manager.accountDidChange()
        try await TestSupport.wait(for: { phone.household.hasHousehold && phone.manager.lastSyncDate != nil })
        XCTAssertNotNil(try phone.locus(id))
    }

    // MARK: - Storage

    /// This account could not download it again.
    @MainActor
    func testClearingTheCacheKeepsAnotherAccountsRecordings() throws {
        let container = try TestSupport.makeContainer()
        let context = container.mainContext
        try FileManager.default.createDirectory(at: .documentsDirectory, withIntermediateDirectories: true)
        let name = "\(UUID().uuidString).m4a"
        let url = URL.documentsDirectory.appendingPathComponent(name)
        try Phone.recording.write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let locus = Locus(latitude: 1, longitude: 2, audioFileURL: name)
        locus.isArchived = true
        locus.remoteAudioPath = "ann/\(name)"
        locus.ownerUserId = UUID()
        context.insert(locus)
        try context.save()

        AudioCacheManager(maxCacheSize: 0).cleanupIfNeeded(modelContext: context)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    /// The only copy of a recording must survive the cache being full.
    @MainActor
    func testClearingTheCacheKeepsRecordingsThatWereNotUploaded() throws {
        let container = try TestSupport.makeContainer()
        let context = container.mainContext
        try FileManager.default.createDirectory(at: .documentsDirectory, withIntermediateDirectories: true)
        var files: [Bool: URL] = [:]
        for isUploaded in [true, false] {
            let name = "\(UUID().uuidString).m4a"
            let url = URL.documentsDirectory.appendingPathComponent(name)
            try Phone.recording.write(to: url)
            addTeardownBlock { try? FileManager.default.removeItem(at: url) }
            files[isUploaded] = url
            let locus = Locus(latitude: 1, longitude: 2, audioFileURL: name)
            locus.isArchived = true
            locus.remoteAudioPath = isUploaded ? "me/\(name)" : nil
            context.insert(locus)
        }
        try context.save()

        AudioCacheManager(maxCacheSize: 0).cleanupIfNeeded(modelContext: context)

        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(files[true]).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(files[false]).path))
    }

    /// `uuidString` is computed, so SwiftData throws when a predicate uses it.
    func testNoPredicateReadsUUIDStrings() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Lociate")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: sources.path), "The sources are not here")
        let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)
        for case let url as URL in files ?? .init() where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            for predicate in text.components(separatedBy: "#Predicate").dropFirst() {
                let body = predicate.prefix(while: { $0 != "}" })
                XCTAssertFalse(body.contains(".uuidString"), "\(url.lastPathComponent): \(body)")
            }
        }
    }
}
