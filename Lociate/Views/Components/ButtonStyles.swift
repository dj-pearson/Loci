import SwiftUI

/// The one thing to do on a screen.
struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        WideButton(
            configuration: configuration,
            foreground: Palette.onBrand,
            background: configuration.role == .destructive ? Palette.signal : Palette.brand
        )
    }
}

/// The other thing to do on a screen.
struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        WideButton(
            configuration: configuration,
            foreground: configuration.role == .destructive ? Palette.signal : Palette.brand,
            background: nil
        )
    }
}

extension ButtonStyle where Self == PrimaryButtonStyle {
    static var primary: PrimaryButtonStyle { PrimaryButtonStyle() }
}

extension ButtonStyle where Self == SecondaryButtonStyle {
    static var secondary: SecondaryButtonStyle { SecondaryButtonStyle() }
}

private struct WideButton: View {
    let configuration: ButtonStyleConfiguration
    let foreground: Color
    /// Nil draws an outline instead.
    let background: Color?

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
        configuration.label
            .font(.body.weight(.semibold))
            .multilineTextAlignment(.center)
            .foregroundStyle(isEnabled ? foreground : Palette.inkSecondary)
            .padding(.horizontal, Space.md)
            .padding(.vertical, Space.sm)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background {
                if let background {
                    shape.fill(isEnabled ? background : Palette.line)
                } else {
                    shape.strokeBorder(Palette.line, lineWidth: 1.5)
                }
            }
            .contentShape(shape)
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// A round button that floats on the map.
struct MapButtonLabel: View {
    let systemImage: String

    var body: some View {
        Image(systemName: systemImage)
            .font(.body.weight(.medium))
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .foregroundStyle(Palette.ink)
            .frame(width: 48, height: 48)
            .background(Palette.card, in: Circle())
            .overlay(Circle().strokeBorder(Palette.line))
            .contentShape(Circle())
    }
}

#Preview {
    VStack(spacing: Space.md) {
        Button("Save") {}.buttonStyle(.primary)
        Button("Delete", role: .destructive) {}.buttonStyle(.primary)
        Button("Save") {}.buttonStyle(.primary).disabled(true)
        Button("Not Now") {}.buttonStyle(.secondary)
        MapButtonLabel(systemImage: "location.fill")
    }
    .padding()
    .background(Palette.paper)
}
