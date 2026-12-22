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

    /// Notes from the household leave with it, so the update has to tell them from those
    /// that another account recorded on this phone.
    func testVersion2StoreKeepsEverythingAndMarksReceivedNotes() throws {
        let me = UUID()
        let ann = UUID()
        do {
            let schema = Schema(versionedSchema: LociateSchemaV2.self)
            let container = try ModelContainer(
                for: schema,
                configurations: ModelConfiguration(schema: schema, url: storeURL)
            )
            let context = ModelContext(container)
            context.insert(UserProfile(id: me, displayName: "Ben"))
            for name in ["received", "mine", "recorded here", "edited", "private"] {
                let id = UUID()
                let locus = LociateSchemaV2.Locus(
                    id: id, latitude: 40, longitude: -111,
                    audioFileURL: name == "recorded here" ? "locus_1.m4a" : "\(id.uuidString.lowercased()).m4a",
                    transcription: name
                )
                locus.ownerUserId = name == "mine" ? me : ann
                locus.isShared = name != "private"
                locus.serverUpdatedAt = Date(timeIntervalSince1970: 5)
                locus.remoteAudioPath = "path"
                locus.needsSync = name == "edited"
                context.insert(locus)
            }
            try context.save()
        }

        let context = ModelContext(try openCurrentStore())
        let loci = try context.fetch(FetchDescriptor<Locus>())
        XCTAssertEqual(loci.count, 5)
        XCTAssertEqual(loci.filter(\.isFromHousehold).map(\.transcription), ["received"])
        XCTAssertEqual(loci.filter(\.needsSync).map(\.transcription), ["edited"])
        XCTAssertTrue(loci.allSatisfy {
            $0.ownerUserId != nil && $0.serverUpdatedAt == Date(timeIntervalSince1970: 5) && $0.remoteAudioPath == "path"
        })
    }

    func testCorruptStoreThrowsAndCanBeSetAside() throws {
        try Data(repeating: 0x5A, count: 8192).write(to: storeURL)
        XCTAssertThrowsError(try openCurrentStore())

        XCTAssertNotNil(try StoreFiles.setAside(storeAt: storeURL, label: "test"))
        XCTAssertNoThrow(try openCurrentStore())
    }
}
