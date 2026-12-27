import SwiftData
import XCTest

@testable import Lociate

/// US-272: sync has its own context and only copies cross over. These pin what it does
/// with them.
final class SyncStoreTests: XCTestCase {
    private let me = UUID()

    private func makeRemote(
        id: UUID = UUID(),
        owner: UUID? = nil,
        path: String? = nil,
        transcription: String = "remote",
        updatedAt: Date = Date(timeIntervalSince1970: 2),
        deletedAt: Date? = nil
    ) -> RemoteLocus {
        RemoteLocus(
            id: id,
            ownerUserId: owner ?? me,
            householdId: nil,
            latitude: 1,
            longitude: 2,
            locationName: nil,
            remoteAudioPath: path,
            transcription: transcription,
            category: "food",
            isShared: false,
            createdByName: nil,
            isArchived: false,
            createdAt: Date(timeIntervalSince1970: 1),
            updatedAt: updatedAt,
            deletedAt: deletedAt
        )
    }

    /// The row the server returns after accepting `upload`.
    private func answer(to upload: LocusUpload) -> RemoteLocus {
        RemoteLocus(
            id: upload.id,
            ownerUserId: me,
            householdId: upload.householdId,
            latitude: upload.latitude,
            longitude: upload.longitude,
            locationName: upload.locationName,
            remoteAudioPath: upload.remoteAudioPath,
            transcription: upload.transcription,
            category: upload.category,
            isShared: upload.isShared,
            createdByName: nil,
            isArchived: upload.isArchived,
            createdAt: upload.createdAt,
            updatedAt: Date(),
            deletedAt: upload.deletedAt
        )
    }

    private func onlyLocus(in container: ModelContainer) throws -> Locus? {
        try ModelContext(container).fetch(FetchDescriptor<Locus>()).first
    }

    private func insert(_ locus: Locus, in container: ModelContainer) throws {
        let context = ModelContext(container)
        context.insert(locus)
        try context.save()
    }

    // MARK: - Upload

    func testUploadedNoteIsNoLongerPending() async throws {
        let container = try TestSupport.makeContainer()
        try insert(Locus(latitude: 1, longitude: 2, audioFileURL: "a.m4a"), in: container)
        let store = SyncStore(modelContainer: container)

        let uploads = try await store.pendingUploads(currentUserId: me)
        XCTAssertEqual(uploads.count, 1)
        let result = try await store.didUpload(uploads[0], saved: answer(to: uploads[0]))
        XCTAssertEqual(result?.needsAnotherPush, false)

        let remaining = try await store.pendingUploads(currentUserId: me)
        XCTAssertTrue(remaining.isEmpty)
        XCTAssertEqual(try onlyLocus(in: container)?.ownerUserId, me)
    }

    @MainActor
    func testEditDuringUploadIsSentNextTime() async throws {
        let container = try TestSupport.makeContainer()
        try insert(Locus(latitude: 1, longitude: 2, audioFileURL: "a.m4a", transcription: "one"), in: container)
        let store = SyncStore(modelContainer: container)
        let first = try await store.pendingUploads(currentUserId: me)[0]

        // The user edits the note while `first` is on its way.
        let context = container.mainContext
        let locus = try XCTUnwrap(try context.fetch(FetchDescriptor<Locus>()).first)
        try LocusRepository(modelContext: context, currentUserId: { nil }, defaults: TestSupport.makeDefaults())
            .apply(.init(category: .tip, transcription: "two", sharing: .off), to: locus)
        let result = try await store.didUpload(first, saved: answer(to: first))

        XCTAssertEqual(result?.needsAnotherPush, true)
        let pending = try await store.pendingUploads(currentUserId: me)
        XCTAssertEqual(pending.map(\.transcription), ["two"])
    }

    /// The server has seen the note, so from here on a delete needs a tombstone.
    func testUploadedAudioIsPushedAsTheSameEdit() async throws {
        let container = try TestSupport.makeContainer()
        try insert(Locus(latitude: 1, longitude: 2, audioFileURL: "a.m4a"), in: container)
        let store = SyncStore(modelContainer: container)
        let first = try await store.pendingUploads(currentUserId: me)[0]
        _ = try await store.didUpload(first, saved: answer(to: first))
        let before = try XCTUnwrap(try onlyLocus(in: container)).updatedAt

        try await store.didUploadAudio(for: first.id, fileName: "a.m4a", remotePath: "me/a.m4a")

        let pending = try await store.pendingUploads(currentUserId: me)
        XCTAssertEqual(pending.map(\.remoteAudioPath), ["me/a.m4a"])
        XCTAssertEqual(pending.map(\.updatedAt), [before])
    }

