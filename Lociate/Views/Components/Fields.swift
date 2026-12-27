import SwiftUI
import UIKit

extension View {
    /// The look of a text field outside a form.
    func field() -> some View {
        let shape = RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
        return self
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, Space.md)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(Palette.card, in: shape)
            .overlay(shape.strokeBorder(Palette.line))
    }
}

/// A password, which the user can choose to see (US-147).
struct PasswordField<Focus: Hashable>: View {
    let title: String
    @Binding var text: String
    let contentType: UITextContentType
    let focus: FocusState<Focus?>.Binding
    let field: Focus

    @State private var isVisible = false

    var body: some View {
        HStack(spacing: 0) {
            Group {
                if isVisible {
                    TextField(title, text: $text)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                } else {
                    SecureField(title, text: $text)
                }
            }
            .textContentType(contentType)
            .focused(focus, equals: field)

            Button {
                isVisible.toggle()
            } label: {
                Image(systemName: isVisible ? "eye.slash" : "eye")
                    .foregroundStyle(Palette.inkSecondary)
                    .frame(width: TapTarget.minimum, height: TapTarget.minimum)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(isVisible
                ? String(localized: "Hide password")
                : String(localized: "Show password"))
        }
        .field()
    }
}

/// The label of a button that starts something which takes a while.
struct BusyLabel: View {
    let title: String
    let isBusy: Bool

    var body: some View {
        ZStack {
            // Keeps its place, so the button does not change size.
            Text(title)
                .opacity(isBusy ? 0 : 1)
            if isBusy {
                ProgressView()
                    .accessibilityLabel(title)
            }
        }
    }
}

/// The brand mark or a symbol, a title and an explanation at the top of a screen.
struct ScreenHeader: View {
    /// Nil shows the brand mark.
    var systemImage: String?
    let title: String
    let text: String

    var body: some View {
        VStack(spacing: Space.sm) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.largeTitle)
                    .foregroundStyle(Palette.brand)
                    .accessibilityHidden(true)
            } else {
                BrandMark(size: 72)
            }
            Text(title)
                .font(.display)
                .foregroundStyle(Palette.ink)
                .accessibilityAddTraits(.isHeader)
            Text(text)
                .font(.body)
                .foregroundStyle(Palette.inkSecondary)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.vertical, Space.md)
    }
}
