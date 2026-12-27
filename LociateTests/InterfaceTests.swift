import CoreLocation
import MapKit
import SwiftData
import UIKit
import XCTest

@testable import Lociate

/// What the screens share: the filter, counted text, distances, and the files the app
/// cannot do without.
final class InterfaceTests: XCTestCase {
    private let all = Set(LocusCategory.allCases)
    private let here = CLLocationCoordinate2D(latitude: 51.5, longitude: -0.12)

    // MARK: - Filter

    func testTheFirstTapNarrowsToOneCategory() {
        XCTAssertEqual(LocusCategory.filter(all, afterTapping: .food), [.food])
    }

    func testFurtherTapsAddAndRemove() {
        let two = LocusCategory.filter([.food], afterTapping: .home)
        XCTAssertEqual(two, [.food, .home])
        XCTAssertEqual(LocusCategory.filter(two, afterTapping: .food), [.home])
    }

    func testRemovingTheLastCategoryShowsEverything() {
        XCTAssertEqual(LocusCategory.filter([.food], afterTapping: .food), all)
    }

    /// Tapping "Family" used to hide the family's notes.
    @MainActor
    func testChoosingFamilyShowsTheFamilysNotes() throws {
        let container = try TestSupport.makeContainer()
        let mine = Locus(latitude: 1, longitude: 2, audioFileURL: "", transcription: "mine")
        let theirs = Locus(latitude: 1, longitude: 2, audioFileURL: "", transcription: "theirs")
        theirs.ownerUserId = UUID()
        theirs.isFromHousehold = true
        // Somebody else used this phone before. That does not make them family.
        let earlier = Locus(latitude: 1, longitude: 2, audioFileURL: "", transcription: "earlier account")
        earlier.ownerUserId = UUID()
        for note in [mine, theirs, earlier] {
            container.mainContext.insert(note)
        }
        try container.mainContext.save()

        let viewModel = HomeMapViewModel(locationService: LocationService())
        func shown() -> Set<String> {
            Set(viewModel.filteredLoci(from: [mine, theirs, earlier]).map(\.transcription))
        }
        XCTAssertEqual(shown(), ["mine", "theirs", "earlier account"])
        viewModel.authors = .family
        XCTAssertEqual(shown(), ["theirs"])
        viewModel.authors = .mine
        XCTAssertEqual(shown(), ["mine", "earlier account"])
        viewModel.clearFilters()
        XCTAssertEqual(shown(), ["mine", "theirs", "earlier account"])
    }

    /// Which actions, and which explanation, the screens offer for a note.
    @MainActor
    func testWhatCanBeDoneDependsOnWhereANoteCameFrom() {
        let note = Locus(latitude: 1, longitude: 2, audioFileURL: "", isShared: true, householdId: UUID())
        XCTAssertTrue(note.isMine && note.showsSharing)
        XCTAssertFalse(note.isReadOnly || note.isFromAnotherAccount)

        note.ownerUserId = UUID()
        XCTAssertTrue(note.isFromAnotherAccount)
        XCTAssertFalse(note.isMine || note.isReadOnly || note.showsSharing)

        note.isFromHousehold = true
        XCTAssertTrue(note.isReadOnly && note.showsSharing)
        XCTAssertFalse(note.isMine || note.isFromAnotherAccount)
    }

    // MARK: - Text

    /// US-307: "1 note(s)", and in this app's catalog a wrong lookup shows the key itself.
    func testCountsHaveASingularAndAPlural() {
        XCTAssertEqual(String(localized: "note_count", count: 1), "1 note")
        XCTAssertEqual(String(localized: "note_count", count: 2), "2 notes")
        XCTAssertEqual(String(localized: "archived_notes_count", count: 1), "1 voice note archived")
        XCTAssertEqual(String(localized: "deleted_recordings_count", count: 0), "0 recordings deleted.")
        XCTAssertEqual(String(localized: "failed_attempt_count", count: 3), "3 failed attempts")
    }

    /// The generator writes keys the way Foundation looks them up. If it did not, a
    /// translation would never be found.
    func testInterpolatedTextIsInTheCatalog() throws {
        let url = try XCTUnwrap(Bundle.main.url(
            forResource: "Localizable", withExtension: "strings", subdirectory: nil, localization: "en"
        ))
        let strings = try XCTUnwrap(NSDictionary(contentsOf: url) as? [String: String])
        XCTAssertNotNil(strings["Shared by %@"])
        XCTAssertFalse(strings.keys.contains { $0.contains("\\(") })
    }

