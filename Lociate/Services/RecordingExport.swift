import Foundation

/// Copies every recording out in playable form, for when the notes themselves cannot be
/// opened. Needs only the files, not the store.
enum RecordingExport {
    struct Result: Sendable {
        var files: [URL] = []
        /// Recordings that could not be read or decrypted.
        var failedCount = 0
    }

    /// Runs off the main actor: there can be hundreds of files.
    ///
    /// The copies are plain audio in the temporary directory. They are registered with
    /// `AudioEncryptionService`, which deletes them when the app goes to the background.
    static func prepare(from directory: URL = .documentsDirectory) async -> Result {
        let fileManager = FileManager.default
        let contents = (try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        )) ?? []
        let target = fileManager.temporaryDirectory
            .appendingPathComponent("recordings-\(UUID().uuidString)", isDirectory: true)
        try? fileManager.createDirectory(at: target, withIntermediateDirectories: true)

        var result = Result()
        for source in contents where AppConstants.Audio.allExtensions.contains(source.pathExtension) {
            let copy = target.appendingPathComponent(source.lastPathComponent)
            do {
                var data = try Data(contentsOf: source)
                if AudioEncryptionService.isFileEncrypted(at: source) {
                    data = try AudioEncryptionService.decrypt(data: data)
                }
                try data.write(to: copy, options: .completeFileProtection)
                AudioEncryptionService.registerTempFile(at: copy)
                result.files.append(copy)
            } catch {
                result.failedCount += 1
            }
        }
        return result
    }
}
