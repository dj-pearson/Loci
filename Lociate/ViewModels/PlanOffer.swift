import Foundation

/// What one plan costs, in the store's own words, and what the user has to be told
/// before buying it. Everything here comes from the App Store; nothing is assumed.
struct PlanOffer: Identifiable, Equatable, Sendable {
    struct Period: Equatable, Sendable {
        enum Unit: Sendable {
            case day, week, month, year
        }

        let value: Int
        let unit: Unit
    }

    /// The package's identifier in RevenueCat.
    let id: String
    let price: Decimal
    /// The price with its currency, as the store writes it.
    let priceText: String
    /// How often the price is charged. Nil for a purchase that is made once.
    let period: Period?
    /// Set only when the user would really get it: a free offer, not a discounted one,
    /// that they have not used before.
    let freeTrial: Period?

    /// "$29.99 per year"
    var billedText: String {
        guard let period else { return priceText }
        guard period.value == 1 else {
            return String(localized: "\(priceText) every \(period.text)")
        }
        return switch period.unit {
        case .day: String(localized: "\(priceText) per day")
        case .week: String(localized: "\(priceText) per week")
        case .month: String(localized: "\(priceText) per month")
        case .year: String(localized: "\(priceText) per year")
        }
    }

    /// The terms that have to stand next to the button that buys the plan.
    var disclosure: String {
        guard period != nil else {
            return String(localized: "One payment of \(priceText). It doesn't renew.")
        }
        if let freeTrial {
            // Long-form user copy. A localization key has to be a single literal, so wrapping this would break key extraction.
            // swiftlint:disable:next line_length
            return String(localized: "Free for \(freeTrial.text), then \(billedText). Renews automatically until you cancel in your App Store settings, at least 24 hours before the trial or the current period ends.")
        }
        // Long-form user copy. A localization key has to be a single literal, so wrapping this would break key extraction.
        // swiftlint:disable:next line_length
        return String(localized: "\(billedText). Renews automatically until you cancel in your App Store settings, at least 24 hours before the current period ends.")
    }

    /// How much less this costs than a year of `monthly`, in whole percent and never
    /// rounded up. Nil when it saves nothing or the two cannot be compared.
    func savingsPercent(comparedTo monthly: PlanOffer?) -> Int? {
        guard period == Period(value: 1, unit: .year),
              let monthly, monthly.period == Period(value: 1, unit: .month), monthly.price > 0 else { return nil }
        let year = monthly.price * 12
        let percent = NSDecimalNumber(decimal: (year - price) / year * 100).doubleValue
        let whole = Int(percent.rounded(.down))
        return whole > 0 ? whole : nil
    }
}

extension PlanOffer.Period {
    /// "7 days", in the user's language.
    var text: String {
        var components = DateComponents()
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        switch unit {
        case .day:
            components.day = value
            formatter.allowedUnits = .day
        case .week:
            components.weekOfMonth = value
            formatter.allowedUnits = .weekOfMonth
        case .month:
            components.month = value
            formatter.allowedUnits = .month
        case .year:
            components.year = value
            formatter.allowedUnits = .year
        }
        return formatter.string(from: components) ?? ""
    }
}
