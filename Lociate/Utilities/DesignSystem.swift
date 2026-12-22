import SwiftUI
import UIKit

// The look of Lociate: blue, ink and map paper, from the app icon. One brand color, red
// only while recording and for deleting, flat surfaces, and no gradients. The Android app
// and lociate.app use the same values. Colors live in Colors.xcassets, which the widget
// shares; scripts/check-contrast.py checks them.

enum Palette {
    /// The only brand color. For what can be tapped and what is selected.
    static let brand = Color(.accent)
    /// Text and icons on `brand`, and on the category colors.
    static let onBrand = Color(.onBrand)

    static let ink = Color(.ink)
    static let inkSecondary = Color(.inkSecondary)

    /// Behind everything.
    static let paper = Color(.paper)
    /// What stands out from the paper: rows, cards, bars.
    static let card = Color(.card)
    /// Borders and dividers.
    static let line = Color(.line)
    /// Behind something selected.
    static let water = Color(.water)

    /// Recording, deleting and errors.
    static let signal = Color(.signal)
    static let success = Color(.success)
    static let caution = Color(.categoryTip)
}

enum Space {
    static let xxs: CGFloat = 4
    static let xs: CGFloat = 8
    static let sm: CGFloat = 12
    static let md: CGFloat = 16
    static let lg: CGFloat = 24
    static let xl: CGFloat = 32
    static let xxl: CGFloat = 48
}

enum Radius {
    /// Badges and other small things inside a card.
    static let sm: CGFloat = 8
    /// Buttons and fields.
    static let md: CGFloat = 12
    /// Cards.
    static let lg: CGFloat = 16
}

enum Motion {
    /// A control answering a tap.
    static let quick: Animation = .easeOut(duration: 0.18)
    /// Something entering, leaving or moving.
    static let smooth: Animation = .easeInOut(duration: 0.28)
}

enum TapTarget {
    /// The smallest size of anything that can be tapped.
    static let minimum: CGFloat = 44
}

// MARK: - Type

/// Titles are set in Overpass, which was drawn for road signs. Everything else is the
/// system font. Every size follows Dynamic Type.
extension Font {
    static let display = overpass(32, relativeTo: .largeTitle)
    static let screenTitle = overpass(24, relativeTo: .title)
    static let sectionTitle = overpass(19, relativeTo: .title3)

    private static func overpass(_ size: CGFloat, relativeTo style: TextStyle) -> Font {
        .custom(Typeface.titles, size: size, relativeTo: style)
    }
}

enum Typeface {
    static let titles = "Overpass-Bold"
}
