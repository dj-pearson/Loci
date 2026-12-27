import Foundation

/// When a stored item can be read. Both classes are "this device only": the item never
/// moves to another device in a backup and never syncs through iCloud Keychain.
enum KeychainAccessibility: Equatable, Sendable {
    /// Readable only while the phone is unlocked.
    case whenUnlocked
    /// Readable from the first unlock after a restart, including while locked.
    case afterFirstUnlock
}

/// Identifies one item, or every item of a service when `account` is nil.
struct KeychainItemID: Hashable, Sendable {
    var service: String?
    var account: String?
}

/// `OSStatus` values this layer reacts to, spelled out so it builds without Security.
enum KeychainStatus {
    static let success: Int32 = 0
    static let duplicateItem: Int32 = -25_299
    static let itemNotFound: Int32 = -25_300
    static let interactionNotAllowed: Int32 = -25_308
}

/// The four SecItem calls. `SystemKeychainBackend` is the real one; tests use a fake.
protocol KeychainBackend: Sendable {
    func add(_ id: KeychainItemID, data: Data, accessibility: KeychainAccessibility) -> Int32
    /// Changes an existing item in place. A nil `data` changes only its accessibility.
    func update(_ id: KeychainItemID, data: Data?, accessibility: KeychainAccessibility) -> Int32
    func read(_ id: KeychainItemID) -> (status: Int32, data: Data?)
    func delete(_ id: KeychainItemID) -> Int32
}

enum KeychainError: Error, LocalizedError, Equatable {
    case saveFailed(Int32)
    case loadFailed(Int32)
    case deleteFailed(Int32)
    case unexpectedData

    /// The phone is locked and the item needs it unlocked. It is still there: try again
    /// later, and never treat this as "no session" or "no key".
    var isLocked: Bool {
        switch self {
        case .saveFailed(let status), .loadFailed(let status), .deleteFailed(let status):
            status == KeychainStatus.interactionNotAllowed
        case .unexpectedData:
            false
        }
    }

    var errorDescription: String? {
        switch self {
        case .saveFailed(let status):
            "Keychain save failed: \(status)"
        case .loadFailed(let status):
            "Keychain load failed: \(status)"
        case .deleteFailed(let status):
            "Keychain delete failed: \(status)"
        case .unexpectedData:
            "Unexpected data format in Keychain"
        }
    }
}

/// Reads and writes Keychain items without ever deleting one in order to replace it.
///
/// Deleting first and then adding loses the old value whenever the add fails. For the
/// session that meant a sign-out; for the audio key it would mean unreadable recordings.
struct KeychainItemStore: Sendable {
    let backend: any KeychainBackend

    func save(_ id: KeychainItemID, data: Data, accessibility: KeychainAccessibility) throws {
        var status = backend.update(id, data: data, accessibility: accessibility)
        if status == KeychainStatus.itemNotFound {
            status = backend.add(id, data: data, accessibility: accessibility)
            if status == KeychainStatus.duplicateItem {
                // Another thread added it between the two calls.
                status = backend.update(id, data: data, accessibility: accessibility)
            }
        }
        guard status == KeychainStatus.success else {
            throw KeychainError.saveFailed(status)
        }
    }

    /// Stores `makeData()` only if the item does not exist, and returns whichever value
    /// ends up stored. Two callers racing to create a key both get the same one.
    func loadOrCreate(
        _ id: KeychainItemID,
        accessibility: KeychainAccessibility,
        makeData: () -> Data
    ) throws -> Data {
        if let existing = try load(id) { return existing }

        let data = makeData()
        let status = backend.add(id, data: data, accessibility: accessibility)
        if status == KeychainStatus.duplicateItem, let winner = try load(id) {
            return winner
        }
        guard status == KeychainStatus.success else {
            throw KeychainError.saveFailed(status)
        }
        return data
    }

    /// Returns nil only when the item does not exist. Every other failure throws.
    func load(_ id: KeychainItemID) throws -> Data? {
        let result = backend.read(id)
        switch result.status {
        case KeychainStatus.success:
            guard let data = result.data else { throw KeychainError.unexpectedData }
            return data
        case KeychainStatus.itemNotFound:
            return nil
        default:
            throw KeychainError.loadFailed(result.status)
        }
    }

    func delete(_ id: KeychainItemID) throws {
        let status = backend.delete(id)
        guard status == KeychainStatus.success || status == KeychainStatus.itemNotFound else {
            throw KeychainError.deleteFailed(status)
        }
    }

    /// Whether the item exists but cannot be read until the phone is unlocked.
    func isLocked(_ id: KeychainItemID) -> Bool {
        backend.read(id).status == KeychainStatus.interactionNotAllowed
    }

    /// Moves existing items to a new accessibility class, keeping their values.
    ///
    /// - Returns: True when nothing is left to migrate. False means try again later,
    ///   typically because the phone is locked.
    func migrateAccessibility(of ids: [KeychainItemID], to accessibility: KeychainAccessibility) -> Bool {
        var isComplete = true
        for id in ids {
            let status = backend.update(id, data: nil, accessibility: accessibility)
            if status != KeychainStatus.success && status != KeychainStatus.itemNotFound {
                isComplete = false
            }
        }
        return isComplete
    }
}
