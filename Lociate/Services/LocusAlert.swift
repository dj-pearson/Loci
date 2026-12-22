import Foundation

/// What a proximity alert says about one note. A plain copy, so it never keeps a
/// SwiftData object alive.
struct LocusAlert: Equatable, Sendable {
    static let maxBodyLength = 100

    let locusId: UUID
    let title: String
    let subtitle: String
    let body: String

    /// Someone else's note: it can be read but not archived.
    let isReadOnly: Bool

    /// For the combined notice after quiet hours.
    let placeName: String

    /// - Parameter isMine: False if someone else shares the note with the user.
    init(locus: Locus, isMine: Bool, now: Date = Date()) {
        isReadOnly = !isMine
        locusId = locus.id
        placeName = locus.locationName ?? String(localized: "An unnamed place")

        let category = locus.category.displayName
        if !isMine, let author = locus.createdByName {
            title = String(localized: "\(author) left a note here:")
            // The title does not name the place, so the subtitle has to.
            subtitle = locus.locationName.map { "\($0) · \(category)" } ?? category
        } else {
            title = locus.locationName ?? String(localized: "You left a note here")
            let formatter = RelativeDateTimeFormatter()
            formatter.unitsStyle = .full
            subtitle = "\(category) · \(formatter.localizedString(for: locus.createdAt, relativeTo: now))"
        }

        let text = locus.transcription.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty {
            body = String(localized: "Voice note, tap to listen")
        } else if text.count > Self.maxBodyLength {
            body = String(text.prefix(Self.maxBodyLength)) + "..."
        } else {
            body = text
        }
    }
}
