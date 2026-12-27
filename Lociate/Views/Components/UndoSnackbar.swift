import SwiftUI

/// Something just done that can be taken back.
struct UndoableChange: Identifiable {
    let id = UUID()
    let message: String
    let undo: () -> Void
}

extension View {
    /// Shows a bar with an Undo button at the bottom for a few seconds.
    func undoSnackbar(_ change: Binding<UndoableChange?>) -> some View {
        modifier(UndoSnackbarModifier(change: change))
    }
}

private struct UndoSnackbarModifier: ViewModifier {
    @Binding var change: UndoableChange?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var isVoiceOverOn

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            ZStack {
                if let change {
                    UndoSnackbar(change: change, showsDismiss: isVoiceOverOn) { self.change = nil }
                        .id(change.id)
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                        .task { await announceAndExpire(change) }
                }
            }
            // Under Reduce Motion the bar appears and goes without animating.
            .animation(reduceMotion ? nil : Motion.smooth, value: change?.id)
        }
    }

    private func announceAndExpire(_ change: UndoableChange) async {
        guard !isVoiceOverOn else {
            // Finding the button takes longer by ear, so it stays until it is dismissed.
            // The wait keeps the action's own sounds from cutting the message off.
            try? await Task.sleep(for: .milliseconds(600))
            AccessibilityNotification.Announcement(
                String(localized: "\(change.message). Undo is at the bottom of the screen.")
            ).post()
            return
        }
        try? await Task.sleep(for: .seconds(5))
        guard !Task.isCancelled else { return }
        self.change = nil
    }
}

private struct UndoSnackbar: View {
    let change: UndoableChange
    let showsDismiss: Bool
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: Space.sm) {
            Text(change.message)
                .font(.subheadline)
                .foregroundStyle(Palette.paper)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                change.undo()
                onDismiss()
            } label: {
                Text(String(localized: "Undo"))
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Palette.paper)
                    .underline()
                    .frame(minWidth: TapTarget.minimum, minHeight: TapTarget.minimum)
                    .contentShape(Rectangle())
            }

            if showsDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .foregroundStyle(Palette.paper)
                        .frame(width: TapTarget.minimum, height: TapTarget.minimum)
                }
                .accessibilityLabel(String(localized: "Dismiss"))
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, Space.md)
        .padding(.vertical, Space.xxs)
        // Ink on paper turned around, so it stands out in light and in dark.
        .background(Palette.ink, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
        .padding(.horizontal, Space.md)
        .padding(.bottom, Space.md)
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape, onDismiss)
    }
}

#Preview {
    Palette.paper.undoSnackbar(.constant(UndoableChange(message: "Voice note archived") {}))
}
