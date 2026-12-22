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
            updatedAt: Date(timeIntervalSince1970: 2),
            deletedAt: deletedAt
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
        let stillExists = try await store.didUpload(uploads[0], ownerUserId: me, serverUpdatedAt: Date())
        XCTAssertTrue(stillExists)

        let remaining = try await store.pendingUploads(currentUserId: me)
        XCTAssertTrue(remaining.isEmpty)
        XCTAssertEqual(try onlyLocus(in: container)?.ownerUserId, me)
    }

    func testEditDuringUploadIsSentNextTime() async throws {
        let container = try TestSupport.makeContainer()
        try insert(Locus(latitude: 1, longitude: 2, audioFileURL: "a.m4a"), in: container)
        let store = SyncStore(modelContainer: container)
        let first = try await store.pendingUploads(currentUserId: me)[0]
        _ = try await store.didUpload(first, ownerUserId: me, serverUpdatedAt: Date())

        // The recording arrives, which changes the row, while `first` is reported again.
        try await store.didUploadAudio(for: first.id, fileName: "a.m4a", remotePath: "me/a.m4a")
        _ = try await store.didUpload(first, ownerUserId: me, serverUpdatedAt: Date())

        let pending = try await store.pendingUploads(currentUserId: me)
        XCTAssertEqual(pending.map(\.remoteAudioPath), ["me/a.m4a"])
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
        _ = try await store.didUpload(upload, ownerUserId: me, serverUpdatedAt: Date())
        XCTAssertNil(try onlyLocus(in: container))
    }

    // MARK: - Merge

    func testMergeInsertsUpdatesAndDeletes() async throws {
        let container = try TestSupport.makeContainer()
        let store = SyncStore(modelContainer: container)
        let id = UUID()

        _ = try await store.merge([makeRemote(id: id, path: "me/a.m4a")])
        let inserted = try XCTUnwrap(try onlyLocus(in: container))
        XCTAssertEqual(inserted.category, .food)
        XCTAssertFalse(inserted.needsSync)
        XCTAssertEqual(inserted.audioFileURL, "")

        _ = try await store.merge([makeRemote(id: id, transcription: "edited elsewhere")])
        XCTAssertEqual(try onlyLocus(in: container)?.transcription, "edited elsewhere")

        _ = try await store.merge([makeRemote(id: id, deletedAt: Date())])
        XCTAssertNil(try onlyLocus(in: container))
    }

    func testMergeKeepsLocalChanges() async throws {
        let container = try TestSupport.makeContainer()
        let id = UUID()
        try insert(
            Locus(id: id, latitude: 1, longitude: 2, audioFileURL: "a.m4a", transcription: "mine"),
            in: container
        )
        let orphans = try await SyncStore(modelContainer: container)
            .merge([makeRemote(id: id), makeRemote(id: id, deletedAt: Date())])
        XCTAssertEqual(try onlyLocus(in: container)?.transcription, "mine")
        XCTAssertTrue(orphans.isEmpty)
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
            createdByName: nil,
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
