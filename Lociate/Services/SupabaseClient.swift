import Foundation
import Supabase

enum SupabaseConfig {
    #if DEBUG
    /// In DEBUG builds, allow overriding the Supabase URL via the
    /// LOCIATE_SUPABASE_URL environment variable (e.g., set in the Xcode scheme)
    /// so developers can point at a local or staging instance without
    /// modifying BuildSecrets.
    static let url: URL = {
        if let override = ProcessInfo.processInfo.environment["LOCIATE_SUPABASE_URL"],
           !override.isEmpty,
           let overrideURL = URL(string: override) {
            return overrideURL
        }
        return configuredURL()
    }()
    #else
    static let url: URL = configuredURL()
    #endif

    /// The base URL from the generated build secrets.
    ///
    /// An unparseable value here means the build was configured wrong, and every
    /// network call in the app would fail — so this stops immediately with a message
    /// naming the offending value, rather than force-unwrapping into an unlabelled
    /// crash. `BuildSecretsValidator` is what catches it before launch.
    private static func configuredURL() -> URL {
        guard let url = URL(string: BuildSecrets.supabaseURL) else {
            preconditionFailure(
                "BuildSecrets.supabaseURL is not a valid URL: \"\(BuildSecrets.supabaseURL)\". " +
                    "Re-run scripts/generate-secrets.sh --ios."
            )
        }
        return url
    }

    static let anonKey = BuildSecrets.supabaseAnonKey
}

enum SupabaseClientProvider {
    /// Certificate pinning delegate for securing API connections.
    static let certificatePinningDelegate = CertificatePinningDelegate()

    static let shared: SupabaseClient = {
        let configuration = URLSessionConfiguration.default
        let session = URLSession(
            configuration: configuration,
            delegate: certificatePinningDelegate,
            delegateQueue: nil
        )

        return SupabaseClient(
            supabaseURL: SupabaseConfig.url,
            supabaseKey: SupabaseConfig.anonKey,
            options: .init(
                auth: .init(
                    storage: KeychainAuthStorage(),
                    flowType: .pkce
                ),
                global: .init(
                    session: session
                )
            )
        )
    }()
}

// MARK: - Keychain Auth Storage

/// Where supabase-swift keeps the session. Readable while locked after the first unlock,
/// so background work can use it; see `KeychainService` for the trade-off.
private struct KeychainAuthStorage: AuthLocalStorage {
    private let keychain = KeychainService.store

    private func item(_ key: String) -> KeychainItemID {
        KeychainItemID(service: KeychainService.authService, account: key)
    }

    func store(key: String, value: Data) throws {
        try keychain.save(item(key), data: value, accessibility: .afterFirstUnlock)
    }

    func retrieve(key: String) throws -> Data? {
        try keychain.load(item(key))
    }

    func remove(key: String) throws {
        try keychain.delete(item(key))
    }
}
