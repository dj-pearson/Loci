import SwiftUI

/// One screen of the introduction: a picture, what it is about, and what to do.
///
/// The text scrolls and the buttons stay put, so they can be reached at every text size.
struct OnboardingPage<Details: View, Actions: View>: View {
    /// The symbol in the pin. Nil shows the pin of the app icon.
    var symbol: String?
    let title: String
    let text: String
    @ViewBuilder let details: Details
    @ViewBuilder let actions: Actions

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.md) {
                if !dynamicTypeSize.isAccessibilitySize {
                    MapPicture(symbol: symbol)
                        .padding(.bottom, Space.xs)
                }

                Text(title)
                    .font(.display)
                    .foregroundStyle(Palette.ink)
                    .accessibilityAddTraits(.isHeader)

                Text(text)
                    .font(.body)
                    .foregroundStyle(Palette.inkSecondary)

                details
            }
            .frame(maxWidth: 560, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, Space.lg)
            .padding(.vertical, Space.md)
        }
        .scrollBounceBehavior(.basedOnSize)
        .onPaper()
        .pinnedActions { actions }
    }
}

extension OnboardingPage where Details == EmptyView {
    init(symbol: String?, title: String, text: String, @ViewBuilder actions: () -> Actions) {
        self.init(symbol: symbol, title: title, text: text, details: { EmptyView() }, actions: actions)
    }
}

/// A fact with its symbol, below the text of a page.
struct OnboardingPoint: View {
    let systemImage: String
    var title: String?
    let text: String

    /// The same for every symbol, so the text of the points lines up.
    @ScaledMetric(relativeTo: .body) private var iconWidth: CGFloat = 28

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                if let title {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(Palette.ink)
                }
                Text(text)
                    .font(.subheadline)
                    .foregroundStyle(title == nil ? Palette.ink : Palette.inkSecondary)
            }
        } icon: {
            Image(systemName: systemImage)
                .foregroundStyle(Palette.brand)
                .frame(width: iconWidth)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A small map with a note on it, and the area around it in which its alert arrives.
struct MapPicture: View {
    let symbol: String?

    var body: some View {
        Canvas { context, size in
            func line(_ points: [(CGFloat, CGFloat)], width: CGFloat, color: Color) {
                var path = Path()
                let scaled = points.map { CGPoint(x: $0.0 * size.width, y: $0.1 * size.height) }
                path.move(to: scaled[0])
                if scaled.count == 4 {
                    path.addCurve(to: scaled[3], control1: scaled[1], control2: scaled[2])
                } else {
                    scaled.dropFirst().forEach { path.addLine(to: $0) }
                }
                context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width))
            }

            line([(-0.05, 0.95), (0.3, 0.7), (0.15, 0.25), (0.42, -0.1)], width: 44, color: Palette.water)
            line([(-0.05, 0.42), (1.05, 0.62)], width: 12, color: Palette.line)
            line([(0.62, -0.05), (0.7, 1.05)], width: 12, color: Palette.line)
            line([(0.86, -0.05), (0.92, 1.05)], width: 6, color: Palette.line)
            line([(0.66, 0.2), (1.05, 0.26)], width: 6, color: Palette.line)
            line([(-0.05, 0.12), (0.64, 0.2)], width: 6, color: Palette.line)
            line([(0.36, 0.5), (0.42, 1.05)], width: 6, color: Palette.line)

            let area = CGRect(x: size.width / 2 - 72, y: size.height * 0.76 - 72, width: 144, height: 144)
            context.fill(Path(ellipseIn: area), with: .color(Palette.brand.opacity(0.14)))
            context.stroke(Path(ellipseIn: area), with: .color(Palette.brand), lineWidth: 1.5)
        }
        .overlay {
            GeometryReader { geometry in
                pin
                    .position(x: geometry.size.width / 2, y: geometry.size.height * 0.76 - 48)
            }
        }
        .frame(height: 200)
        .background(Palette.card)
        .clipShape(RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var pin: some View {
        if let symbol {
            PinView(color: Palette.brand, systemImage: symbol, height: 96)
        } else {
            BrandMark(size: 96)
                // Keeps the map from showing through the hole in the pin.
                .background(alignment: .top) {
                    Circle().fill(Palette.card).frame(width: 36, height: 36).padding(.top, 14)
                }
        }
    }
}

#Preview {
    OnboardingPage(
        symbol: "bell.fill",
        title: "Alerts",
        text: "Lociate tells you when you are back at a place with a note."
    ) {
        Button("Turn On") {}.buttonStyle(.primary)
        Button("Not Now") {}.buttonStyle(.secondary)
    }
}
