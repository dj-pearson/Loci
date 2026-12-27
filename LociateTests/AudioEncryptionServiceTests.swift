import CryptoKit
import Foundation
import XCTest

@testable import Lociate

/// US-205: voice recordings are encrypted at rest with a key held in the Keychain.
/// A silent failure here means either unreadable recordings or plaintext audio on
/// disk, and neither was covered by a test.
final class AudioEncryptionServiceTests: XCTestCase {

    private var tempDirectory: URL!

    override func setUpWithError() throws {
        // Pin the key rather than letting the service reach for the Keychain. An
        // unsigned simulator build has no application-identifier entitlement, so every
        // Keychain call fails and these tests would report keyGenerationFailed instead
        // of exercising the cryptography they exist to cover.
        AudioEncryptionService.keyOverrideForTesting = SymmetricKey(size: .bits256)

        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("audio-encryption-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        AudioEncryptionService.keyOverrideForTesting = nil
        AudioEncryptionService.keyStoreForTesting = nil

        if let tempDirectory, FileManager.default.fileExists(atPath: tempDirectory.path) {
            try FileManager.default.removeItem(at: tempDirectory)
        }
    }

    private func writeFile(named name: String, contents: Data) throws -> URL {
        let url = tempDirectory.appendingPathComponent(name)
        try contents.write(to: url)
        return url
    }

    /// Stands in for a recorded M4A: the leading bytes matter, because
    /// `isFileEncrypted` has to distinguish ciphertext from a real container.
    private var fakeM4A: Data {
        var data = Data([0x00, 0x00, 0x00, 0x20, 0x66, 0x74, 0x79, 0x70])  // ....ftyp
        data.append(Data(repeating: 0xAB, count: 4096))
        return data
    }

    // MARK: - Round trip

    func testEncryptThenDecryptReturnsTheOriginalBytes() throws {
        let plaintext = fakeM4A

        let ciphertext = try AudioEncryptionService.encrypt(data: plaintext)
        let recovered = try AudioEncryptionService.decrypt(data: ciphertext)

        XCTAssertEqual(recovered, plaintext)
    }

    func testCiphertextDoesNotContainThePlaintext() throws {
        let plaintext = Data("spare key is under the third flowerpot".utf8)

        let ciphertext = try AudioEncryptionService.encrypt(data: plaintext)

        XCTAssertNotEqual(ciphertext, plaintext)
        XCTAssertFalse(
            ciphertext.range(of: plaintext) != nil,
            "plaintext must not survive verbatim in the ciphertext"
        )
    }

    func testEncryptingTwiceProducesDifferentCiphertext() throws {
        // AES-GCM uses a fresh nonce per seal; identical output would mean a reused
        // nonce, which breaks the cipher's guarantees.
        let plaintext = Data("same input".utf8)

        let first = try AudioEncryptionService.encrypt(data: plaintext)
        let second = try AudioEncryptionService.encrypt(data: plaintext)

        XCTAssertNotEqual(first, second)
        XCTAssertEqual(try AudioEncryptionService.decrypt(data: first), plaintext)
        XCTAssertEqual(try AudioEncryptionService.decrypt(data: second), plaintext)
    }

    func testEmptyPayloadRoundTrips() throws {
        let ciphertext = try AudioEncryptionService.encrypt(data: Data())
        XCTAssertEqual(try AudioEncryptionService.decrypt(data: ciphertext), Data())
    }

    // MARK: - Tamper and wrong-key handling

    func testDecryptingTamperedCiphertextThrows() throws {
        var ciphertext = try AudioEncryptionService.encrypt(data: fakeM4A)
        // Flip a byte in the middle of the sealed box; GCM authentication must catch it.
        let index = ciphertext.index(ciphertext.startIndex, offsetBy: ciphertext.count / 2)
        ciphertext[index] ^= 0xFF

        XCTAssertThrowsError(try AudioEncryptionService.decrypt(data: ciphertext))
    }

    func testDecryptingTruncatedCiphertextThrows() throws {
        let ciphertext = try AudioEncryptionService.encrypt(data: fakeM4A)
        let truncated = ciphertext.prefix(ciphertext.count / 2)

        XCTAssertThrowsError(try AudioEncryptionService.decrypt(data: Data(truncated)))
    }

    func testDecryptingPlaintextThrowsRatherThanReturningGarbage() {
        // A file that was never encrypted must fail loudly, not silently produce
        // corrupt audio the player would choke on.
        XCTAssertThrowsError(try AudioEncryptionService.decrypt(data: fakeM4A))
    }

    // MARK: - File-level operations

    func testEncryptFileReplacesContentsInPlace() throws {
        let plaintext = fakeM4A
        let url = try writeFile(named: "note.m4a", contents: plaintext)

        try AudioEncryptionService.encryptFile(at: url)

        let onDisk = try Data(contentsOf: url)
        XCTAssertNotEqual(onDisk, plaintext, "the file must not still hold plaintext")
        XCTAssertEqual(try AudioEncryptionService.decrypt(data: onDisk), plaintext)
    }

    func testIsFileEncryptedDistinguishesCiphertextFromARealContainer() throws {
        let plaintextURL = try writeFile(named: "plain.m4a", contents: fakeM4A)
        XCTAssertFalse(AudioEncryptionService.isFileEncrypted(at: plaintextURL))

        try AudioEncryptionService.encryptFile(at: plaintextURL)
        XCTAssertTrue(AudioEncryptionService.isFileEncrypted(at: plaintextURL))
    }

    func testDecryptFileForPlaybackYieldsReadablePlaintext() throws {
        let plaintext = fakeM4A
        let url = try writeFile(named: "playme.m4a", contents: plaintext)
        try AudioEncryptionService.encryptFile(at: url)

        let temp = try AudioEncryptionService.decryptFileForPlayback(at: url)
        defer { AudioEncryptionService.cleanupTempFiles() }

        XCTAssertEqual(try Data(contentsOf: temp), plaintext)
        XCTAssertNotEqual(temp, url, "playback must not decrypt over the stored file")
    }

    func testReleaseTempFileDeletesThatFileImmediately() throws {
        let url = try writeFile(named: "release.m4a", contents: fakeM4A)
        try AudioEncryptionService.encryptFile(at: url)
        let temp = try AudioEncryptionService.decryptFileForPlayback(at: url)

        AudioEncryptionService.releaseTempFile(at: temp)

        XCTAssertFalse(
            FileManager.default.fileExists(atPath: temp.path),
            "releasing a tracked temp file must delete it, not just untrack it"
        )
    }

    func testCleanupTempFilesRemovesDecryptedPlaintext() throws {
        // US-178/US-184: a decrypted copy left in /tmp defeats encryption at rest.
        let url = try writeFile(named: "cleanup.m4a", contents: fakeM4A)
        try AudioEncryptionService.encryptFile(at: url)
        let temp = try AudioEncryptionService.decryptFileForPlayback(at: url)

        XCTAssertTrue(FileManager.default.fileExists(atPath: temp.path))

        // Only cleanupTempFiles() here: releaseTempFile() deletes the file itself,
        // so calling it first would make this pass without exercising cleanup.
        AudioEncryptionService.cleanupTempFiles()

        XCTAssertFalse(
            FileManager.default.fileExists(atPath: temp.path),
            "decrypted plaintext must not survive cleanup"
        )
    }

    func testGoingToTheBackgroundKeepsCopiesInUse() throws {
        let url = try writeFile(named: "inuse.m4a", contents: fakeM4A)
        try AudioEncryptionService.encryptFile(at: url)
        let playing = try AudioEncryptionService.decryptFileForPlayback(at: url)
        defer { AudioEncryptionService.releaseTempFile(at: playing) }
        XCTAssertTrue(AudioEncryptionService.isLeased(playing))

        AudioEncryptionService.cleanupUnleasedTempFiles()

        XCTAssertTrue(FileManager.default.fileExists(atPath: playing.path), "playback lost its file")
        XCTAssertEqual(try Data(contentsOf: playing), fakeM4A)
    }

    func testGoingToTheBackgroundDeletesCopiesNobodyHolds() throws {
        // What a crash leaves: a decrypted copy that no lease in this process knows about.
        try FileManager.default.createDirectory(
            at: AudioEncryptionService.decryptedDirectory, withIntermediateDirectories: true
        )
        let orphan = AudioEncryptionService.decryptedDirectory.appendingPathComponent("\(UUID().uuidString).m4a")
        try fakeM4A.write(to: orphan)
        // Something else in the temporary directory is not ours to delete.
        let export = try writeFile(named: "export.zip", contents: Data("zip".utf8))

        let url = try writeFile(named: "kept.m4a", contents: fakeM4A)
        try AudioEncryptionService.encryptFile(at: url)
        let leased = try AudioEncryptionService.decryptFileForPlayback(at: url)
        defer { AudioEncryptionService.releaseTempFile(at: leased) }

        XCTAssertGreaterThanOrEqual(AudioEncryptionService.cleanupUnleasedTempFiles(), 1)

        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path), "plaintext outlived its process")
        XCTAssertTrue(FileManager.default.fileExists(atPath: leased.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: export.path))
    }

    func testAReleasedCopyIsNoLongerLeased() throws {
        let url = try writeFile(named: "done.m4a", contents: fakeM4A)
        try AudioEncryptionService.encryptFile(at: url)
        let temp = try AudioEncryptionService.decryptFileForPlayback(at: url)
        AudioEncryptionService.releaseTempFile(at: temp)
        XCTAssertFalse(AudioEncryptionService.isLeased(temp))
    }

    // MARK: - US-284: creating the key

    /// Each of 50 threads used to be able to make its own key. The last one saved won,
    /// and everything encrypted with the others was lost.
    func testConcurrentFirstEncryptionsShareOneKey() throws {
        let keychain = LockedKeychain()
        AudioEncryptionService.keyOverrideForTesting = nil
        AudioEncryptionService.keyStoreForTesting = KeychainItemStore(backend: keychain)

        let plaintext = fakeM4A
        let lock = NSLock()
        var ciphertexts: [Data] = []
        DispatchQueue.concurrentPerform(iterations: 50) { _ in
            guard let sealed = try? AudioEncryptionService.encrypt(data: plaintext) else { return }
            lock.lock()
            ciphertexts.append(sealed)
            lock.unlock()
        }

        XCTAssertEqual(ciphertexts.count, 50)
        XCTAssertEqual(keychain.itemCount, 1)
        for ciphertext in ciphertexts {
            XCTAssertEqual(try AudioEncryptionService.decrypt(data: ciphertext), plaintext)
        }
    }

    // MARK: - US-284: failures keep the recording

    func testFailedWriteLeavesTheOriginal() throws {
        let url = try writeFile(named: "full-disk.m4a", contents: fakeM4A)
        XCTAssertThrowsError(try AudioEncryptionService.encryptFile(at: url) { _, _ in throw TestFailure() })
        XCTAssertEqual(try Data(contentsOf: url), fakeM4A)
    }

    func testMissingKeyLeavesTheOriginal() throws {
        let keychain = FakeKeychain()
        keychain.addStatus = KeychainStatus.interactionNotAllowed
        AudioEncryptionService.keyOverrideForTesting = nil
        AudioEncryptionService.keyStoreForTesting = KeychainItemStore(backend: keychain)

        let url = try writeFile(named: "no-key.m4a", contents: fakeM4A)
        XCTAssertThrowsError(try AudioEncryptionService.encryptFile(at: url))
        XCTAssertEqual(try Data(contentsOf: url), fakeM4A)
    }

    func testSweepEncryptsOnlySavedPlainRecordings() throws {
        let plain = try writeFile(named: "plain.m4a", contents: fakeM4A)
        let unsaved = try writeFile(named: "unsaved.m4a", contents: fakeM4A)
        let other = try writeFile(named: "notes.txt", contents: fakeM4A)
        let encrypted = try writeFile(named: "encrypted.m4a", contents: fakeM4A)
        try AudioEncryptionService.encryptFile(at: encrypted)
        let before = try Data(contentsOf: encrypted)

        let count = AudioEncryptionService.migrateUnencryptedFiles(in: tempDirectory) { $0 == "unsaved.m4a" }

        XCTAssertEqual(count, 1)
        XCTAssertEqual(try AudioEncryptionService.decrypt(data: Data(contentsOf: plain)), fakeM4A)
        XCTAssertEqual(try Data(contentsOf: unsaved), fakeM4A)
        XCTAssertEqual(try Data(contentsOf: other), fakeM4A)
        XCTAssertEqual(try Data(contentsOf: encrypted), before, "encrypting twice would make it unreadable")
    }
}

/// `FakeKeychain` made safe for many threads, as the real one is.
private final class LockedKeychain: KeychainBackend, @unchecked Sendable {
    private let lock = NSLock()
    private let keychain = FakeKeychain()

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    var itemCount: Int { locked { keychain.items.count } }

    func add(_ id: KeychainItemID, data: Data, accessibility: KeychainAccessibility) -> Int32 {
        locked { keychain.add(id, data: data, accessibility: accessibility) }
    }

    func update(_ id: KeychainItemID, data: Data?, accessibility: KeychainAccessibility) -> Int32 {
        locked { keychain.update(id, data: data, accessibility: accessibility) }
    }

    func read(_ id: KeychainItemID) -> (status: Int32, data: Data?) {
        locked { keychain.read(id) }
    }

    func delete(_ id: KeychainItemID) -> Int32 {
        locked { keychain.delete(id) }
    }
}
