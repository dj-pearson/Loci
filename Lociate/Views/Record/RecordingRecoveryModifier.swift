import SwiftUI

extension View {
    /// At launch, offers a recording that was being made when the app last ended.
    ///
    /// - Parameter onReview: Opens the recording so it can be saved or discarded.
    func offersRecordingRecovery(onReview: @escaping (RecordingDraft) -> Void) -> some View {
        modifier(RecordingRecoveryModifier(onReview: onReview))
    }
}

private struct RecordingRecoveryModifier: ViewModifier {
    let onReview: (RecordingDraft) -> Void

    /// Once per launch. Later on, a draft may belong to a recording in progress.
    @MainActor private static var hasChecked = false

    @State private var draft: RecordingDraft?
    @State private var showLost = false

    func body(content: Content) -> some View {
        content
            .task {
                check()
            }
            .alert(
                String(localized: "Unsaved Recording"),
                isPresented: Binding(get: { draft != nil }, set: { if !$0 { draft = nil } }),
                presenting: draft
            ) { draft in
                Button(String(localized: "Review")) {
                    onReview(draft)
                }
                Button(String(localized: "Delete"), role: .destructive) {
                    delete(draft)
                }
                Button(String(localized: "Later"), role: .cancel) {}
            } message: { draft in
                let time = draft.startedAt.formatted(date: .abbreviated, time: .shortened)
                Text(String(localized: "Lociate closed before your recording from \(time) was saved."))
            }
            .alert(String(localized: "Recording Lost"), isPresented: $showLost) {
                Button(String(localized: "OK"), role: .cancel) {}
            } message: {
                Text(String(localized: "Lociate closed suddenly while you were recording, and that recording can't be played."))
            }
    }

    private func check() {
        guard !Self.hasChecked else { return }
        Self.hasChecked = true
        let findings = RecordingRecovery.inspect(
            RecordingDraftStore(),
            playability: AudioPlayerService.playability(of:)
        )
        if let first = findings.recoverable.first {
            draft = first
        } else if findings.lostCount > 0 {
            showLost = true
        }
    }

    private func delete(_ draft: RecordingDraft) {
        try? FileManager.default.removeItem(at: URL.documentsDirectory.appendingPathComponent(draft.fileName))
        RecordingDraftStore().remove(fileName: draft.fileName)
    }
}
