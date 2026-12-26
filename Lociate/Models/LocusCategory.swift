import SwiftUI

enum LocusCategory: String, Codable, CaseIterable, Identifiable {
    case general
    case food
    case shopping
    case parking
    case health
    case travel
    case tip
    case warning
    case home
    case outdoor

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .general: String(localized: "General")
        case .food: String(localized: "Food")
        case .shopping: String(localized: "Shopping")
        case .parking: String(localized: "Parking")
        case .health: String(localized: "Health")
        case .travel: String(localized: "Travel")
        case .tip: String(localized: "Tip")
        case .warning: String(localized: "Warning")
        case .home: String(localized: "Home")
        case .outdoor: String(localized: "Outdoor")
        }
    }

    var systemImageName: String {
        switch self {
        case .general: "mappin"
        case .food: "fork.knife"
        case .shopping: "cart.fill"
        case .parking: "car.fill"
        case .health: "heart.fill"
        case .travel: "airplane"
        case .tip: "lightbulb.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .home: "house.fill"
        case .outdoor: "tree.fill"
        }
    }

    /// Behind the symbol, or on `Palette.card` as the symbol itself.
    var color: Color {
        switch self {
        case .general: Color(.categoryGeneral)
        case .food: Color(.categoryFood)
        case .shopping: Color(.categoryShopping)
        case .parking: Color(.categoryParking)
        case .health: Color(.categoryHealth)
        case .travel: Color(.categoryTravel)
        case .tip: Color(.categoryTip)
        case .warning: Color(.categoryWarning)
        case .home: Color(.categoryHome)
        case .outdoor: Color(.categoryOutdoor)
        }
    }
}
