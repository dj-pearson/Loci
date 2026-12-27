import SwiftUI

extension View {
    /// Closes this sheet when a link from outside the app has somewhere else to go, unless
    /// that would lose the user's work.
    ///
    /// Put it on the content of every sheet that opens from a tab. A sheet on top of
    /// another one closes along with it, and needs this only to protect unsaved work.
    func makesWayForLinks(hasUnsavedWork: Bool = false) -> some View {
        modifier(LinkAwareSheet(hasUnsavedWork: hasUnsavedWork))
    }
}

private struct LinkAwareSheet: ViewModifier {
    let hasUnsavedWork: Bool

    @Environment(NavigationRouter.self) private var router
    @Environment(\.dismiss) private var dismiss
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .onAppear {
                router.sheetDidOpen(id, hasUnsavedWork: hasUnsavedWork)
            }
            .onChange(of: hasUnsavedWork) { _, newValue in
                router.sheetDidChange(id, hasUnsavedWork: newValue)
            }
            .onChange(of: router.sheetToClose) { _, sheetToClose in
                if sheetToClose == id {
                    dismiss()
                }
            }
            .onDisappear {
                router.sheetDidClose(id)
            }
    }
}
