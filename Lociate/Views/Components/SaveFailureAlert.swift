import SwiftUI

extension View {
    /// Tells the user a change was not saved. By then it has already been rolled back.
    func saveFailureAlert(isPresented: Binding<Bool>) -> some View {
        alert(String(localized: "Error"), isPresented: isPresented) {
            Button(String(localized: "OK"), role: .cancel) {}
        } message: {
            Text(String(localized: "Failed to save changes. Please try again."))
        }
    }

    /// Reports how Clear Cache went. Set `message` to show it.
    func clearCacheAlert(message: Binding<String?>) -> some View {
        alert(
            String(localized: "Clear Cache"),
            isPresented: Binding(
                get: { message.wrappedValue != nil },
                set: { if !$0 { message.wrappedValue = nil } }
            )
        ) {
            Button(String(localized: "OK"), role: .cancel) {}
        } message: {
            Text(message.wrappedValue ?? "")
        }
    }
}
