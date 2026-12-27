import Foundation

/// What came of opening a link from an account email.
enum AccountLinkOutcome: Hashable, Sendable {
    /// The address is confirmed and the user is signed in.
    case confirmed
    /// The user asked to reset their password, is signed in, and has to choose a new one.
    case newPassword
    /// Carries what to tell the user.
    case failed(String)
}

/// The links in account emails open the app at `lociate://auth-callback`. The address is
/// on the auth server's list of allowed redirects.
///
/// A link can only be used by the app that asked for it, because the secret half of the
/// exchange never leaves this phone. The SDK keeps one such secret at a time, so a link
/// that works always belongs to the last email asked for. That is how the app knows what
/// the link is for: neither the link nor the server's answer says so.
struct AccountLink {
    enum Purpose: String {
        case confirmEmail
        case resetPassword
    }

    static let callbackURL = URL(string: "lociate://auth-callback")

    private static let purposeKey = "loci_account_link_purpose"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    static func isCallback(_ url: URL) -> Bool {
        url.scheme == callbackURL?.scheme && url.host == callbackURL?.host
    }

    /// What the last email asked for was about.
    var purpose: Purpose? {
        defaults.string(forKey: Self.purposeKey).flatMap(Purpose.init(rawValue:))
    }

    func remember(_ purpose: Purpose) {
        defaults.set(purpose.rawValue, forKey: Self.purposeKey)
    }

    func forget() {
        defaults.removeObject(forKey: Self.purposeKey)
    }
}
