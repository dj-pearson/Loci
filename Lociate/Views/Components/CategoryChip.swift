import SwiftUI

/// A category to pick or to filter by. The same everywhere it appears.
struct CategoryChip: View {
    let title: String
    var systemImage: String?
    var iconColor: Color = Palette.brand
    var count: Int?
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ChipLabel(
                title: title, systemImage: systemImage, iconColor: iconColor,
                count: count, isSelected: isSelected
            )
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(count.map { String(localized: "note_count", count: $0) } ?? "")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

/// What a chip looks like, for buttons and menus.
struct ChipLabel: View {
    let title: String
    var systemImage: String?
    var iconColor: Color = Palette.brand
    var count: Int?
    let isSelected: Bool
    var opensMenu = false

    var body: some View {
        HStack(spacing: Space.xs) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(iconColor)
            }
            Text(title)
                .font(.subheadline.weight(.medium))
            if let count {
                Text(count, format: .number)
                    .font(.footnote)
                    .foregroundStyle(Palette.inkSecondary)
            }
            if opensMenu {
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Palette.inkSecondary)
            }
        }
        .lineLimit(1)
        .foregroundStyle(Palette.ink)
        .padding(.horizontal, Space.sm)
        .padding(.vertical, Space.xs)
        .background {
            let shape = RoundedRectangle(cornerRadius: Radius.sm, style: .continuous)
            shape.fill(isSelected ? Palette.water : Palette.card)
            shape.strokeBorder(isSelected ? Palette.brand : Palette.line, lineWidth: isSelected ? 1.5 : 1)
        }
        .frame(minHeight: TapTarget.minimum)
        .contentShape(Rectangle())
    }
}

extension CategoryChip {
    init(_ category: LocusCategory, count: Int? = nil, isSelected: Bool, action: @escaping () -> Void) {
        self.init(
            title: category.displayName,
            systemImage: category.systemImageName,
            iconColor: category.color,
            count: count,
            isSelected: isSelected,
            action: action
        )
    }
}

/// Picks one category. Chips wrap, so every category is in sight.
struct CategoryPicker: View {
    @Binding var selection: LocusCategory

    var body: some View {
        FlowLayout(spacing: Space.xs) {
            ForEach(LocusCategory.allCases) { category in
                CategoryChip(category, isSelected: selection == category) {
                    HapticManager.tabSelection()
                    selection = category
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(String(localized: "Category"))
    }
}

/// Lays children out like words, on as many lines as they need.
struct FlowLayout: Layout {
    var spacing: CGFloat = Space.xs

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, in: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, arrange(subviews, in: bounds.width).frames) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(frame.size)
            )
        }
    }

    private func arrange(_ subviews: Subviews, in width: CGFloat) -> (size: CGSize, frames: [CGRect]) {
        var frames: [CGRect] = []
        var origin = CGPoint.zero
        var lineHeight: CGFloat = 0
        for subview in subviews {
            // Never wider than the line, so long words at large sizes are cut, not lost.
            let size = subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if origin.x > 0, origin.x + size.width > width {
                origin = CGPoint(x: 0, y: origin.y + lineHeight)
                lineHeight = 0
            }
            frames.append(CGRect(origin: origin, size: size))
            origin.x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        return (CGSize(width: frames.map(\.maxX).max() ?? 0, height: origin.y + lineHeight), frames)
    }
}

#Preview {
    VStack(alignment: .leading) {
        CategoryPicker(selection: .constant(.food))
        HStack {
            ForEach(LocusCategory.allCases.prefix(5)) { CategoryBadge(category: $0) }
        }
    }
    .padding()
    .background(Palette.paper)
}
