import Foundation

/// What Settings and Account show about the account.
///
/// Built from the services on every render. Nothing here is stored, so it cannot disagree
/// with them.
struct AccountSummary: Equatable {
    let isSignedIn: Bool
    let displayName: String
    let email: String?
    let tier: SubscriptionTier

    @MainActor
    init(auth: AuthService, tier: SubscriptionTier) {
        isSignedIn = auth.isAuthenticated
        displayName = auth.currentUser?.displayName
            ?? (auth.isAuthenticated ? String(localized: "User") : String(localized: "Guest"))
        email = auth.isAuthenticated ? auth.supabaseEmail : nil
        self.tier = tier
    }

    var initial: String {
        String(displayName.prefix(1)).uppercased()
    }
}
