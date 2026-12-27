import XCTest

@testable import Lociate

final class KeychainUpgradeTests: XCTestCase {
    private let old = Data("old".utf8)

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