    /// The main context may already hold the note in memory when sync changes it.
    @MainActor
    func testScreensSeeWhatSyncChanged() async throws {
        let container = try TestSupport.makeContainer()
        let store = SyncStore(modelContainer: container)
        let id = UUID()
        _ = try await store.merge([makeRemote(id: id)], currentUserId: me)
        let shown = try XCTUnwrap(try container.mainContext.fetch(FetchDescriptor<Locus>()).first)
        XCTAssertEqual(shown.transcription, "remote")

        _ = try await store.merge([makeRemote(
            id: id, transcription: "edited elsewhere", updatedAt: Date(timeIntervalSince1970: 3)
        )], currentUserId: me)
        try await TestSupport.wait(for: {
            let fetched = try? container.mainContext.fetch(FetchDescriptor<Locus>()).first
            return shown.transcription == "edited elsewhere" && fetched?.transcription == "edited elsewhere"
        }, "The change never reached the screen's context")
    }

    func testOtherPeoplesNotesAreNeverUploaded() async throws {
        let container = try TestSupport.makeContainer()
        let locus = Locus(latitude: 1, longitude: 2, audioFileURL: "a.m4a")
        locus.ownerUserId = UUID()
        try insert(locus, in: container)
        let store = SyncStore(modelContainer: container)
        let uploads = try await store.pendingUploads(currentUserId: me)
        XCTAssertTrue(uploads.isEmpty)
    }

    func testTombstoneIsRemovedOnceTheServerHasIt() async throws {
        let container = try TestSupport.makeContainer()
        let locus = Locus(latitude: 1, longitude: 2, audioFileURL: "a.m4a")
        locus.deletedAt = Date()
        try insert(locus, in: container)
        let store = SyncStore(modelContainer: container)
        let upload = try await store.pendingUploads(currentUserId: me)[0]
        XCTAssertNotNil(upload.deletedAt)
        _ = try await store.didUpload(upload, saved: answer(to: upload))
        XCTAssertNil(try onlyLocus(in: container))
    }

    // MARK: - Merge

    func testMergeInsertsUpdatesAndDeletes() async throws {
        let container = try TestSupport.makeContainer()
        let store = SyncStore(modelContainer: container)
        let id = UUID()

        _ = try await store.merge([makeRemote(id: id, path: "me/a.m4a")], currentUserId: me)
        let inserted = try XCTUnwrap(try onlyLocus(in: container))
        XCTAssertEqual(inserted.category, .food)
        XCTAssertFalse(inserted.needsSync)
        XCTAssertEqual(inserted.audioFileURL, "")

        _ = try await store.merge([makeRemote(
            id: id, transcription: "edited elsewhere", updatedAt: Date(timeIntervalSince1970: 3)
        )], currentUserId: me)
        XCTAssertEqual(try onlyLocus(in: container)?.transcription, "edited elsewhere")

        _ = try await store.merge([makeRemote(id: id, deletedAt: Date())], currentUserId: me)
        XCTAssertNil(try onlyLocus(in: container))
    }

    func testMergeKeepsLocalChanges() async throws {
        let container = try TestSupport.makeContainer()
        let id = UUID()
        try insert(
            Locus(id: id, latitude: 1, longitude: 2, audioFileURL: "a.m4a", transcription: "mine"),
            in: container
        )
        let result = try await SyncStore(modelContainer: container)
            .merge([makeRemote(id: id), makeRemote(id: id, deletedAt: Date())], currentUserId: me)
        XCTAssertEqual(try onlyLocus(in: container)?.transcription, "mine")
        XCTAssertTrue(result.orphanedAudio.isEmpty)
    }

