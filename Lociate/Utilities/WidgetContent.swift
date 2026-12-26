import CoreLocation
import Foundation
import SwiftData

/// What the app tells the widget, through the app group.
struct WidgetSettings {
    enum Key: String, CaseIterable {
        case latitude = "widget_last_latitude"
        case longitude = "widget_last_longitude"
        case isPremium = "widget_is_premium"
    }

    var defaults = UserDefaults(suiteName: ModelContainerConfiguration.appGroupIdentifier)

    /// Whether the plan includes the widget.
    var isPremium: Bool {
        get { defaults?.bool(forKey: Key.isPremium.rawValue) ?? false }
        nonmutating set { defaults?.set(newValue, forKey: Key.isPremium.rawValue) }
    }

    /// Where the user was last. Nil if Lociate has never known, or may not.
    var lastPlace: CLLocationCoordinate2D? {
        get {
            guard let latitude = defaults?.object(forKey: Key.latitude.rawValue) as? Double,
                  let longitude = defaults?.object(forKey: Key.longitude.rawValue) as? Double
            else { return nil }
            return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        }
        nonmutating set {
            defaults?.set(newValue?.latitude, forKey: Key.latitude.rawValue)
            defaults?.set(newValue?.longitude, forKey: Key.longitude.rawValue)
        }
    }
}

/// A note as the widget shows it.
struct NearbyNote: Identifiable, Equatable {
    let id: UUID
    let transcription: String
    let locationName: String?
    let category: LocusCategory
    let distance: CLLocationDistance

    /// The link `NavigationRouter` opens the note with.
    var link: URL? {
        URL(string: "lociate://locus/\(id.uuidString)")
    }
}

/// Everything the widget can have to say.
enum WidgetContent: Equatable {
    /// The plan has no widget.
    case locked
    /// Nothing can be near an unknown place.
    case noPlace
    case noNotes
    /// The nearest notes, at least one.
    case notes([NearbyNote])

    /// How far away a note still counts as near.
    private static let radius: CLLocationDistance = 2000
    private static let limit = 3

    static func current(settings: WidgetSettings, open: () throws -> ModelContainer) -> WidgetContent {
        guard settings.isPremium else { return .locked }
        guard let place = settings.lastPlace else { return .noPlace }
        guard let container = try? open(),
              let notes = try? nearest(to: place, in: ModelContext(container)), !notes.isEmpty
        else { return .noNotes }
        return .notes(notes)
    }

    static func nearest(to place: CLLocationCoordinate2D, in context: ModelContext) throws -> [NearbyNote] {
        // US-178: A box in the query, so that not every note is loaded to show three.
        let latitudeDelta = radius / 111_000
        let longitudeDelta = latitudeDelta / max(0.0001, cos(place.latitude * .pi / 180))
        let (south, north) = (place.latitude - latitudeDelta, place.latitude + latitudeDelta)
        let (west, east) = (place.longitude - longitudeDelta, place.longitude + longitudeDelta)

        let descriptor = FetchDescriptor<Locus>(
            predicate: #Predicate<Locus> { locus in
                locus.isArchived == false
                    && locus.latitude >= south
                    && locus.latitude <= north
                    && locus.longitude >= west
                    && locus.longitude <= east
            }
        )
        // Deleted notes wait in the store for sync. Checked outside the predicate, which is
        // already as long as the compiler handles comfortably.
        return try context.fetch(descriptor)
            .filter { $0.deletedAt == nil }
            .map { ($0, $0.coordinate.distance(to: place)) }
            .filter { $0.1 <= radius }
            .sorted { $0.1 < $1.1 }
            .prefix(limit)
            .map { locus, distance in
                NearbyNote(
                    id: locus.id,
                    transcription: locus.transcription,
                    locationName: locus.locationName,
                    category: locus.category,
                    distance: distance
                )
            }
    }
}
