import SwiftUI

/// What each plan includes, side by side.
struct PlanComparisonView: View {
    var body: some View {
        VStack(spacing: 0) {
            Text(String(localized: "Feature Comparison"))
                .font(Theme.Typography.headline)
                .fontWeight(.bold)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, Theme.Spacing.sm)

            // Header row
            HStack {
                Text(String(localized: "Feature"))
                    .font(Theme.Typography.caption)
                    .fontWeight(.semibold)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(String(localized: "Free"))
                    .font(Theme.Typography.caption)
                    .fontWeight(.semibold)
                    .frame(width: 55)
                Text(String(localized: "Premium"))
                    .font(Theme.Typography.caption)
                    .fontWeight(.semibold)
                    .frame(width: 65)
                Text(String(localized: "Family"))
                    .font(Theme.Typography.caption)
                    .fontWeight(.semibold)
                    .frame(width: 55)
            }
            .padding(.vertical, Theme.Spacing.sm)
            .padding(.horizontal, Theme.Spacing.sm)
            .background(Theme.surface)

            comparisonRow(String(localized: "Loci limit"), free: "\(AppConstants.maxFreeLocis)", premium: "\u{221E}", family: "\u{221E}")
            comparisonRow(String(localized: "AI categorization"), free: false, premium: true, family: true)
            comparisonRow(String(localized: "Cloud sync"), free: false, premium: true, family: true)
            comparisonRow(String(localized: "Widget"), free: false, premium: true, family: true)
            comparisonRow(String(localized: "Search"), free: false, premium: true, family: true)
            comparisonRow(String(localized: "Family sharing"), free: false, premium: false, family: true)
        }
        .clipShape(RoundedRectangle(cornerRadius: Theme.CornerRadius.medium))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.CornerRadius.medium)
                .stroke(Color(.separator), lineWidth: 0.5)
        )
    }

    private func comparisonRow(_ feature: String, free: String, premium: String, family: String) -> some View {
        HStack {
            Text(feature)
                .font(Theme.Typography.caption)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(free)
                .font(Theme.Typography.caption)
                .frame(width: 55)
            Text(premium)
                .font(Theme.Typography.caption)
                .frame(width: 65)
            Text(family)
                .font(Theme.Typography.caption)
                .frame(width: 55)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, Theme.Spacing.sm)
    }

    private func comparisonRow(_ feature: String, free: Bool, premium: Bool, family: Bool) -> some View {
        HStack {
            Text(feature)
                .font(Theme.Typography.caption)
                .frame(maxWidth: .infinity, alignment: .leading)
            comparisonIcon(free)
                .frame(width: 55)
            comparisonIcon(premium)
                .frame(width: 65)
            comparisonIcon(family)
                .frame(width: 55)
        }
        .padding(.vertical, 6)
        .padding(.horizontal, Theme.Spacing.sm)
    }

    private func comparisonIcon(_ available: Bool) -> some View {
        Image(systemName: available ? "checkmark.circle.fill" : "minus.circle")
            .foregroundStyle(available ? Theme.success : Theme.textSecondary.opacity(0.5))
            .font(.caption)
    }
}
