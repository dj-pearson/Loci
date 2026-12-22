import SwiftUI

/// What each plan includes: a table, or a list at the largest text sizes, where three
/// columns would not fit.
struct PlanComparisonView: View {
    private struct Feature: Identifiable {
        let name: String
        let plans: [SubscriptionTier]

        var id: String { name }
    }

    private static let plans: [SubscriptionTier] = [.free, .premium, .family]

    private let features = [
        Feature(name: String(localized: "Unlimited notes"), plans: [.premium, .family]),
        Feature(name: String(localized: "Sync and backup"), plans: [.premium, .family]),
        Feature(name: String(localized: "Search"), plans: [.premium, .family]),
        Feature(name: String(localized: "Home screen widget"), plans: [.premium, .family]),
        Feature(name: String(localized: "Categories picked for you"), plans: [.premium, .family]),
        Feature(name: String(localized: "Create a family"), plans: [.family]),
    ]

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            Text(String(localized: "Compare the Plans"))
                .font(.sectionTitle)
                .foregroundStyle(Palette.ink)
                .accessibilityAddTraits(.isHeader)

            Text(String(localized: "The free plan has \(AppConstants.maxFreeLocis.formatted()) notes on one iPhone."))
                .font(.subheadline)
                .foregroundStyle(Palette.inkSecondary)

            if dynamicTypeSize.isAccessibilitySize {
                list
            } else {
                table
            }
        }
        .card()
    }

    private var table: some View {
        Grid(alignment: .leading, horizontalSpacing: Space.sm, verticalSpacing: Space.sm) {
            GridRow {
                Color.clear
                    .gridCellUnsizedAxes([.horizontal, .vertical])
                ForEach(Self.plans, id: \.self) { plan in
                    Text(plan.displayName)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Palette.ink)
                        .gridColumnAlignment(.center)
                }
            }
            .accessibilityHidden(true)

            ForEach(features) { feature in
                Divider()
                    .overlay(Palette.line)
                GridRow {
                    Text(feature.name)
                        .font(.subheadline)
                        .foregroundStyle(Palette.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    ForEach(Self.plans, id: \.self) { plan in
                        Image(systemName: feature.plans.contains(plan) ? "checkmark" : "minus")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(feature.plans.contains(plan) ? Palette.brand : Palette.inkSecondary)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(feature.name)
                .accessibilityValue(names(of: feature.plans))
            }
        }
    }

    private var list: some View {
        ForEach(features) { feature in
            VStack(alignment: .leading, spacing: 2) {
                Text(feature.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Palette.ink)
                Text(names(of: feature.plans))
                    .font(.subheadline)
                    .foregroundStyle(Palette.inkSecondary)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func names(of plans: [SubscriptionTier]) -> String {
        plans.map(\.displayName).formatted(.list(type: .and))
    }
}

#Preview {
    ScrollView {
        PlanComparisonView()
            .padding()
    }
    .background(Palette.paper)
}
