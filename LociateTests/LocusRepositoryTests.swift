import SwiftData
import XCTest

@testable import Lociate

/// US-279: the detail screen deleted the recording first and then failed to delete the
/// note, because its view model had no context.
final class LocusRepositoryTests: XCTestCase {
    @MainActor
    private final class Fixture {
        let container: ModelContainer
        let directory: URL
        var saveFails = false
        private(set) var repository: LocusRepository!

        var context: ModelContext { container.mainContext }

        init() throws {
            container = try TestSupport.makeContainer()
            directory = try TestSupport.makeDirectory()
            repository = LocusRepository(
                modelContext: container.mainContext,
                documentsDirectory: directory,
                save: { [unowned self] context in
                    if self.saveFails { throw TestFailure() }
                    try context.save()
                }
            )
        }

        func makeLocus(_ fileName: String = "note.m4a") throws -> Locus {
            try Data("audio".utf8).write(to: directory.appendingPathComponent(fileName))
            let locus = Locus(latitude: 1, longitude: 2, audioFileURL: fileName, transcription: "before")
            try repository.create(locus)
            return locus
        }

        func fileExists(_ fileName: String = "note.m4a") -> Bool {
            FileManager.default.fileExists(atPath: directory.appendingPathComponent(fileName).path)
        }

        func count() throws -> Int {
            try context.fetchCount(FetchDescriptor<Locus>())
        }

        func viewModel(for locus: Locus) -> LocusDetailViewModel {
            LocusDetailViewModel(locus: locus, modelContext: context, repository: repository)
        }
    }

    // MARK: - Delete

    @MainActor
    func testDeleteFromTheDetailScreenRemovesTheNoteAndItsFile() throws {
        let fixture = try Fixture()
        let locus = try fixture.makeLocus()

        XCTAssertTrue(fixture.viewModel(for: locus).deleteLocus())
        XCTAssertEqual(try fixture.count(), 0)
        XCTAssertFalse(fixture.fileExists())
    }

    @MainActor
    func testFailedDeleteKeepsTheFileAndReportsAnError() throws {
        let fixture = try Fixture()
        let locus = try fixture.makeLocus()
        let viewModel = fixture.viewModel(for: locus)

        fixture.saveFails = true
        XCTAssertFalse(viewModel.deleteLocus())
        XCTAssertNotNil(viewModel.errorMessage)
        XCTAssertTrue(fixture.fileExists())

        // Rolled back: a later save must not carry the delete out after all.
        try fixture.context.save()
        XCTAssertEqual(try fixture.count(), 1)
    }

    @MainActor
    func testDeletingASyncedNoteLeavesATombstone() throws {
        let fixture = try Fixture()
        let locus = try fixture.makeLocus()
        let household = UUID()
        try fixture.repository.setSharing(.on(householdId: household, createdByName: "Ann"), for: locus)
        locus.markSynced(serverUpdatedAt: Date())

        try fixture.repository.delete([locus])
        XCTAssertEqual(try fixture.count(), 1)
        XCTAssertNotNil(locus.deletedAt)
        XCTAssertTrue(locus.needsSync)
        XCTAssertEqual(locus.householdId, household, "Family members have to receive the deletion")
        XCTAssertFalse(fixture.fileExists())
        XCTAssertTrue(TierEnforcement.canCreateLocus(tier: .free, modelContext: fixture.context))
    }

    // MARK: - Edit

    @MainActor
    func testEditsAreSavedTogetherAndMarkedForSync() throws {
        let fixture = try Fixture()
        let locus = try fixture.makeLocus()
        locus.markSynced(serverUpdatedAt: Date())
        try fixture.context.save()

        let household = UUID()
        XCTAssertTrue(fixture.viewModel(for: locus).applyEdits(.init(
            category: .food,
            transcription: "after",
            sharing: .on(householdId: household, createdByName: "Ann")
        )))
        XCTAssertEqual(locus.category, .food)
        XCTAssertEqual(locus.transcription, "after")
        XCTAssertEqual(locus.householdId, household)
        XCTAssertEqual(locus.createdByName, "Ann")
        XCTAssertTrue(locus.needsSync)
        XCTAssertEqual(locus.syncStatus, .modified)

        try fixture.repository.setSharing(.off, for: locus)
        XCTAssertFalse(locus.isShared)
        XCTAssertNil(locus.householdId)
        XCTAssertNil(locus.createdByName)
    }

