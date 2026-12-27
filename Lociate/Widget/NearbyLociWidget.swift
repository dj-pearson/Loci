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
        .supportedFamilies([
            .systemSmall,
            .systemMedium,
            .accessoryCircular,
            .accessoryRectangular,
            .accessoryInline,
        ])
    }
}

struct NearbyLociWidgetView: View {
    let content: WidgetContent

    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .accessoryCircular, .accessoryRectangular, .accessoryInline:
            AccessoryNearbyView(content: content, family: family)
        default:
            homeScreen
        }
    }

    @ViewBuilder
    private var homeScreen: some View {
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

// MARK: - Lock Screen

/// The Lock Screen and StandBy sizes. They are tinted by the system, so only the
/// category symbol is accented, and transcriptions are hidden while the phone is locked
/// if the user asks for that.
private struct AccessoryNearbyView: View {
    let content: WidgetContent
    let family: WidgetFamily

    var body: some View {
        switch family {
        case .accessoryCircular:
            circular
        case .accessoryInline:
            inline
        default:
            rectangular
        }
    }

    private var nearest: NearbyNote? {
        if case .notes(let notes) = content { return notes.first }
        return nil
    }

    private var link: URL? {
        if case .locked = content { return URL(string: "lociate://paywall/widget") }
        return nearest?.link
    }

    private var symbol: String {
        nearest?.category.systemImageName ?? "mappin.and.ellipse"
    }

    private func title(of note: NearbyNote) -> String {
        note.transcription.isEmpty ? String(localized: "Voice Note") : note.transcription
    }

    /// One line for the states with no note to show.
    private var statusText: String {
        switch content {
        case .notes:
            String(localized: "Notes near you")
        case .noNotes:
            String(localized: "No notes nearby")
        case .noPlace:
            String(localized: "Open Lociate to see notes near you")
        case .locked:
            String(localized: "Widget needs Premium")
        }
    }

    private var circular: some View {
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: 0) {
                Image(systemName: symbol)
                    .font(.body.weight(.semibold))
                    .widgetAccentable()
                if let nearest {
                    Text(nearest.distance.formattedDistance)
                        .font(.caption2.weight(.semibold))
                        .minimumScaleFactor(0.6)
                        .lineLimit(1)
                }
            }
            .padding(2)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(nearest.map {
            String(localized: "Nearest note, \($0.distance.formattedDistance) away")
        } ?? statusText)
        .widgetURL(link)
    }

    private var inline: some View {
        Group {
            if let nearest {
                Label {
                    Text(String(localized: "\(nearest.distance.formattedDistance): \(title(of: nearest))"))
                        .privacySensitive()
                } icon: {
                    Image(systemName: symbol)
                }
            } else {
                Label(statusText, systemImage: symbol)
            }
        }
        .widgetURL(link)
    }

    private var rectangular: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .widgetAccentable()
                Text(nearest.map { $0.distance.formattedDistance } ?? String(localized: "Lociate"))
                    .widgetAccentable()
            }
            .font(.headline)

            if let nearest {
                Text(title(of: nearest))
                    .font(.body)
                    .lineLimit(2)
                    .privacySensitive()
            } else {
                Text(statusText)
                    .font(.body)
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .widgetURL(link)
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

#Preview("Lock Screen rectangular", as: .accessoryRectangular) {
    NearbyLociWidget()
} timeline: {
    NearbyLociEntry(date: .now, content: .sample)
    NearbyLociEntry(date: .now, content: .noNotes)
    NearbyLociEntry(date: .now, content: .locked)
}

#Preview("Lock Screen circular", as: .accessoryCircular) {
    NearbyLociWidget()
} timeline: {
    NearbyLociEntry(date: .now, content: .sample)
    NearbyLociEntry(date: .now, content: .noPlace)
}

#Preview("Lock Screen inline", as: .accessoryInline) {
    NearbyLociWidget()
} timeline: {
    NearbyLociEntry(date: .now, content: .sample)
    NearbyLociEntry(date: .now, content: .locked)
}
