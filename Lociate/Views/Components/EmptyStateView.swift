import SwiftUI

/// Says why there is nothing to see and, where it helps, offers the way out (US-171).
struct EmptyStateView: View {
    let systemImage: String
    let title: String
    let subtitle: String
    var buttonTitle: String?
    var onButtonTap: (() -> Void)?

    var body: some View {
        VStack(spacing: DesignSystem.Space.sm) {
            Image(systemName: systemImage)
                .font(.largeTitle)
                .foregroundStyle(Theme.primary)
                .accessibilityHidden(true)

            Text(title)
                .font(.title3.weight(.semibold))
                .foregroundStyle(Theme.textPrimary)
                .multilineTextAlignment(.center)

            Text(subtitle)
                .font(.body)
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)

            if let buttonTitle, let onButtonTap {
                Button(action: onButtonTap) {
                    Text(buttonTitle)
                        .fontWeight(.semibold)
                        .frame(minHeight: 32)
                }
                .buttonStyle(.borderedProminent)
                .padding(.top, DesignSystem.Space.xs)
            }
        }
        .padding(DesignSystem.Space.lg)
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Preset Factories

extension EmptyStateView {
    static func map(onRecord: @escaping () -> Void) -> EmptyStateView {
        EmptyStateView(
            systemImage: "mappin.and.ellipse",
            title: String(localized: "Drop Your First Locus"),
            subtitle: String(localized: "Record a voice note to pin it to your current location."),
            buttonTitle: String(localized: "Record Now"),
            onButtonTap: onRecord
        )
    }

    static func list(onRecord: @escaping () -> Void) -> EmptyStateView {
        EmptyStateView(
            systemImage: "list.bullet.rectangle",
            title: String(localized: "No Loci Yet"),
            subtitle: String(localized: "Your voice notes will appear here once you start recording."),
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
