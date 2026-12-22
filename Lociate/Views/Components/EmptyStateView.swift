import SwiftUI

/// Says why there is nothing to see and, where it helps, offers the way out (US-171).
struct EmptyStateView: View {
    /// Nil shows the brand mark: nothing is wrong, there just are no notes yet.
    var systemImage: String?
    let title: String
    let subtitle: String
    var buttonTitle: String?
    var onButtonTap: (() -> Void)?

    var body: some View {
        VStack(spacing: Space.sm) {
            Group {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.largeTitle)
                        .foregroundStyle(Palette.brand)
                } else {
                    BrandMark(size: 64)
                }
            }
            .padding(.bottom, Space.xxs)
            .accessibilityHidden(true)

            Text(title)
                .font(.screenTitle)
                .foregroundStyle(Palette.ink)
                .accessibilityAddTraits(.isHeader)

            Text(subtitle)
                .font(.body)
                .foregroundStyle(Palette.inkSecondary)

            if let buttonTitle, let onButtonTap {
                Button(buttonTitle, action: onButtonTap)
                    .buttonStyle(.primary)
                    .padding(.top, Space.sm)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 360)
        .padding(Space.lg)
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Preset Factories

extension EmptyStateView {
    static func map(onRecord: @escaping () -> Void) -> EmptyStateView {
        EmptyStateView(
            title: String(localized: "Leave Your First Note"),
            subtitle: String(localized: "Say it out loud. It stays pinned to where you are and finds you when you come back."),
            buttonTitle: String(localized: "Record Now"),
            onButtonTap: onRecord
        )
    }

    static func list(onRecord: @escaping () -> Void) -> EmptyStateView {
        EmptyStateView(
            title: String(localized: "No Notes Yet"),
            subtitle: String(localized: "Your voice notes appear here once you have recorded one."),
            buttonTitle: String(localized: "Record a Voice Note"),
            onButtonTap: onRecord
        )
    }

    static func search(_ query: String) -> EmptyStateView {
        EmptyStateView(
            systemImage: "magnifyingglass",
            title: String(localized: "No Results"),
            subtitle: String(localized: "No voice notes match \"\(query)\"")
        )
    }

    static func filter(onShowAll: @escaping () -> Void) -> EmptyStateView {
        EmptyStateView(
            systemImage: "line.3.horizontal.decrease.circle",
            title: String(localized: "Nothing Matches the Filter"),
            subtitle: String(localized: "The filter hides all of your notes."),
            buttonTitle: String(localized: "Show All"),
            onButtonTap: onShowAll
        )
    }

    static func archive() -> EmptyStateView {
        EmptyStateView(
            systemImage: "archivebox",
            title: String(localized: "No Archived Notes"),
            subtitle: String(localized: "Archive a note to stop its alerts and take it off the map without deleting it.")
        )
    }
}

#Preview("Map Empty State") {
    EmptyStateView.map { }
}

#Preview("List Empty State") {
    EmptyStateView.list { }
}

#Preview("Search Empty State") {
    EmptyStateView.search("bakery")
}
