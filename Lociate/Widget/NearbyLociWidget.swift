import SwiftUI
import WidgetKit

struct NearbyLociWidget: Widget {
    let kind = "NearbyLociWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: NearbyLociTimelineProvider()) { entry in
            NearbyLociWidgetView(content: entry.content)
                .containerBackground(Color(.widgetBackground), for: .widget)
        }
        .configurationDisplayName(String(localized: "Nearby Notes"))
        .description(String(localized: "See your nearest voice notes at a glance."))
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct NearbyLociWidgetView: View {
    let content: WidgetContent

    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch content {
        case .notes(let notes) where family == .systemMedium:
            list(notes)
        case .notes(let notes):
            if let nearest = notes.first {
                single(nearest)
            }
        case .noNotes:
            message(
                title: String(localized: "No notes nearby"),
                text: String(localized: "Leave one here to find it again.")
            )
        case .noPlace:
            message(
                title: String(localized: "Where are you?"),
                text: String(localized: "Open Lociate and allow location to see notes near you.")
            )
        case .locked:
            message(
                title: String(localized: "Notes near you"),
                text: String(localized: "The widget is part of Premium and Family.")
            )
            .widgetURL(URL(string: "lociate://paywall/widget"))
        }
    }

    // MARK: - Notes

    private func single(_ note: NearbyNote) -> some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            HStack {
                CategoryBadge(category: note.category)
                Spacer(minLength: Space.xxs)
                Text(note.distance.formattedDistance)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Palette.inkSecondary)
            }

            Text(title(of: note))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Palette.ink)
                .lineLimit(3)
                .privacySensitive()

            Spacer(minLength: 0)

            if let place = note.locationName {
                Text(place)
                    .font(.footnote)
                    .foregroundStyle(Palette.inkSecondary)
                    .lineLimit(1)
                    .privacySensitive()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .combine)
        .widgetURL(note.link)
    }

    private func list(_ notes: [NearbyNote]) -> some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            ForEach(notes) { note in
                // Without a link the row still shows. It just opens the app.
                if let link = note.link {
                    Link(destination: link) { row(note) }
                } else {
                    row(note)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: notes.count == 3 ? .leading : .topLeading)
    }

    private func row(_ note: NearbyNote) -> some View {
        HStack(spacing: Space.sm) {
            CategoryBadge(category: note.category)

            VStack(alignment: .leading, spacing: 0) {
                Text(title(of: note))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                Text(note.locationName ?? note.category.displayName)
                    .font(.footnote)
                    .foregroundStyle(Palette.inkSecondary)
                    .lineLimit(1)
            }
            .privacySensitive()

            Spacer(minLength: 0)

            Text(note.distance.formattedDistance)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Palette.inkSecondary)
        }
        .accessibilityElement(children: .combine)
    }

    private func title(of note: NearbyNote) -> String {
        note.transcription.isEmpty ? String(localized: "Voice Note") : note.transcription
    }

    // MARK: - Nothing to show

    private func message(title: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: Space.xxs) {
            BrandMark(size: 32)
            Spacer(minLength: 0)
            Text(title)
                .font(.sectionTitle)
                .foregroundStyle(Palette.ink)
                .minimumScaleFactor(0.8)
            Text(text)
                .font(.footnote)
                .foregroundStyle(Palette.inkSecondary)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Previews

#Preview("Small", as: .systemSmall) {
    NearbyLociWidget()
} timeline: {
    NearbyLociEntry(date: .now, content: .sample)
    NearbyLociEntry(date: .now, content: .noNotes)
    NearbyLociEntry(date: .now, content: .noPlace)
    NearbyLociEntry(date: .now, content: .locked)
}

#Preview("Medium", as: .systemMedium) {
    NearbyLociWidget()
} timeline: {
    NearbyLociEntry(date: .now, content: .sample)
    NearbyLociEntry(date: .now, content: .locked)
}
