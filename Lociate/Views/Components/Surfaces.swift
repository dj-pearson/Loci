import SwiftUI

extension View {
    /// A flat card on the paper background.
    func card(padding: CGFloat = Space.md) -> some View {
        self
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(padding)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
    }

    /// The paper background behind a form, a list or a scroll view.
    func onPaper() -> some View {
        scrollContentBackground(.hidden)
            .background(Palette.paper.ignoresSafeArea())
    }

    /// Keeps the main buttons of a screen in reach below content that scrolls, which it
    /// has to at large text sizes.
    func pinnedActions<Actions: View>(@ViewBuilder _ actions: () -> Actions) -> some View {
        let actions = actions()
        return safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: Space.xs) { actions }
                .frame(maxWidth: 560)
                .padding(.horizontal, Space.lg)
                .padding(.vertical, Space.sm)
                .frame(maxWidth: .infinity)
                .background(Palette.paper.ignoresSafeArea())
                // The buttons must not push the text they belong to off a small screen.
                .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        }
    }
}

/// A form in the app's colors.
struct PaperForm<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        Form {
            Group { content }
                .listRowBackground(Palette.card)
                .foregroundStyle(Palette.ink)
        }
        .textCase(nil)
        .contentMargins(.top, Space.xs, for: .scrollContent)
        .onPaper()
    }
}

extension View {
    /// The color of a button in a `PaperForm`, where text is ink unless it says otherwise.
    func rowAction(_ color: Color = Palette.brand) -> some View {
        foregroundStyle(color)
    }
}

/// Something the user should know, with what they can do about it.
struct Notice: View {
    let systemImage: String
    var title: String?
    let text: String
    var actionTitle: String?
    var action: (() -> Void)?
    var onDismiss: (() -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: Space.sm) {
            Image(systemName: systemImage)
                .font(.body)
                .foregroundStyle(Palette.brand)
                .padding(.top, Space.sm)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: Space.xxs) {
                if let title {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                }
                Text(text)
                    .font(.subheadline)
                    .foregroundStyle(title == nil ? Palette.ink : Palette.inkSecondary)

                if let actionTitle, let action {
                    Button(actionTitle, action: action)
                        .font(.subheadline.weight(.semibold))
                        .buttonStyle(.borderless)
                        .frame(minHeight: TapTarget.minimum)
                }
            }
            .foregroundStyle(Palette.ink)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, Space.sm)
            .padding(.bottom, actionTitle == nil ? Space.sm : 0)

            Spacer(minLength: 0)

            if let onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Palette.inkSecondary)
                        .frame(width: TapTarget.minimum, height: TapTarget.minimum)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(String(localized: "Dismiss"))
            }
        }
        .padding(.leading, Space.md)
        .padding(.trailing, onDismiss == nil ? Space.md : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension View {
    /// The background of a `Notice` that lies on the map or another picture.
    func floatingCard() -> some View {
        let shape = RoundedRectangle(cornerRadius: Radius.lg, style: .continuous)
        return background(Palette.card, in: shape)
            .overlay(shape.strokeBorder(Palette.line))
    }
}

/// What was said, or that there is no text for it.
struct TranscriptText: View {
    let text: String
    var font: Font = .body

    var body: some View {
        Text(text.isEmpty ? String(localized: "No transcription available") : text)
            .font(font)
            .foregroundStyle(text.isEmpty ? Palette.inkSecondary : Palette.ink)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A part of a screen with its name above it.
struct TitledBlock<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Palette.inkSecondary)
                .accessibilityAddTraits(.isHeader)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
