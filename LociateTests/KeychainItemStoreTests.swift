import XCTest

@testable import Lociate

/// US-277: replacing an item used to delete it first, so a write that failed lost the
/// old value too. For the session that was a sign-out.
final class KeychainItemStoreTests: XCTestCase {
    private let session = KeychainItemID(service: "auth", account: "session")
    private let old = Data("old".utf8)
    private let new = Data("new".utf8)

    func testFailedWriteKeepsTheOldValue() throws {
        let keychain = FakeKeychain()
        let store = KeychainItemStore(backend: keychain)
        try store.save(session, data: old, accessibility: .afterFirstUnlock)

        keychain.updateStatus = KeychainStatus.interactionNotAllowed
        XCTAssertThrowsError(try store.save(session, data: new, accessibility: .afterFirstUnlock)) { error in
            XCTAssertEqual((error as? KeychainError)?.isLocked, true)
        }

        XCTAssertEqual(try store.load(session), old)
        XCTAssertEqual(keychain.deleteCount, 0)
    }

    func testSaveUpdatesInPlace() throws {
        let keychain = FakeKeychain()
        let store = KeychainItemStore(backend: keychain)
        try store.save(session, data: old, accessibility: .whenUnlocked)
        try store.save(session, data: new, accessibility: .afterFirstUnlock)

        XCTAssertEqual(keychain.items[session], .init(data: new, accessibility: .afterFirstUnlock))
        XCTAssertEqual(keychain.deleteCount, 0)
    }

    func testMissingItemIsNilButAnUnreadableOneThrows() throws {
        let keychain = FakeKeychain()
        let store = KeychainItemStore(backend: keychain)
        XCTAssertNil(try store.load(session))
        XCTAssertFalse(store.isLocked(session))

        try store.save(session, data: old, accessibility: .whenUnlocked)
        keychain.isLocked = true
        XCTAssertTrue(store.isLocked(session))
        XCTAssertThrowsError(try store.load(session))
    }

    // MARK: - Audio key

    func testKeyIsCreatedOnce() throws {
        let store = KeychainItemStore(backend: FakeKeychain())
        let first = try store.loadOrCreate(session, accessibility: .afterFirstUnlock) { self.old }
        let second = try store.loadOrCreate(session, accessibility: .afterFirstUnlock) { self.new }
        XCTAssertEqual(first, old)
        XCTAssertEqual(second, old)
    }

    func testKeyIsNeverReplacedWhileUnreadable() throws {
        let keychain = FakeKeychain()
        let store = KeychainItemStore(backend: keychain)
        try store.save(session, data: old, accessibility: .whenUnlocked)
        keychain.isLocked = true

        XCTAssertThrowsError(
            try store.loadOrCreate(session, accessibility: .afterFirstUnlock) { self.new }
        )
        XCTAssertEqual(keychain.items[session]?.data, old)
    }

    // MARK: - Upgrade

    func testUpgradeKeepsValuesAndLoosensOnlyTheListedItems() throws {
        let keychain = FakeKeychain()
        let store = KeychainItemStore(backend: keychain)
        let audioKey = KeychainItemID(service: nil, account: KeychainService.audioEncryptionKey)
        let authSession = KeychainItemID(service: KeychainService.authService, account: "token")
        let activity = KeychainItemID(service: nil, account: "activity")
        for id in [audioKey, authSession, activity] {
            try store.save(id, data: old, accessibility: .whenUnlocked)
        }
        let defaults = try TestSupport.makeDefaults()

        // Locked: nothing moves, and it must try again rather than record success.
        keychain.isLocked = true
        KeychainService.migrateBackgroundItemsIfNeeded(store: store, defaults: defaults)
        XCTAssertEqual(keychain.items[audioKey]?.accessibility, .whenUnlocked)

        keychain.isLocked = false
        KeychainService.migrateBackgroundItemsIfNeeded(store: store, defaults: defaults)
        XCTAssertEqual(keychain.items[audioKey], .init(data: old, accessibility: .afterFirstUnlock))
        XCTAssertEqual(keychain.items[authSession], .init(data: old, accessibility: .afterFirstUnlock))
        XCTAssertEqual(keychain.items[activity], .init(data: old, accessibility: .whenUnlocked))
    }
}
