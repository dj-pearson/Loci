import Foundation
import os.log

/// Moves recordings to and from storage. Files are encrypted on this device and plain on
/// the server, where access is controlled by the bucket's policies.
///
/// Like `SyncService`, it throws when the server cannot be reached and keeps going when a
/// single recording is refused.
@MainActor
final class AudioSyncService {
    private let store: SyncStore
    private let remote: any SyncRemote
    private let states: SyncStateStore
    private let documentsDirectory: URL
    private let logger = Logger(subsystem: "app.lociate.ios", category: "AudioSync")

    /// The first thing that went wrong with a single recording since `beginPass()`.
    private(set) var problem: SyncProblem?

    init(
        store: SyncStore,
        remote: (any SyncRemote)? = nil,
        defaults: UserDefaults = .standard,
        documentsDirectory: URL = .documentsDirectory
    ) {
        self.store = store
        self.remote = remote ?? SupabaseSyncRemote()
        states = SyncStateStore(defaults: defaults)
        self.documentsDirectory = documentsDirectory
    }

    /// `<users.id>/<locus id>.m4a`, both lowercase. Android builds the same string.
    nonisolated static func remotePath(userId: UUID, locusId: UUID) -> String {
        "\(userId.uuidString.lowercased())/\(locusId.uuidString.lowercased()).\(AppConstants.Audio.fileExtension)"
    }

    func beginPass() {
        problem = nil
    }

    // MARK: - Upload

    /// Uploads the user's own recordings that the server does not have yet.
    func uploadPendingAudio(userId: UUID, scope: SyncScope) async throws {
        for audio in try await store.audioToUpload(currentUserId: userId, scope: scope) {
            try Task.checkCancellation()
            guard let url = LocusRepository.audioURL(for: audio.fileName, in: documentsDirectory),
                  FileManager.default.fileExists(atPath: url.path) else { continue }

            let remotePath = Self.remotePath(userId: userId, locusId: audio.locusId)
            let data: Data
            do {
                data = try await Self.readPlainAudio(at: url)
            } catch {
                // Locked phone or a damaged file. Neither should hold up the rest.
                logger.error("Recording could not be read: \(error.localizedDescription, privacy: .public)")
                problem = problem ?? .server
                continue
            }
            do {
                try await remote.uploadAudio(data, to: remotePath)
            } catch let rejection as SyncRejection {
                // No remote path was recorded, so the next pass retries it.
                logger.error("Audio upload refused: \(rejection.code ?? "none", privacy: .public)")
                problem = problem ?? .server
                continue
            }
            try await store.didUploadAudio(for: audio.locusId, fileName: audio.fileName, remotePath: remotePath)
        }
    }

    // MARK: - Download

    /// Downloads recordings that exist remotely but not locally, or that were replaced.
    func downloadMissingAudio(userId: UUID, includingArchived: Bool = false) async throws {
        let staleAudio = states.load(userId: userId).staleAudio
        var downloadedCount = 0
        defer {
            if downloadedCount > 0 {
                announceDownload()
            }
        }

        let recordings = try await store.remoteAudio(currentUserId: userId, includingArchived: includingArchived)
        for audio in recordings {
            try Task.checkCancellation()
            if !staleAudio.contains(audio.locusId), localFile(of: audio) != nil { continue }
            do {
                if try await download(audio, userId: userId) != nil {
                    downloadedCount += 1
                }
            } catch let rejection as SyncRejection {
                // The next pass tries again. Often the author's upload is still under way.
                logger.error("Audio download refused: \(rejection.code ?? "none", privacy: .public)")
            }
        }
    }

    /// Fetches one note's recording because the user wants to hear it.
    ///
    /// - Returns: The file, or nil if the note has no recording on the server.
    func downloadAudio(ofNoteWithID id: UUID, userId: UUID) async throws -> URL? {
        guard let audio = try await store.remoteAudio(ofNoteWithID: id) else { return nil }
        // A pass may have brought it in the meantime.
        if let file = localFile(of: audio) { return file }
        let file = try await download(audio, userId: userId)
        if file != nil {
            announceDownload()
        }
        return file
    }

    private func localFile(of audio: LocusAudio) -> URL? {
        LocusRepository.audioURL(for: audio.fileName, in: documentsDirectory)
            .flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
    }

    private func announceDownload() {
        NotificationCenter.default.post(
            name: .lociDidChange, object: nil, userInfo: [Notification.isFromSyncKey: true]
        )
    }

    /// - Returns: Nil if the note is gone or has other audio by now.
    private func download(_ audio: LocusAudio, userId: UUID) async throws -> URL? {
        guard let remotePath = audio.remotePath else { return nil }
        let fileName = "\(audio.locusId.uuidString.lowercased()).\(AppConstants.Audio.fileExtension)"
        let destination = documentsDirectory.appendingPathComponent(fileName)
        let data = try await remote.downloadAudio(from: remotePath)
        try await Self.writeEncryptedAudio(data, to: destination)

        let result = try await store.didDownloadAudio(
            for: audio.locusId, remotePath: remotePath, fileName: fileName
        )
        switch result {
        case .unwanted:
            try? FileManager.default.removeItem(at: destination)
        case .saved(let oldName):
            if let old = oldName.flatMap({ LocusRepository.audioURL(for: $0, in: documentsDirectory) }) {
                try? FileManager.default.removeItem(at: old)
            }
        }
        var state = states.load(userId: userId)
        state.staleAudio.remove(audio.locusId)
        states.save(state)
        return result == .unwanted ? nil : destination
    }

    // MARK: - Files

    // Nonisolated and async, so the disk and crypto work leaves the main thread.

    nonisolated private static func readPlainAudio(at url: URL) async throws -> Data {
        let data = try Data(contentsOf: url)
        return AudioEncryptionService.isFileEncrypted(at: url)
            ? try AudioEncryptionService.decrypt(data: data)
            : data
    }

    nonisolated private static func writeEncryptedAudio(_ data: Data, to url: URL) async throws {
        try AudioEncryptionService.encrypt(data: data).write(to: url, options: .atomic)
    }
}
