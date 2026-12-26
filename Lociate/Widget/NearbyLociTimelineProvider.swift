import SwiftUI
import WidgetKit

struct NearbyLociEntry: TimelineEntry {
    let date: Date
    let content: WidgetContent
}

struct NearbyLociTimelineProvider: TimelineProvider {
    func placeholder(in context: Context) -> NearbyLociEntry {
        NearbyLociEntry(date: .now, content: .sample)
    }

    func getSnapshot(in context: Context, completion: @escaping (NearbyLociEntry) -> Void) {
        // Only the widget gallery shows examples. Anywhere else this is the real widget.
        completion(context.isPreview ? NearbyLociEntry(date: .now, content: .sample) : currentEntry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<NearbyLociEntry>) -> Void) {
        // The app reloads the widget whenever notes or the plan change. The hourly refresh
        // is for the user having moved (US-178).
        completion(Timeline(entries: [currentEntry()], policy: .after(.now.addingTimeInterval(3600))))
    }

    private func currentEntry() -> NearbyLociEntry {
        let content = WidgetContent.current(settings: WidgetSettings()) {
            try ModelContainerConfiguration.forWidget()
        }
        return NearbyLociEntry(date: .now, content: content)
    }
}

extension WidgetContent {
    /// The examples in the widget gallery.
    static let sample = WidgetContent.notes([
        NearbyNote(
            id: UUID(),
            transcription: String(localized: "Great coffee on the corner, try the cold brew"),
            locationName: String(localized: "Main Street"),
            category: .food,
            distance: 120
        ),
        NearbyNote(
            id: UUID(),
            transcription: String(localized: "Free parking behind the library after six"),
            locationName: String(localized: "Library"),
            category: .parking,
            distance: 340
        ),
        NearbyNote(
            id: UUID(),
            transcription: String(localized: "The trail starts past the second gate on the left"),
            locationName: String(localized: "Oak Ridge Park"),
            category: .outdoor,
            distance: 890
        ),
    ])
}
