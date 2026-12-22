import Foundation
import SwiftData

enum TierEnforcement {

    /// Whether the user can have one more active note on their plan. Taking a note out of
    /// the archive counts too, or archiving would be a way round the limit.
    @MainActor
    static func canCreateLocus(tier: SubscriptionTier, modelContext: ModelContext) -> Bool {
        guard tier == .free else { return true }
        return ownActiveLociCount(in: modelContext) < AppConstants.maxFreeLocis
    }

    /// Checks if AI categorization is available for the given tier.
    static func canUseAI(tier: SubscriptionTier) -> Bool {
        tier.limits.hasAICategorization
    }

    /// Checks if cloud sync is available for the given tier.
    static func canSync(tier: SubscriptionTier) -> Bool {
        tier.limits.hasCloudSync
    }

    /// Checks if the home screen widget is available for the given tier.
    static func canUseWidget(tier: SubscriptionTier) -> Bool {
        tier.limits.hasWidget
    }

    /// Checks if full-text search is available for the given tier.
    static func canSearch(tier: SubscriptionTier) -> Bool {
        tier.limits.hasSearch
    }

    /// Checks if family sharing is available for the given tier.
    static func canShareWithFamily(tier: SubscriptionTier) -> Bool {
        tier.limits.hasFamilySharing
    }

    /// Returns the `BlockedFeature` if a given premium feature is not available,
    /// or `nil` if the feature is accessible.
    @MainActor
    static func blockedFeature(for feature: PremiumFeature, tier: SubscriptionTier, modelContext: ModelContext? = nil) -> BlockedFeature? {
        switch feature {
        case .unlimitedLoci:
            if let modelContext, !canCreateLocus(tier: tier, modelContext: modelContext) {
                return .lociLimit
            }
            return nil
        case .aiCategorization:
            return canUseAI(tier: tier) ? nil : .aiCategorization
        case .cloudSync:
            return canSync(tier: tier) ? nil : .cloudSync
        case .widget:
            return canUseWidget(tier: tier) ? nil : .widget
        case .search:
            return canSearch(tier: tier) ? nil : .search
        case .familySharing:
            return canShareWithFamily(tier: tier) ? nil : .familySharing
        }
    }

    /// Counts the notes that use up the free allowance: those the user wrote that are
    /// neither archived nor deleted, shared with family or not. Notes other people share
    /// do not count. The server's `enforce_loci_tier_limit` trigger counts the same rows.
    @MainActor
    static func ownActiveLociCount(in modelContext: ModelContext) -> Int {
        ownActiveLociCount(in: modelContext, currentUserId: ProfileService.shared.currentUserId)
    }

    static func ownActiveLociCount(in modelContext: ModelContext, currentUserId: UUID?) -> Int {
        let descriptor = FetchDescriptor<Locus>(
            predicate: #Predicate<Locus> { $0.isArchived == false && $0.deletedAt == nil }
        )
        let active = (try? modelContext.fetch(descriptor)) ?? []
        return active.filter { $0.isWritten(by: currentUserId) }.count
    }
}

// MARK: - Blocked Feature

/// Describes which feature was blocked, used by upgrade prompts to show context-aware messaging.
enum BlockedFeature: String, Sendable {
    case lociLimit
    case aiCategorization
    case cloudSync
    case widget
    case search
    case familySharing

    var title: String {
        switch self {
        case .lociLimit:
            String(localized: "Loci Limit Reached")
        case .aiCategorization:
            String(localized: "AI Categorization")
        case .cloudSync:
            String(localized: "Cloud Sync")
        case .widget:
            String(localized: "Home Screen Widget")
        case .search:
            String(localized: "Full-Text Search")
        case .familySharing:
            String(localized: "Family Sharing")
        }
    }

    var message: String {
        switch self {
        case .lociLimit:
            String(localized: "You've reached the free limit of \(AppConstants.maxFreeLocis) loci. Upgrade to Premium for unlimited voice notes.")
        case .aiCategorization:
            String(localized: "AI categorization is a Premium feature. Upgrade to automatically organize your loci.")
        case .cloudSync:
            String(localized: "Cloud sync requires a Premium subscription. Upgrade to back up and sync across devices.")
        case .widget:
            String(localized: "The home screen widget is a Premium feature. Upgrade to see nearby loci at a glance.")
        case .search:
            String(localized: "Full-text search requires a Premium subscription. Upgrade to search all your voice notes.")
        case .familySharing:
            String(localized: "Family sharing requires a Family plan. Upgrade to share loci with up to 6 family members.")
        }
    }
}
