import CryptoKit
import Foundation

enum AudioEncryptionService {
    // MARK: - Errors

    enum EncryptionError: Error, LocalizedError {
        case keyGenerationFailed
        case encryptionFailed(String)
        case decryptionFailed(String)
        case invalidData

        var errorDescription: String? {
            switch self {
            case .keyGenerationFailed:
                "Failed to generate or retrieve encryption key"
            case .encryptionFailed(let reason):
                "Encryption failed: \(reason)"
            case .decryptionFailed(let reason):
                "Decryption failed: \(reason)"
            case .invalidData:
                "Invalid encrypted data format"
            }
        }
    }

    // MARK: - Key Management

    #if DEBUG
    /// Test seam: when set, `getOrCreateKey()` returns this instead of consulting the
    /// Keychain.
    ///
    /// The Keychain is unreachable from an unsigned build — no code signature means no
    /// `application-identifier` entitlement, so the default access group does not exist
    /// and every `SecItem` call fails. CI builds the simulator target with
    /// `CODE_SIGNING_ALLOWED=NO`, which made all eleven round-trip tests fail with
    /// `keyGenerationFailed` before a single byte was encrypted.
    ///
    /// What those tests are actually for is the AES-GCM behaviour — round trip, tamper
    /// detection, truncation, in-place rewrite, temp-file lifecycle — none of which
    /// involves the Keychain. Compiled out of release builds entirely.
    static var keyOverrideForTesting: SymmetricKey?

    /// Test seam: stands in for the Keychain when what is under test is how the key is
    /// first created.
    static var keyStoreForTesting: KeychainItemStore?
    #endif

    private static var keyStore: KeychainItemStore {
        #if DEBUG
        if let keyStoreForTesting {
            return keyStoreForTesting
        }
        #endif
        return KeychainService.store
    }

    /// Retrieves or generates the AES-256 encryption key stored in Keychain.
    private static func getOrCreateKey() throws -> SymmetricKey {
        #if DEBUG
        if let keyOverrideForTesting {
            return keyOverrideForTesting
        }
        #endif

        // Readable while locked after the first unlock, so background sync can encrypt a
        // download. A read that fails because the phone is locked throws: generating a
        // replacement key here would make every existing recording unreadable.
        let keyData = try keyStore.loadOrCreate(
            KeychainItemID(service: nil, account: KeychainService.audioEncryptionKey),
            accessibility: .afterFirstUnlock
        ) {
            SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        }
        return SymmetricKey(data: keyData)
    }

    // MARK: - Encrypt / Decrypt

    /// Encrypts data using AES-GCM. Returns the combined nonce + ciphertext + tag.
    static func encrypt(data: Data) throws -> Data {
        let key: SymmetricKey
        do {
            key = try getOrCreateKey()
        } catch {
            throw EncryptionError.keyGenerationFailed
        }

        do {
            let sealedBox = try AES.GCM.seal(data, using: key)
            guard let combined = sealedBox.combined else {
                throw EncryptionError.encryptionFailed("Failed to produce combined sealed box")
            }
            return combined
        } catch let error as EncryptionError {
            throw error
        } catch {
            throw EncryptionError.encryptionFailed(error.localizedDescription)
        }
    }

    /// Decrypts AES-GCM data (nonce + ciphertext + tag).
    static func decrypt(data: Data) throws -> Data {
        let key: SymmetricKey
        do {
            key = try getOrCreateKey()
        } catch {
            throw EncryptionError.keyGenerationFailed
        }

        do {
            let sealedBox = try AES.GCM.SealedBox(combined: data)
            return try AES.GCM.open(sealedBox, using: key)
        } catch {
            throw EncryptionError.decryptionFailed(error.localizedDescription)
        }
    }

    // MARK: - File Operations

