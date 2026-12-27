import CoreLocation
import SwiftData
import XCTest

@testable import Lociate

/// US-299, US-300: the list searched only the page it had loaded, and could show two
/// empty states at once.
final class LocusListContentsTests: XCTestCase {
    @MainActor
    private func makeLoci(_ count: Int, now: Date = Date()) -> [Locus] {
        (0..<count).map { index in
            Locus(
                latitude: 40 + Double(index) / 100,
                longitude: -111,
                audioFileURL: "\(index).m4a",
                transcription: "note number \(index)",
                createdAt: now.addingTimeInterval(-Double(index) * 86_400)
            )
        }
    }

    @MainActor
    private func contents(
        _ all: [Locus], filtered: [Locus]? = nil, query: String = "",
        sortOrder: LocusSortOrder = .newest, location: CLLocationCoordinate2D? = nil
    ) -> LocusListContents {
        LocusListContents(all: all, filtered: filtered ?? all, query: query, sortOrder: sortOrder, location: location)
    }

    @MainActor
    func testSearchReachesEveryNote() {
        let loci = makeLoci(60)
        loci[44].locationName = "Caf\u{E9} Luna"
        let result = contents(loci, query: "  cafe luna ")
        XCTAssertEqual(result.loci.map(\.id), [loci[44].id])
        XCTAssertNil(result.emptyState)
        XCTAssertEqual(contents(loci).loci.count, 60)
    }

    @MainActor
    func testThereIsOneReasonForAnEmptyList() {
        let loci = makeLoci(3)
        XCTAssertEqual(contents([], query: "milk").emptyState, .noNotes)
        XCTAssertEqual(contents(loci, filtered: [], query: "milk").emptyState, .hiddenByFilter)
        XCTAssertEqual(contents(loci, query: " milk ").emptyState, .noResults(query: "milk"))
    }

    @MainActor
    func testSortOrders() {
        let loci = makeLoci(3)
        let ids = loci.map(\.id)
        let here = CLLocationCoordinate2D(latitude: 40.02, longitude: -111)
        XCTAssertEqual(contents(loci, sortOrder: .oldest).loci.map(\.id), ids.reversed())
        XCTAssertEqual(contents(loci, sortOrder: .nearest, location: here).loci.map(\.id), ids.reversed())
        XCTAssertEqual(contents(loci, sortOrder: .nearest).loci.map(\.id), ids, "Newest first without a location")
    }

    @MainActor
    func testSectionsHoldEveryNoteOnce() {
        let now = Date()
        let loci = makeLoci(20, now: now)
        for order in LocusSortOrder.allCases {
            let result = contents(loci, sortOrder: order)
            let sections = result.sections(now: now)
            XCTAssertEqual(sections.flatMap(\.loci).map(\.id), result.loci.map(\.id))
            XCTAssertEqual(sections.count, order == .nearest ? 1 : 3)
        }
        XCTAssertTrue(contents([]).sections(now: now).isEmpty)
    }

    /// The list draws once more before the query drops a deleted note.
    @MainActor
    func testADeletedNoteIsNotRead() throws {
        let container = try TestSupport.makeContainer()
        let context = container.mainContext
        let loci = makeLoci(2)
        loci.forEach(context.insert)
        try context.save()
        context.delete(loci[0])

        let viewModel = HomeMapViewModel(locationService: LocationService())
        XCTAssertEqual(viewModel.filteredLoci(from: loci).map(\.id), [loci[1].id])
    }
}
