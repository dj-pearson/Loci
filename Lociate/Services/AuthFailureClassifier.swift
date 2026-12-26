import Foundation

/// Decides whether a failed session refresh means "signed out" or "try again later".
///
/// Getting this wrong in one direction signs people out whenever they lose signal; in
/// the other it leaves them looking signed in to an account that no longer works. Only
/// answers the auth server gives explicitly count as signed out. Foundation only.
enum AuthFailureClassifier {
    /// Compared with punctuation, spaces and case removed, so one entry covers the error
    /// code (`refresh_token_not_found`), the message ("Refresh Token Not Found") and the
    /// SDK's own case name (`refreshTokenNotFound`).
    private static let endedSessionMarkers = [
        "refreshtokennotfound",
        "refreshtokenalreadyused",
        "invalidrefreshtoken",
        "sessionnotfound",
        "sessionexpired",
        "sessionmissing",
        "usernotfound",
        "userbanned",
    ]

    /// True when the server rejected the session itself, so no retry can succeed.
    static func isSessionEnded(_ error: Error) -> Bool {
        guard !isConnectivityProblem(error) else { return false }
        let text = normalized(String(describing: error) + " " + error.localizedDescription)
        return endedSessionMarkers.contains { text.contains($0) }
    }

    /// True when the request never got an answer.
    static func isConnectivityProblem(_ error: Error) -> Bool {
        if error is URLError || (error as NSError).domain == NSURLErrorDomain { return true }
        let message = error.localizedDescription.lowercased()
        return message.contains("network") || message.contains("connection") || message.contains("offline")
    }

    /// True when the server wants the user to slow down.
    static func isRateLimit(_ error: Error) -> Bool {
        mentions("ratelimit", error)
    }

    /// True when someone already has an account with the address. Callers must not let
    /// the user see the difference.
    static func isExistingAccount(_ error: Error) -> Bool {
        mentions("useralreadyexists", error) || mentions("emailexists", error)
    }

    /// True when the password was right but the address has not been confirmed.
    static func isEmailUnconfirmed(_ error: Error) -> Bool {
        mentions("emailnotconfirmed", error)
    }

    static func isWeakPassword(_ error: Error) -> Bool {
        mentions("weakpassword", error)
    }

    static func isSamePassword(_ error: Error) -> Bool {
        mentions("samepassword", error)
    }

    private static func mentions(_ marker: String, _ error: Error) -> Bool {
        normalized(String(describing: error)).contains(marker)
    }

    private static func normalized(_ text: String) -> String {
        String(text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }
}