    /// The user saved an edit on the main context while a merge was applying the
    /// server's older copy. The merge must not write over it.
    func testMergeDoesNotOverwriteAnEditMadeWhileItRuns() async throws {
        let container = try TestSupport.makeContainer()
        let id = UUID()
        let synced = Locus(id: id, latitude: 1, longitude: 2, audioFileURL: "a.m4a", transcription: "before")
        synced.markSynced(serverUpdatedAt: Date(timeIntervalSince1970: 2))
        try insert(synced, in: container)

        let result = try await SyncStore(modelContainer: container).merge(
            [makeRemote(id: id, transcription: "from the server", updatedAt: Date(timeIntervalSince1970: 3))],
            currentUserId: me,
            beforeCheck: {
                let screen = ModelContext(container)
                var descriptor = FetchDescriptor<Locus>(predicate: #Predicate { $0.id == id })
                descriptor.fetchLimit = 1
                guard let locus = try screen.fetch(descriptor).first else { return }
                locus.transcription = "typed meanwhile"
                locus.markChangedLocally()
                try screen.save()
            }
        )

        let locus = try XCTUnwrap(try onlyLocus(in: container))
        XCTAssertEqual(locus.transcription, "typed meanwhile")
        XCTAssertTrue(locus.needsSync, "The edit still has to go out")
        XCTAssertEqual(result.changedCount, 0)
    }

    /// Counter-check for the test above: with no edit in between, the merge applies.
    func testMergeWithoutAConcurrentEditStillApplies() async throws {
        let container = try TestSupport.makeContainer()
        let id = UUID()
        let synced = Locus(id: id, latitude: 1, longitude: 2, audioFileURL: "a.m4a", transcription: "before")
        synced.markSynced(serverUpdatedAt: Date(timeIntervalSince1970: 2))
        try insert(synced, in: container)

        let result = try await SyncStore(modelContainer: container).merge(
            [makeRemote(id: id, transcription: "from the server", updatedAt: Date(timeIntervalSince1970: 3))],
            currentUserId: me,
            beforeCheck: {}
        )

        XCTAssertEqual(try onlyLocus(in: container)?.transcription, "from the server")
        XCTAssertEqual(result.changedCount, 1)
    }

    // MARK: - Wire format

    func testUploadPayloadMatchesTheContract() throws {
        let id = UUID()
        let upload = LocusUpload(
            id: id,
            latitude: 40.5,
            longitude: -111.25,
            locationName: nil,
            remoteAudioPath: nil,
            transcription: "note",
            category: "Food",
            isShared: false,
            householdId: nil,
            isArchived: false,
            createdAt: Date(timeIntervalSince1970: 0),
            updatedAt: Date(timeIntervalSince1970: 1.5),
            deletedAt: nil
        )
        let data = try JSONEncoder().encode(LocusUploadPayload(upload, userId: me))
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])

        XCTAssertEqual(json["id"] as? String, id.uuidString.lowercased())
        XCTAssertEqual(json["user_id"] as? String, me.uuidString.lowercased())
        XCTAssertEqual(json["location"] as? String, "SRID=4326;POINT(-111.25 40.5)")
        XCTAssertEqual(json["category"] as? String, "food")
        XCTAssertEqual(json["client_updated_at"] as? String, "1970-01-01T00:00:01.500Z")
        // Absent would mean "keep the old value", so un-sharing would never arrive.
        for key in ["household_id", "audio_url", "location_name", "deleted_at"] {
            XCTAssertTrue(json[key] is NSNull, "\(key) should be null")
        }
        // The server owns these.
        for key in ["updated_at", "created_by_name", "latitude", "longitude"] {
            XCTAssertNil(json[key], "\(key) should not be sent")
        }
    }

    func testRowWithoutAPositionIsSkipped() throws {
        func decode(_ position: String) throws -> RemoteLocus? {
            let json = """
            {"id":"\(UUID())","user_id":"\(me)","household_id":null,\(position)
             "location":"0101000020E6100000","audio_url":null,"transcription":null,"category":"tip",
             "is_shared":false,"is_archived":false,"created_at":"2026-01-02T03:04:05+00:00",
             "updated_at":"2026-01-02T03:04:05.123456+00:00","deleted_at":null}
            """
            return try JSONDecoder().decode(LocusRemotePayload.self, from: Data(json.utf8)).remoteLocus
        }
        XCTAssertNil(try decode(""))
        XCTAssertEqual(try decode(#""latitude":1.5,"longitude":2.5,"#)?.longitude, 2.5)
    }

    func testTimestampsWithAnyFraction() throws {
        let base = try XCTUnwrap(ServerTimestamp.date(from: "2026-01-02T03:04:05+00:00"))
        for (text, fraction) in [
            ("2026-01-02T03:04:05Z", 0),
            ("2026-01-02T03:04:05.5Z", 0.5),
            ("2026-01-02T03:04:05.123Z", 0.123),
            ("2026-01-02T03:04:05.123456+00:00", 0.123456),
        ] {
            let date = try XCTUnwrap(ServerTimestamp.date(from: text), text)
            XCTAssertEqual(date.timeIntervalSince(base), fraction, accuracy: 0.00001, text)
        }
        for text in ["", "yesterday", "2026-01-02T03:04:05.Z"] {
            XCTAssertNil(ServerTimestamp.date(from: text), text)
        }
    }
}