    /// Replaces an audio file with its encrypted version.
    ///
    /// The new file is written beside the old one and then takes its place, so stopping
    /// half way, or a full disk, leaves the original recording as it was.
    ///
    /// - Parameter write: Injected so tests can make the write fail.
    static func encryptFile(
        at url: URL,
        write: (Data, URL) throws -> Void = { data, url in
            // Not `.completeFileProtection`: recording can finish with the phone locked.
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    ) throws {
        let plainData = try Data(contentsOf: url)
        try write(encrypt(data: plainData), url)
    }

    /// Decrypts an encrypted audio file and returns a temporary URL for playback.
    /// US-178: The temp file is registered with the service so it can be cleaned up
    /// centrally on scenePhase==.background or app shutdown — callers no longer need
    /// to track lifetimes individually (plaintext audio was previously leaking to /tmp
    /// on crashes or abandoned playback sessions).
    static func decryptFileForPlayback(at url: URL) throws -> URL {
        let encryptedData = try Data(contentsOf: url)
        let plainData = try decrypt(data: encryptedData)

        try FileManager.default.createDirectory(at: decryptedDirectory, withIntermediateDirectories: true)
        let tempURL = decryptedDirectory
            .appendingPathComponent(UUID().uuidString + ".\(AppConstants.Audio.fileExtension)")
        try plainData.write(to: tempURL)

        registerTempFile(at: tempURL)
        return tempURL
    }

    // MARK: - US-178: Temp File Tracking

    /// Where decrypted copies go, apart from everything else in the temporary directory,
    /// so a sweep can tell them from exports and other apps' files.
    static let decryptedDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("decrypted-audio", isDirectory: true)

    /// Decrypted copies still leased by whoever asked for them: a player that is open,
    /// a draft being transcribed, a share sheet. Each holder ends its lease with
    /// `releaseTempFile(at:)`, which deletes the file.
    private static let tempFilesLock = NSLock()
    private static var trackedTempFiles: Set<URL> = []

    /// Registers a decrypted audio URL for central cleanup. Usually called by
    /// `decryptFileForPlayback(at:)` but exposed for external writers that skip it.
    static func registerTempFile(at url: URL) {
        tempFilesLock.lock()
        defer { tempFilesLock.unlock() }
        trackedTempFiles.insert(url)
    }

    /// Removes a single tracked temp file (e.g., when playback finishes naturally).
    static func releaseTempFile(at url: URL) {
        tempFilesLock.lock()
        let removed = trackedTempFiles.remove(url)
        tempFilesLock.unlock()
        if removed != nil {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Whether a decrypted copy is still in use.
    static func isLeased(_ url: URL) -> Bool {
        tempFilesLock.lock()
        defer { tempFilesLock.unlock() }
        return trackedTempFiles.contains(url)
    }

    /// Deletes decrypted copies nobody holds: ones a crash or an ended process left
    /// behind. Leased ones stay, because going to the background must not pull a file
    /// out from under playback, a draft's transcription or a share sheet. Called from
    /// `LociateApp` when the scene enters the background.
    ///
    /// - Returns: How many files were deleted.
    @discardableResult
    static func cleanupUnleasedTempFiles() -> Int {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: decryptedDirectory, includingPropertiesForKeys: nil
        )) ?? []
        tempFilesLock.lock()
        // By name: the directory listing may spell the path differently (/private/var).
        let leased = Set(trackedTempFiles.map(\.lastPathComponent))
        tempFilesLock.unlock()

        var deleted = 0
        for file in files where !leased.contains(file.lastPathComponent) {
            if (try? FileManager.default.removeItem(at: file)) != nil {
                deleted += 1
            }
        }
        return deleted
    }

    /// Removes every decrypted copy, leased or not. For account deletion, where nothing
    /// may survive; going to the background uses `cleanupUnleasedTempFiles()`.
    static func cleanupTempFiles() {
        tempFilesLock.lock()
        let files = trackedTempFiles
        trackedTempFiles.removeAll()
        tempFilesLock.unlock()
        for url in files {
            try? FileManager.default.removeItem(at: url)
        }
        _ = cleanupUnleasedTempFiles()
    }

    /// Whether a file holds something other than plain audio. False for a file that is
    /// missing or too short to tell.
    static func isFileEncrypted(at url: URL) -> Bool {
        isPlainAudio(at: url) == false
    }

    /// M4A files have "ftyp" at bytes 4 to 7, and CAF files start with "caff". Nil when the
    /// file cannot be read that far.
    private static func isPlainAudio(at url: URL) -> Bool? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 8), header.count == 8 else { return nil }
        return header.dropFirst(4).elementsEqual("ftyp".utf8) || header.starts(with: "caff".utf8)
    }

    // MARK: - Migration

    /// Encrypts recordings that are still plain audio: ones from older versions, and ones
    /// whose encryption failed when they were made.
    ///
    /// Run once per launch, off the main actor.
    ///
    /// - Parameter isUnsaved: Whether a file name belongs to a recording with no note yet.
    ///   It may still be being written, and replacing it would destroy it. Asked just
    ///   before each file is touched, since recording can start during the sweep.
    /// - Returns: How many files were encrypted.
    @discardableResult
    static func migrateUnencryptedFiles(
        in directory: URL = .documentsDirectory,
        isUnsaved: (String) -> Bool
    ) -> Int {
        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        } catch {
            CrashReportingService.capture(error, context: ["operation": "encrypt_recordings"])
            return 0
        }

        var encryptedCount = 0
        for file in files where file.pathExtension == AppConstants.Audio.fileExtension {
            guard isPlainAudio(at: file) == true, !isUnsaved(file.lastPathComponent) else { continue }
            do {
                try encryptFile(at: file)
                encryptedCount += 1
            } catch {
                CrashReportingService.capture(error, context: ["operation": "encrypt_recordings"])
            }
        }
        return encryptedCount
    }
}
