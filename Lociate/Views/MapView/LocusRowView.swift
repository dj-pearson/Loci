import CoreLocation
import SwiftUI

/// A note in a list: what was said, where, when and how far away.
struct LocusRowView: View {
    let locus: Locus
    let userLocation: CLLocation?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        // Beside the badge there would be room for a word per line at the largest sizes.
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.xs))
            : AnyLayout(HStackLayout(alignment: .top, spacing: Space.sm))

        layout {
            CategoryBadge(category: locus.category)

            VStack(alignment: .leading, spacing: Space.xxs) {
                Text(locus.transcription.isEmpty ? String(localized: "Voice Note") : locus.transcription)
                    .font(.body.weight(.medium))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 4 : 2)
                    .foregroundStyle(Palette.ink)

                if let name = locus.locationName {
                    Text(name)
                        .font(.subheadline)
                        .foregroundStyle(Palette.inkSecondary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                }

                Text(details)
                    .font(.footnote)
                    .foregroundStyle(Palette.inkSecondary)

                if locus.showsSharing {
                    // A label would take the wide icon column of the list.
                    HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                        Image(systemName: "person.2.fill")
                        Text(sharedText)
                    }
                    .font(.footnote)
                    .foregroundStyle(Palette.brand)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, Space.xxs)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenText)
    }

    /// When, and how far away if that is known.
    private var details: String {
        [
            locus.createdAt.formatted(.relative(presentation: .named)),
            userLocation.map { locus.coordinate.distance(to: $0.coordinate).formattedDistance },
        ]
        .compactMap { $0 }
        .joined(separator: " \u{00B7} ")
    }

    private var sharedText: String {
        if !locus.isMine, let name = locus.createdByName {
            return String(localized: "Shared by \(name)")
        }
        return String(localized: "Shared with family")
    }

    private var spokenText: String {
        [
            locus.transcription.isEmpty ? String(localized: "Voice Note") : locus.transcription,
            locus.category.displayName,
            locus.locationName,
            details,
            locus.showsSharing ? sharedText : nil,
        ]
        .compactMap { $0 }
        .formatted(.list(type: .and, width: .narrow))
    }
}
