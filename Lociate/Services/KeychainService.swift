import Foundation
import Security

/// `KeychainBackend` over the real Keychain.
struct SystemKeychainBackend: KeychainBackend {
    private func query(for id: KeychainItemID) -> [String: Any] {
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword]
        if let service = id.service {
            query[kSecAttrService as String] = service
        }
        if let account = id.account {
            query[kSecAttrAccount as String] = account
        }
        return query
    }

    private func attribute(for accessibility: KeychainAccessibility) -> CFString {
        switch accessibility {
        case .whenUnlocked: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        case .afterFirstUnlock: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        }
    }

    func add(_ id: KeychainItemID, data: Data, accessibility: KeychainAccessibility) -> Int32 {
        var item = query(for: id)
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = attribute(for: accessibility)
        // Never replicated to iCloud Keychain.
        item[kSecAttrSynchronizable as String] = kCFBooleanFalse as Any
        return SecItemAdd(item as CFDictionary, nil)
    }

    func update(_ id: KeychainItemID, data: Data?, accessibility: KeychainAccessibility) -> Int32 {
        var changes: [String: Any] = [kSecAttrAccessible as String: attribute(for: accessibility)]
        if let data {
            changes[kSecValueData as String] = data
        }
        return SecItemUpdate(query(for: id) as CFDictionary, changes as CFDictionary)
    }

    func read(_ id: KeychainItemID) -> (status: Int32, data: Data?) {
        var item = query(for: id)
        item[kSecReturnData as String] = true
        item[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: AnyObject?
        let status = SecItemCopyMatching(item as CFDictionary, &result)
        return (status, result as? Data)
    }

    func delete(_ id: KeychainItemID) -> Int32 {
        SecItemDelete(query(for: id) as CFDictionary)
    }
}

/// The app's Keychain items.
///
/// The default class is "readable only while unlocked". Two items are looser, readable
/// from the first unlock after a restart: the Supabase session and the audio key. Both
/// are needed by background refresh, silent pushes and geofence relaunches, which mostly
/// happen while the phone is locked. The cost is that someone holding a locked phone
/// that has been unlocked since boot, and able to break into it, could reach those two.
/// Everything else (activity timestamps, lockout counters) keeps the stricter class.
enum KeychainService {
    static let store = KeychainItemStore(backend: SystemKeychainBackend())

    /// Service name of the items supabase-swift asks us to keep.
    static let authService = "app.lociate.ios.auth"
    static let audioEncryptionKey = "app.lociate.ios.audioEncryptionKey"

    private static let migratedKey = "keychain_background_access_migrated"

    /// Moves items written by earlier versions to the background-readable class. Runs
    /// until it has succeeded once; items keep their values, so nobody is signed out.
    static func migrateBackgroundItemsIfNeeded(
        store: KeychainItemStore = store,
        defaults: UserDefaults = .standard
    ) {
        guard !defaults.bool(forKey: migratedKey) else { return }
        let items = [
            KeychainItemID(service: authService, account: nil),
            KeychainItemID(service: nil, account: audioEncryptionKey),
        ]
        if store.migrateAccessibility(of: items, to: .afterFirstUnlock) {
            defaults.set(true, forKey: migratedKey)
        }
    }
}

extension KeychainItemStore {
    // Items identified by account alone, readable only while unlocked.

    func save(key: String, data: Data) throws {
        try save(KeychainItemID(service: nil, account: key), data: data, accessibility: .whenUnlocked)
    }

    func load(key: String) throws -> Data? {
        try load(KeychainItemID(service: nil, account: key))
    }

    func delete(key: String) throws {
        try delete(KeychainItemID(service: nil, account: key))
    }
}
