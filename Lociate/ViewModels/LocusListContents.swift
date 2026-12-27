import CoreLocation
import Foundation

enum LocusSortOrder: String, CaseIterable, Identifiable {
    case nearest
    case newest
    case oldest

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .nearest: String(localized: "Nearest")
        case .newest: String(localized: "Newest")
        case .oldest: String(localized: "Oldest")
        }
    }
}

/// What the list shows: the notes in order, or the one reason there are none.
@MainActor
struct LocusListContents {
    enum EmptyState: Equatable {
        case noNotes
        case noResults(query: String)
        case hiddenByFilter
    }

    let loci: [Locus]
    let emptyState: EmptyState?
    private let sortOrder: LocusSortOrder

    /// - Parameters:
    ///   - all: Every active note.
    ///   - filtered: Those the category and family filters let through.
    ///   - query: What to search for. Blank shows everything.
    ///   - location: Where the user is. Without it, "nearest" falls back to newest first.
    init(
        all: [Locus],
        filtered: [Locus],
        query: String,
        sortOrder: LocusSortOrder,
        location: CLLocationCoordinate2D?
    ) {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = query.isEmpty ? filtered : filtered.filter { Self.matches($0, query) }
        self.sortOrder = sortOrder
        loci = Self.sorted(matches, by: sortOrder, from: location)

        if !loci.isEmpty {
            emptyState = nil
        } else if all.isEmpty {
            emptyState = .noNotes
        } else if filtered.isEmpty {
            emptyState = .hiddenByFilter
        } else {
            emptyState = .noResults(query: query)
        }
    }

    private static func matches(_ locus: Locus, _ query: String) -> Bool {
        [locus.transcription, locus.locationName ?? "", locus.category.displayName]
            .contains { $0.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }

    private static func sorted(
        _ loci: [Locus],
        by order: LocusSortOrder,
        from location: CLLocationCoordinate2D?
    ) -> [Locus] {
        switch order {
        case .oldest:
            return loci.sorted { $0.createdAt < $1.createdAt }
        case .nearest:
            guard let location else { fallthrough }
            return loci
                .map { (locus: $0, distance: $0.coordinate.distance(to: location)) }
                .sorted { $0.distance < $1.distance }
                .map(\.locus)
        case .newest:
            return loci.sorted { $0.createdAt > $1.createdAt }
        }
    }

    // MARK: - Sections

    /// Grouped by age, or one group without a title when sorted by distance.
    func sections(now: Date = Date(), calendar: Calendar = .current) -> [(title: String, loci: [Locus])] {
        guard !loci.isEmpty else { return [] }
        guard sortOrder != .nearest else { return [(title: "", loci: loci)] }

        let startOfToday = calendar.startOfDay(for: now)
        let startOfWeek = calendar.date(byAdding: .day, value: -7, to: startOfToday) ?? startOfToday
        let today = loci.filter { $0.createdAt >= startOfToday }
        let thisWeek = loci.filter { $0.createdAt < startOfToday && $0.createdAt >= startOfWeek }
        let earlier = loci.filter { $0.createdAt < startOfWeek }

        let sections = [
            (title: String(localized: "Today"), loci: today),
            (title: String(localized: "This Week"), loci: thisWeek),
            (title: String(localized: "Earlier"), loci: earlier),
        ].filter { !$0.loci.isEmpty }
        return sortOrder == .oldest ? sections.reversed() : sections
    }
}
