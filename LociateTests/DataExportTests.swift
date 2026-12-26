import CryptoKit
import SwiftData
import XCTest

@testable import Lociate

/// US-296: exports held encrypted recordings nothing could play, hid failures, and left
/// readable copies of the notes behind.
final class DataExportTests: XCTestCase {
    private var documents: URL!
    private var temporary: URL!
    private var service: DataExportService!
    private let audio = Data([0, 0, 0, 24]) + Data("ftypM4A rest of the recording".utf8)

    override func setUpWithError() throws {
        AudioEncryptionService.keyOverrideForTesting = SymmetricKey(size: .bits256)
        documents = try TestSupport.makeDirectory()
        temporary = try TestSupport.makeDirectory()
        service = DataExportService(documentsDirectory: documents, temporaryDirectory: temporary)
    }

    override func tearDownWithError() throws {
        AudioEncryptionService.keyOverrideForTesting = nil
        try FileManager.default.removeItem(at: documents)
        try FileManager.default.removeItem(at: temporary)
    }

    private func source(_ file: String, contents: Data? = nil, place: String? = nil, remotePath: String? = nil) throws
        -> DataExportService.Source {
        if let contents {
            try contents.write(to: documents.appendingPathComponent(file))
        }
        let locus = Locus(
            latitude: 40, longitude: -111, locationName: place, audioFileURL: file, transcription: "Milk",
            createdByName: "Ann", householdId: UUID(), createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            isArchived: true
        )
        locus.remoteAudioPath = remotePath
        return DataExportService.Source(locus)
    }

    func testRecordingsArePlayableAndListedInTheJSON() throws {
        let sources = [
            try source("a.m4a", contents: AudioEncryptionService.encrypt(data: audio), place: "Home/Garage: 2"),
            // Same minute and place, and never encrypted.
            try source("b.m4a", contents: audio, place: "Home/Garage: 2"),
        ]
        let folder = temporary.appendingPathComponent("staged", isDirectory: true)
        let notes = try service.stage(
            sources, profile: .init(displayName: "Ann", subscriptionTier: "family"), in: folder
        )

        XCTAssertEqual(notes.map(\.audio), [.included, .included])
        XCTAssertEqual(Set(notes.compactMap(\.audioFile)).count, 2, "Neither replaces the other")

        let json = try JSONSerialization.jsonObject(
            with: Data(contentsOf: folder.appendingPathComponent("loci.json"))
        )
        let entries = try XCTUnwrap(json as? [[String: Any]])
        XCTAssertEqual(entries.count, 2)
        for entry in entries {
            let path = try XCTUnwrap(entry["audioFile"] as? String)
            XCTAssertEqual(path.split(separator: "/").count, 2, path)
            let exported = try Data(contentsOf: folder.appendingPathComponent(path))
            XCTAssertEqual(exported.subdata(in: 4..<8), Data("ftyp".utf8))
            XCTAssertEqual(exported, audio)
            XCTAssertEqual(entry["createdByName"] as? String, "Ann")
            XCTAssertEqual(entry["isArchived"] as? Bool, true)
            XCTAssertNotNil(entry["householdId"])
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("profile.json").path))
    }

    func testMissingRecordingsAreReported() throws {
        let notes = try service.stage(
            [
                try source("damaged.m4a", contents: Data(repeating: 7, count: 64)),
                try source("gone.m4a"),
                try source("cloud.m4a", remotePath: "owner/cloud.m4a"),
            ],
            profile: nil,
            in: temporary.appendingPathComponent("staged", isDirectory: true)
        )
        XCTAssertEqual(notes.map(\.audio), [.unreadable, .missing, .notDownloaded])
        XCTAssertTrue(notes.allSatisfy { $0.audioFile == nil })
    }

    func testOneZipThatIsGoneAfterSharing() async throws {
        let export = try await service.export(
            [try source("a.m4a", contents: audio), try source("gone.m4a", place: "Shed")],
            profile: nil
        )
        XCTAssertEqual(export.archive.pathExtension, "zip")
        XCTAssertEqual(try Data(contentsOf: export.archive).prefix(2), Data("PK".utf8))
        XCTAssertEqual(export.withoutRecording.count, 1)
        XCTAssertTrue(try XCTUnwrap(export.withoutRecording.first).hasPrefix("Shed"))

        let left = try FileManager.default.contentsOfDirectory(atPath: export.archive.deletingLastPathComponent().path)
        XCTAssertEqual(left, [export.archive.lastPathComponent], "The unzipped copy is deleted at once")

        service.deleteExports()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: temporary.path), [])
    }
}
