import Foundation
import SwiftData

@MainActor
@Observable
final class LocusDetailViewModel {
    // MARK: - State

    let locus: Locus
    private(set) var errorMessage: String?

    // MARK: - Dependencies

    let playerService: AudioPlayerService
    private let repository: LocusRepository

    // MARK: - Computed

    var audioURL: URL? {
        repository.audioURL(for: locus)
    }

    // MARK: - Initialization

    /// - Parameter repository: Tests pass one whose save fails. Defaults to the real one.
    init(
        locus: Locus,
        modelContext: ModelContext,
        repository: LocusRepository? = nil,
        playerService: AudioPlayerService? = nil
    ) {
        self.locus = locus
        self.repository = repository ?? LocusRepository(modelContext: modelContext)
        self.playerService = playerService ?? AudioPlayerService()
    }

    // Each action returns whether it was saved. On false `errorMessage` is set and
    // nothing changed, so the view should stay open.

    // MARK: - Archive

    func archiveLocus() -> Bool {
        attempt { try repository.setArchived(true, for: [locus]) }
    }

    func unarchiveLocus() -> Bool {
        attempt { try repository.setArchived(false, for: [locus]) }
    }

    // MARK: - Delete

    func deleteLocus() -> Bool {
        playerService.stop()
        return attempt { try repository.delete([locus]) }
    }

    // MARK: - Edit

    func applyEdits(_ edit: LocusRepository.Edit) -> Bool {
        attempt { try repository.apply(edit, to: locus) }
    }

    /// Replaces the locus audio file and transcription after a re-record, together with
    /// whatever else was changed in the edit sheet.
    func replaceAudio(
        newFileURL: URL,
        newTranscription: String,
        category: LocusCategory? = nil,
        sharing: LocusRepository.Sharing = .unchanged
    ) -> Bool {
        playerService.stop()
        return attempt {
            try repository.replaceAudio(
                of: locus, with: newFileURL, transcription: newTranscription,
                category: category, sharing: sharing
            )
        }
    }

    // MARK: - Private

    private func attempt(_ change: () throws -> Void) -> Bool {
        do {
            try change()
            return true
        } catch {
            errorMessage = String(localized: "Failed to save changes. Please try again.")
            return false
        }
    }

    func clearError() {
        errorMessage = nil
    }
}
