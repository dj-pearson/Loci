import SwiftUI

struct UndoSnackbar: View {
    let message: String
    let onUndo: () -> Void
    let onDismiss: () -> Void

    @State private var isVisible = true

    var body: some View {
        if isVisible {
            HStack(spacing: Theme.Spacing.sm) {
                Image(systemName: "archivebox")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.8))

                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.white)

                Spacer()

                Button {
                    withAnimation {
                        isVisible = false
                    }
                    onUndo()
                } label: {
                    Text(String(localized: "Undo"))
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.yellow)
                }
            }
            .padding(.horizontal, Theme.Spacing.md)
            .padding(.vertical, 12)
            .background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: Theme.CornerRadius.medium))
            .padding(.horizontal, Theme.Spacing.md)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .onAppear {
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                    guard isVisible else { return }
                    withAnimation {
                        isVisible = false
                    }
                    onDismiss()
                }
            }
        }
    }
}

#Preview {
    VStack {
        Spacer()
        UndoSnackbar(
            message: "Voice note archived",
            onUndo: {},
            onDismiss: {}
        )
    }
}
