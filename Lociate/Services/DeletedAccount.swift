import Foundation

/// An account the server has deleted, whose data has to leave this phone.
struct DeletedAccount: Codable, Equatable, Sendable {
    let authId: UUID
    /// Its `public.users.id`, which its notes carry. Nil if this phone never learned it, in
    /// which case its notes have no owner.
    let userId: UUID?
    /// How the security log refers to it. Nil if it had no address.
    let emailDigest: String?
    /// When the server confirmed. What was made on this phone later is somebody else's.
    let date: Date
}

/// Deleted accounts whose data may still be on this phone. One is added as soon as the
/// server confirms and leaves when everything is gone, so a removal that fails or is cut
/// short is finished later.
struct DeletedAccountStore {
    private static let key = "loci_deleted_accounts"

    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var all: [DeletedAccount] {
        guard let data = defaults.data(forKey: Self.key) else { return [] }
        return (try? JSONDecoder().decode([DeletedAccount].self, from: data)) ?? []
    }

    func add(_ account: DeletedAccount) {
        write(all.filter { $0.authId != account.authId } + [account])
    }

    func remove(authId: UUID) {
        write(all.filter { $0.authId != authId })
    }

    private func write(_ accounts: [DeletedAccount]) {
        guard !accounts.isEmpty, let data = try? JSONEncoder().encode(accounts) else {
            defaults.removeObject(forKey: Self.key)
            return
        }
        defaults.set(data, forKey: Self.key)
    }
}
