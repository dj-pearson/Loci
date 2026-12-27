import XCTest

@testable import Lociate

/// US-276: Clear Cache treated "the notes could not be read" as "there are no notes" and
/// deleted every recording.
final class StoreFilesTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = try TestSupport.makeDirectory()
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    private func makeFile(_ name: String, age: TimeInterval) throws {
        let url = directory.appendingPathComponent(name)
        try Data(name.utf8).write(to: url)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-age)],
            ofItemAtPath: url.path
        )
    }

    private func fileNames() throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: directory.path))
    }

    private func clean(_ known: () throws -> Set<String>) throws -> Int {
        try StoreFiles.deleteOrphanedRecordings(in: directory, fileExtensions: ["m4a", "caf"], knownFileNames: known)
    }

    func testFailedReadDeletesNothing() throws {
        try makeFile("kept.m4a", age: 1_000_000)
        XCTAssertThrowsError(try clean { throw TestFailure() })
        XCTAssertEqual(try fileNames(), ["kept.m4a"])
    }

    func testOnlyOldUnknownRecordingsAreDeleted() throws {
        try makeFile("known.m4a", age: 1_000_000)
        try makeFile("orphan.m4a", age: 1_000_000)
        try makeFile("cut-off.caf", age: 1_000_000)
        try makeFile("just-recorded.m4a", age: 60)
        try makeFile("notes.txt", age: 1_000_000)

        XCTAssertEqual(try clean { ["known.m4a"] }, 2)
        XCTAssertEqual(try fileNames(), ["known.m4a", "just-recorded.m4a", "notes.txt"])
    }

    func testSettingTheStoreAsideKeepsItsBytes() throws {
        for name in ["Lociate.store", "Lociate.store-wal", "Lociate.store-shm"] {
            try makeFile(name, age: 0)
        }
        let store = directory.appendingPathComponent("Lociate.store")
        let moved = try XCTUnwrap(try StoreFiles.setAside(storeAt: store, label: "1"))

        XCTAssertFalse(FileManager.default.fileExists(atPath: store.path))
        XCTAssertEqual(try Data(contentsOf: moved), Data("Lociate.store".utf8))
        XCTAssertEqual(try fileNames().count, 3)
        XCTAssertNil(try StoreFiles.setAside(storeAt: store, label: "2"), "Nothing left to move")
    }
}
