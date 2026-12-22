import SwiftUI
import UIKit

/// The parts of the look that SwiftUI has no way to set.
@MainActor
enum AppAppearance {
    /// Sets navigation bar titles in the title typeface. Call before the first window.
    static func apply() {
        // Alerts and menus take their color from the window.
        UIWindow.appearance().tintColor = UIColor(resource: .accent)
        let bar = UINavigationBar.appearance()
        bar.largeTitleTextAttributes = attributes(size: 32, relativeTo: .largeTitle, largest: 52)
        bar.titleTextAttributes = attributes(size: titleSize, relativeTo: .headline, largest: 24)
    }

    /// The size of an inline title, before Dynamic Type.
    fileprivate static let titleSize: CGFloat = 18

    private static func attributes(
        size: CGFloat, relativeTo style: UIFont.TextStyle, largest: CGFloat
    ) -> [NSAttributedString.Key: Any] {
        guard let font = UIFont(name: Typeface.titles, size: size) else {
            assertionFailure("\(Typeface.titles) is missing from the app")
            return [:]
        }
        return [
            .font: UIFontMetrics(forTextStyle: style).scaledFont(for: font, maximumPointSize: largest),
            .foregroundColor: UIColor(resource: .ink),
        ]
    }
}

extension View {
    /// An inline title on a screen with a map, where the bar falls back to the system font.
    func mapScreenTitle(_ title: String) -> some View {
        navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text(title)
                        .font(.custom(Typeface.titles, size: AppAppearance.titleSize, relativeTo: .headline))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .accessibilityAddTraits(.isHeader)
                }
            }
    }
}
