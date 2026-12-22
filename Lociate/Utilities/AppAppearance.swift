import UIKit

/// The parts of the look that SwiftUI has no way to set.
@MainActor
enum AppAppearance {
    /// Sets navigation bar titles in the title typeface. Call before the first window.
    static func apply() {
        let bar = UINavigationBar.appearance()
        bar.largeTitleTextAttributes = attributes(size: 32, relativeTo: .largeTitle, largest: 52)
        bar.titleTextAttributes = attributes(size: 18, relativeTo: .headline, largest: 24)
    }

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
