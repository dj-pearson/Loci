import Foundation
import os.log
import Supabase

/// Moves recordings to and from storage. Files are encrypted on this device and plain on
/// the server, where access is controlled by the bucket's policies.
@MainActor
@Observable
final class AudioSyncService {
    private(set) var isUploading = false
    private(set) var isDownloading = false

    private let store: SyncStoreProvider
    private let supabase = SupabaseClientProvider.shared
    private let bucket = "loci-audio"
    private let logger = Logger(subsystem: "app.lociate.ios", category: "AudioSync")

    init(store: SyncStoreProvider) {
        self.store = store
    }

    /// `<users.id>/<locus id>.m4a`, both lowercase. Android builds the same string.
    static func remotePath(userId: UUID, locusId: UUID) -> String {
        "\(userId.uuidString.lowercased())/\(locusId.uuidString.lowercased()).\(AppConstants.Audio.fileExtension)"
    }

    // MARK: - Upload

    /// Uploads the user's own recordings that the server does not have yet.
    func uploadPendingAudio() async {
        guard let userId = await CurrentUserLookup.userId(using: supabase) else { return }
        let store = await store.store()

        isUploading = true
        defer { isUploading = false }

        do {
            for audio in try await store.audioToUpload(currentUserId: userId) {
                try Task.checkCancellation()
                guard let url = LocusRepository.audioURL(for: audio.fileName),
                      FileManager.default.fileExists(atPath: url.path) else { continue }

                let remotePath = Self.remotePath(userId: userId, locusId: audio.locusId)
                do {
                    let data = try await Self.readPlainAudio(at: url)
                    let files = supabase.storage.from(bucket)
                    try await RetryHelper.withRetry(shouldRetry: RetryHelper.isTransientError) {
                        _ = try await files.upload(
                            path: remotePath,
                            file: data,
                            options: .init(contentType: "audio/mp4", upsert: true)
                        )
                    }
                    try await store.didUploadAudio(
                        for: audio.locusId,
                        fileName: audio.fileName,
                        remotePath: remotePath
                    )
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    // No remote path was recorded, so the next pass retries it.
                    logger.error("Audio upload failed: \(error.localizedDescription, privacy: .public)")
                }
            }
        } catch {
            logger.error("Audio upload pass stopped: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Download

    /// Downloads recordings that exist remotely but not locally.
    func downloadMissingAudio() async {
        guard await CurrentUserLookup.userId(using: supabase) != nil else { return }
        let store = await store.store()

        isDownloading = true
        defer { isDownloading = false }

        do {
            for audio in try await store.remoteAudio() {
                try Task.checkCancellation()
                if let url = LocusRepository.audioURL(for: audio.fileName),
                   FileManager.default.fileExists(atPath: url.path) { continue }
                guard let remotePath = audio.remotePath else { continue }

                let fileName = "\(audio.locusId.uuidString.lowercased()).\(AppConstants.Audio.fileExtension)"
                let destination = URL.documentsDirectory.appendingPathComponent(fileName)
                do {
                    let data = try await supabase.storage.from(bucket).download(path: remotePath)
                    try await Self.writeEncryptedAudio(data, to: destination)
                    let isWanted = try await store.didDownloadAudio(
                        for: audio.locusId,
                        remotePath: remotePath,
                        fileName: fileName
                    )
                    if !isWanted {
                        try? FileManager.default.removeItem(at: destination)
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    // The next pass tries again.
                    logger.error("Audio download failed: \(error.localizedDescription, privacy: .public)")
                }
            }
        } catch {
            logger.error("Audio download pass stopped: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Files

    // Nonisolated and async, so the disk and crypto work leaves the main thread.

    private nonisolated static func readPlainAudio(at url: URL) async throws -> Data {
        let data = try Data(contentsOf: url)
        return AudioEncryptionService.isFileEncrypted(at: url)
            ? try AudioEncryptionService.decrypt(data: data)
            : data
    }

    private nonisolated static func writeEncryptedAudio(_ data: Data, to url: URL) async throws {
        try AudioEncryptionService.encrypt(data: data).write(to: url, options: .atomic)
    }
}
