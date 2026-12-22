import Foundation
import Supabase

/// Makes sure the server knows about a plan this phone has.
///
/// The App Store tells the server about a purchase, but not whose it was if it was made
/// before signing in. So once the plan belongs to an account, the server is asked to look.
@MainActor
final class PlanConfirmation {
    private struct Answer: Decodable {
        let tier: SubscriptionTier
    }

    private static let confirmedKey = "loci_plan_known_to_server"

    private let defaults: UserDefaults
    private let ask: () async throws -> SubscriptionTier

    /// - Parameter ask: Has the server look the account's plan up, and returns what it found.
    init(
        defaults: UserDefaults = .standard,
        ask: @escaping () async throws -> SubscriptionTier = PlanConfirmation.askServer
    ) {
        self.defaults = defaults
        self.ask = ask
    }

    static func askServer() async throws -> SubscriptionTier {
        let answer: Answer = try await SupabaseClientProvider.shared.functions.invoke(
            "api/subscription/refresh", options: .init(method: .post)
        )
        return answer.tier
    }

    /// Asks once for each account and plan, and again for as long as the server disagrees.
    ///
    /// - Parameter isRefused: The server has just treated the account as having less, so
    ///   what it said before does not count.
    /// - Returns: Whether the server gives the account this plan.
    @discardableResult
    func confirm(_ tier: SubscriptionTier, for authId: UUID, isRefused: Bool = false) async -> Bool {
        guard tier != .free else { return false }
        let key = "\(authId.uuidString):\(tier.rawValue)"
        if !isRefused, defaults.string(forKey: Self.confirmedKey) == key { return true }

        do {
            guard try await ask() == tier else { return false }
            defaults.set(key, forKey: Self.confirmedKey)
            return true
        } catch {
            // Offline, or the store does not answer. Asked again on the next foreground.
            return false
        }
    }
}