    @MainActor
    func testSharingNeedsAHousehold() {
        XCTAssertNil(LocusRepository.Sharing(isShared: true, household: nil, author: nil))
        XCTAssertEqual(LocusRepository.Sharing(isShared: false, household: nil, author: nil), .off)
    }

    @MainActor
    func testReRecordingKeepsTheOldFileUntilTheNoteIsSaved() throws {
        let fixture = try Fixture()
        let locus = try fixture.makeLocus()
        locus.remoteAudioPath = "owner/note.m4a"
        let newURL = fixture.directory.appendingPathComponent("new.m4a")
        try Data("new".utf8).write(to: newURL)

        fixture.saveFails = true
        XCTAssertFalse(fixture.viewModel(for: locus).replaceAudio(newFileURL: newURL, newTranscription: "after"))
        XCTAssertTrue(fixture.fileExists())
        XCTAssertEqual(locus.audioFileURL, "note.m4a", "A failed save must not show as saved")
        XCTAssertEqual(locus.transcription, "before")
        XCTAssertEqual(locus.remoteAudioPath, "owner/note.m4a")

        fixture.saveFails = false
        XCTAssertTrue(fixture.viewModel(for: locus).replaceAudio(newFileURL: newURL, newTranscription: "after"))
        XCTAssertFalse(fixture.fileExists())
        XCTAssertTrue(fixture.fileExists("new.m4a"))
        XCTAssertEqual(locus.audioFileURL, "new.m4a")
        XCTAssertNil(locus.remoteAudioPath, "The uploaded recording is the old one")
    }

    /// Choices made in the edit sheet before re-recording are saved with the recording.
    @MainActor
    func testReplacingTheAudioKeepsTheOtherEdits() throws {
        let fixture = try Fixture()
        let locus = try fixture.makeLocus()
        let household = UUID()
        let newURL = fixture.directory.appendingPathComponent("new.m4a")
        try Data("new".utf8).write(to: newURL)

        XCTAssertTrue(fixture.viewModel(for: locus).replaceAudio(
            newFileURL: newURL, newTranscription: "after",
            category: .parking, sharing: .on(householdId: household, createdByName: "Ann")
        ))
        XCTAssertEqual(locus.category, .parking)
        XCTAssertTrue(locus.isShared)
        XCTAssertEqual(locus.householdId, household)

        XCTAssertTrue(fixture.viewModel(for: locus).replaceAudio(
            newFileURL: newURL, newTranscription: "again", category: .parking, sharing: .off
        ))
        XCTAssertFalse(locus.isShared, "The new recording must not reach the family")
    }

    // MARK: - Archive

    @MainActor
    func testFailedArchiveAndSharingLeaveTheNoteAsItWas() throws {
        let fixture = try Fixture()
        let locus = try fixture.makeLocus()
        let updatedAt = locus.updatedAt

        fixture.saveFails = true
        XCTAssertThrowsError(try fixture.repository.setArchived(true, for: [locus]))
        XCTAssertThrowsError(try fixture.repository.setSharing(
            .on(householdId: UUID(), createdByName: "Ann"), for: locus
        ))
        XCTAssertFalse(locus.isArchived)
        XCTAssertFalse(locus.isShared)
        XCTAssertNil(locus.householdId)
        XCTAssertEqual(locus.updatedAt, updatedAt)
    }

    @MainActor
    func testArchiveAndUndo() throws {
        let fixture = try Fixture()
        let loci = [try fixture.makeLocus("a.m4a"), try fixture.makeLocus("b.m4a")]
        try fixture.repository.setArchived(true, for: loci)
        XCTAssertTrue(loci.allSatisfy(\.isArchived))
        try fixture.repository.setArchived(false, for: loci)
        XCTAssertTrue(loci.allSatisfy { !$0.isArchived })
    }

    @MainActor
    func testAudioIsResolvedByFileName() {
        let documents = URL(fileURLWithPath: "/current/Documents", isDirectory: true)
        XCTAssertEqual(
            LocusRepository.audioURL(for: "/old-container/Documents/a.m4a", in: documents)?.path,
            "/current/Documents/a.m4a"
        )
        XCTAssertNil(LocusRepository.audioURL(for: "", in: documents), "Never the directory itself")
    }
}
