import SwiftUI

/// The pin of the app icon in one color, with the point at the bottom center.
struct PinView: View {
    let color: Color
    /// Nil leaves the round hole of the icon.
    let systemImage: String?
    let height: CGFloat

    var body: some View {
        let width = height * PinShape.aspectRatio
        PinShape()
            .fill(color)
            .stroke(Palette.card, lineWidth: 2)
            .frame(width: width, height: height)
            .overlay(alignment: .top) {
                Group {
                    if let systemImage {
                        Image(systemName: systemImage)
                            .font(.system(size: width * 0.5, weight: .semibold))
                            .foregroundStyle(Palette.onBrand)
                    } else {
                        Circle()
                            .fill(Palette.card)
                            .frame(width: width * 0.44, height: width * 0.44)
                    }
                }
                .frame(width: width, height: width)
            }
    }
}

/// A note on the map. The point of the pin is the note's place.
struct CategoryPinView: View {
    let category: LocusCategory
    var isShared: Bool = false
    var isSelected: Bool = false
    var onTap: (() -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let height: CGFloat = 50

    var body: some View {
        PinView(
            color: category.color,
            systemImage: category == .general ? nil : category.systemImageName,
            height: Self.height
        )
        .overlay(alignment: .topTrailing) {
            if isShared {
                Image(systemName: "person.2.fill")
                    .font(.system(size: Self.height * 0.18, weight: .bold))
                    .foregroundStyle(Palette.ink)
                    .padding(3)
                    .background(Palette.card, in: Circle())
                    .offset(x: 9, y: -5)
            }
        }
        .scaleEffect(isSelected ? 1.3 : 1, anchor: .bottom)
        .animation(reduceMotion ? nil : Motion.quick, value: isSelected)
        .frame(minWidth: TapTarget.minimum)
        .contentShape(Rectangle())
        .onTapGesture {
            HapticManager.tabSelection()
            onTap?()
        }
    }
}

#Preview {
    LazyVGrid(columns: [GridItem(.adaptive(minimum: 80))], spacing: Space.lg) {
        ForEach(LocusCategory.allCases) { category in
            CategoryPinView(category: category, isShared: category == .home, isSelected: category == .food)
        }
    }
    .padding(40)
    .background(Palette.paper)
}
