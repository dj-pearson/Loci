import SwiftData
import XCTest

@testable import Lociate

/// US-276: the store had no versions, so any model change risked a launch crash loop.
final class StoreMigrationTests: XCTestCase {
    private var directory: URL!
    private var storeURL: URL!

    override func setUpWithError() throws {
        directory = try TestSupport.makeDirectory()
        storeURL = directory.appendingPathComponent("Lociate.store")
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    private func openCurrentStore() throws -> ModelContainer {
        try ModelContainerConfiguration.makeContainer(
            configuration: ModelConfiguration(schema: ModelContainerConfiguration.schema, url: storeURL)
        )
    }

    /// Writes a store the way the first release did: V1 models and no migration plan.
    private func writeVersion1Store(ids: [UUID]) throws {
        let schema = Schema(LociateSchemaV1.models)
        let container = try ModelContainer(
            for: schema,
            configurations: ModelConfiguration(schema: schema, url: storeURL)
        )
        let context = ModelContext(container)
        for (index, id) in ids.enumerated() {
            let locus = LociateSchemaV1.Locus(
                id: id,
                latitude: 40 + Double(index),
                longitude: -111,
                audioFileURL: "\(index).m4a",
                transcription: "note \(index)"
            )
            locus.isArchived = index == 0
            context.insert(locus)
        }
        context.insert(UserProfile(displayName: "Ann"))
        try context.save()
    }

    func testVersion1StoreOpensWithEveryNoteIntact() throws {
        let ids = (0..<5).map { _ in UUID() }
        try writeVersion1Store(ids: ids)

        let context = ModelContext(try openCurrentStore())
        let loci = try context.fetch(FetchDescriptor<Locus>(sortBy: [SortDescriptor(\.latitude)]))

        XCTAssertEqual(loci.map(\.id), ids)
        XCTAssertEqual(loci.map(\.transcription), (0..<5).map { "note \($0)" })
        XCTAssertEqual(loci.map(\.audioFileURL), (0..<5).map { "\($0).m4a" })
        XCTAssertEqual(loci.map(\.isArchived), [true, false, false, false, false])
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<UserProfile>()), 1)

        // Nothing had ever synced, so everything still has to.
        XCTAssertTrue(loci.allSatisfy { $0.needsSync && !$0.hasReachedServer && $0.deletedAt == nil })
    }

    func testCorruptStoreThrowsAndCanBeSetAside() throws {
        try Data(repeating: 0x5A, count: 8192).write(to: storeURL)
        XCTAssertThrowsError(try openCurrentStore())

        XCTAssertNotNil(try StoreFiles.setAside(storeAt: storeURL, label: "test"))
        XCTAssertNoThrow(try openCurrentStore())
    }
}