    func testDistancesDependOnTheRegion() {
        let distance: Double = 1500
        XCTAssertTrue(distance.formattedDistance(in: Locale(identifier: "de_DE")).contains("km"))
        XCTAssertTrue(distance.formattedDistance(in: Locale(identifier: "en_US")).contains("mi"))
    }

    // MARK: - Map

    /// The height of the map was measured with the width of the screen, so notes above each
    /// other were counted together long before they touched.
    func testNotesClusterAtTheSameDistanceInEveryDirection() {
        let region = MKCoordinateRegion(
            center: here, span: MKCoordinateSpan(latitudeDelta: 0.02, longitudeDelta: 0.02)
        )
        func clusters(north: Double, east: Double) -> Int {
            let meter = 1 / 111_195.0
            let notes = [(0.0, 0.0), (north, east)].map { north, east in
                Locus(
                    latitude: here.latitude + north * meter,
                    longitude: here.longitude + east * meter / cos(here.latitude * .pi / 180),
                    audioFileURL: "",
                    transcription: ""
                )
            }
            return LocusClusterEngine.cluster(
                loci: notes, region: region, screenWidth: 400, thresholdPoints: 44
            ).clusters.count
        }
        // 400 points are 1384 meters here, so 44 are 152.
        XCTAssertEqual(clusters(north: 0, east: 140), 1)
        XCTAssertEqual(clusters(north: 140, east: 0), 1)
        XCTAssertEqual(clusters(north: 0, east: 165), 0)
        XCTAssertEqual(clusters(north: 165, east: 0), 0)
    }

    // MARK: - Files

    func testTheTitleTypefaceIsInTheApp() {
        XCTAssertNotNil(UIFont(name: Typeface.titles, size: 20))
    }

    func testEveryLicenseIsInTheApp() {
        let names = AcknowledgementsView.licenses().map(\.name)
        XCTAssertTrue(names.contains("overpass"))
        XCTAssertTrue(names.contains("supabase-swift"))
        XCTAssertEqual(names.count, Set(names).count)
    }
}

/// US-305: the widget showed notes to plans without it, and said "no notes" when it did
/// not know where the user was.
final class WidgetContentTests: XCTestCase {
    private var settings: WidgetSettings!
    private var container: ModelContainer!
    private let here = CLLocationCoordinate2D(latitude: 51.5, longitude: -0.12)

    override func setUpWithError() throws {
        settings = WidgetSettings(defaults: try TestSupport.makeDefaults())
        container = try TestSupport.makeContainer()
    }

    private func content() -> WidgetContent {
        WidgetContent.current(settings: settings) { container }
    }

    @MainActor
    @discardableResult
    private func addNote(_ text: String, metersNorth: Double, change: (Locus) -> Void = { _ in }) throws -> Locus {
        let locus = Locus(
            latitude: here.latitude + metersNorth / 111_000,
            longitude: here.longitude,
            audioFileURL: "\(text).m4a",
            transcription: text
        )
        change(locus)
        container.mainContext.insert(locus)
        try container.mainContext.save()
        return locus
    }

    @MainActor
    func testEachReasonForAnEmptyWidgetIsItsOwn() throws {
        try addNote("near", metersNorth: 10)
        XCTAssertEqual(content(), .locked)

        settings.isPremium = true
        XCTAssertEqual(content(), .noPlace)

        settings.lastPlace = CLLocationCoordinate2D(latitude: 0, longitude: 0)
        XCTAssertEqual(content(), .noNotes)

        settings.lastPlace = here
        guard case .notes(let notes) = content() else { return XCTFail("no notes") }
        XCTAssertEqual(notes.map(\.transcription), ["near"])
    }

    @MainActor
    func testShowsTheThreeNearestActiveNotes() throws {
        for meters in [900.0, 300, 600, 1200] {
            try addNote("\(Int(meters))", metersNorth: meters)
        }
        try addNote("archived", metersNorth: 1) { $0.isArchived = true }
        try addNote("deleted", metersNorth: 1) { $0.deletedAt = .now }
        try addNote("far", metersNorth: 2500)

        let notes = try WidgetContent.nearest(to: here, in: container.mainContext)
        XCTAssertEqual(notes.map(\.transcription), ["300", "600", "900"])
    }

    @MainActor
    func testTheLinkOpensTheNote() throws {
        let locus = try addNote("near", metersNorth: 10)
        let note = try XCTUnwrap(WidgetContent.nearest(to: here, in: container.mainContext).first)
        XCTAssertEqual(note.link?.absoluteString, "lociate://locus/\(locus.id.uuidString)")
    }
}
