import SwiftUI

/// A category's symbol on its color.
struct CategoryBadge: View {
    let category: LocusCategory
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 44

    var body: some View {
        // Grows with the text, but not to where it pushes the text aside.
        let side = min(size, 72)
        Image(systemName: category.systemImageName)
            .font(.system(size: side * 0.42, weight: .semibold))
            .foregroundStyle(Palette.onBrand)
            .frame(width: side, height: side)
            .background(category.color, in: RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
            .accessibilityHidden(true)
    }
}
