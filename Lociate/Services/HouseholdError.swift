import Foundation

/// What can go wrong with a household, in words the user can act on.
enum HouseholdError: LocalizedError, Equatable {
    case notAuthenticated
    case invalidName
    case invalidCode
    case codeExpired
    case householdFull
    case alreadyInHousehold
    case familyPlanRequired
    case ownerPlanInactive
    case noHousehold
    case notOwner
    case ownerCannotLeave
    case tooManyAttempts
    case offline
    case failed

    /// Reads the server's code. Never its message, which is for people.
    init(_ error: any Error) {
        if let error = error as? HouseholdError {
            self = error
            return
        }
        guard let rejection = error as? SyncRejection else {
            switch SyncProblem(error) {
            case .offline: self = .offline
            case .sessionEnded: self = .notAuthenticated
            default: self = .failed
            }
            return
        }
        // Database functions put the reason in the hint, the edge routes in the code.
        let reason = rejection.hint ?? rejection.code
        self = reason.flatMap { Self.serverReasons[$0] }
            ?? (rejection.kind == .sessionEnded ? .notAuthenticated : .failed)
    }

    /// See "Error codes" in docs/API_CONTRACT.md.
    private static let serverReasons: [String: HouseholdError] = [
        "family_required": .familyPlanRequired,
        "already_in_household": .alreadyInHousehold,
        "invalid_name": .invalidName,
        "invalid_code": .invalidCode,
        "expired": .codeExpired,
        "full": .householdFull,
        "owner_plan_inactive": .ownerPlanInactive,
        "not_owner": .notOwner,
        "household_not_found": .noHousehold,
        "rate_limited": .tooManyAttempts,
    ]

    var errorDescription: String? {
        switch self {
        case .notAuthenticated:
            String(localized: "You must be signed in to manage households.")
        case .invalidName:
            String(localized: "Please enter a valid household name.")
        case .invalidCode:
            String(localized: "That code isn't valid. Check it and try again.")
        case .codeExpired:
            String(localized: "This invite code has expired.")
        case .householdFull:
            String(localized: "This household is full (maximum 6 members).")
        case .alreadyInHousehold:
            String(localized: "You already belong to a household. Leave it first to join or create another.")
        case .familyPlanRequired:
            String(localized: "Creating a household needs the Family plan. If you just subscribed, try again in a few minutes.")
        case .ownerPlanInactive:
            String(localized: "The owner's Family plan isn't active, so nobody can join right now.")
        case .noHousehold:
            String(localized: "No household found.")
        case .notOwner:
            String(localized: "Only the household owner can perform this action.")
        case .ownerCannotLeave:
            String(localized: "The household owner cannot leave. Delete the household instead.")
        case .tooManyAttempts:
            String(localized: "Too many attempts. Please wait before trying again.")
        case .offline:
            String(localized: "Network error. Please check your connection and try again.")
        case .failed:
            String(localized: "Something went wrong. Please try again.")
        }
    }
}
