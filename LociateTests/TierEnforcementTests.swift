import SwiftData
import XCTest

@testable import Lociate

/// US-205: tier enforcement is the revenue boundary — a mistake here either gives
/// away paid features or blocks a paying customer. It had no coverage at all.
final class TierEnforcementTests: XCTestCase {

    private var container: ModelContainer!
    private var context: ModelContext!

    override func setUpWithError() throws {
        container = try ModelContainer(
            for: ModelContainerConfiguration.schema,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        context = ModelContext(container)
    }

    override func tearDown() {
        context = nil
        container = nil
    }

    private func insertLoci(count: Int, isArchived: Bool = false, isShared: Bool = false, owner: UUID? = nil) {
        for index in 0..<count {
            let locus = Locus(
                latitude: 40.0 + Double(index) / 1000,
                longitude: -111.0 + Double(index) / 1000,
                audioFileURL: "/tmp/test-\(UUID().uuidString).m4a",
                transcription: "note \(index)",
                isShared: isShared,
                isArchived: isArchived
            )
            locus.ownerUserId = owner
            context.insert(locus)
        }
        try? context.save()
    }

    // MARK: - Free tier locus cap

    @MainActor
    func testFreeTierAllowsUpToTheCap() {
        insertLoci(count: AppConstants.maxFreeLocis - 1)
        XCTAssertTrue(TierEnforcement.canCreateLocus(tier: .free, modelContext: context))
    }

    @MainActor
    func testFreeTierBlocksAtTheCap() {
        insertLoci(count: AppConstants.maxFreeLocis)
        XCTAssertFalse(TierEnforcement.canCreateLocus(tier: .free, modelContext: context))
    }

    @MainActor
    func testPaidTiersAreNeverCapped() {
        insertLoci(count: AppConstants.maxFreeLocis + 50)
        XCTAssertTrue(TierEnforcement.canCreateLocus(tier: .premium, modelContext: context))
        XCTAssertTrue(TierEnforcement.canCreateLocus(tier: .family, modelContext: context))
    }

    @MainActor
    func testArchivedLociDoNotCountAgainstTheCap() {
        // Matches the server-side trigger in 008_tier_enforcement.sql. If the two
        // disagree, a user is blocked locally but allowed remotely, or vice versa.
        insertLoci(count: AppConstants.maxFreeLocis, isArchived: true)
        XCTAssertTrue(TierEnforcement.canCreateLocus(tier: .free, modelContext: context))
    }

    /// US-294: the app left shared notes out while the server counted them, so a free
    /// user could make a note here that the server then refused.
    @MainActor
    func testOwnSharedLociCountAgainstTheCap() {
        insertLoci(count: AppConstants.maxFreeLocis, isShared: true)
        XCTAssertFalse(TierEnforcement.canCreateLocus(tier: .free, modelContext: context))
    }

    @MainActor
    func testOnlyOwnActiveLociAreCounted() throws {
        let me = UUID()
        insertLoci(count: 3)
        insertLoci(count: 2, isShared: true, owner: me)
        insertLoci(count: 4, isArchived: true, owner: me)
        insertLoci(count: 5, isShared: true, owner: UUID())
        let deleted = try XCTUnwrap(context.fetch(FetchDescriptor<Locus>()).first { !$0.isArchived && $0.ownerUserId == nil })
        deleted.deletedAt = Date()
        try context.save()

        XCTAssertEqual(TierEnforcement.ownActiveLociCount(in: context, currentUserId: me), 4)
    }

    // MARK: - The plan in use (US-293)

    @MainActor
    func testThePlanSurvivesARelaunchWithoutAConnection() throws {
        let defaults = try TestSupport.makeDefaults()
        defaults.set(SubscriptionTier.family.rawValue, forKey: "loci_last_known_tier")
        XCTAssertEqual(SubscriptionService(defaults: defaults).currentTier, .family)
    }

    @MainActor
    func testFreeUsersGetNoAutomaticCategory() {
        let text = "Buy milk at the grocery store on sale"
        XCTAssertEqual(AICategoryService.categorize(transcription: text, tier: .free), .general)
        XCTAssertNotEqual(AICategoryService.categorize(transcription: text, tier: .premium), .general)
    }

    // MARK: - Feature gates, tier by tier

    @MainActor
    func testFreeTierGatesEveryPremiumFeature() {
        XCTAssertFalse(TierEnforcement.canUseAI(tier: .free))
        XCTAssertFalse(TierEnforcement.canSync(tier: .free))
        XCTAssertFalse(TierEnforcement.canUseWidget(tier: .free))
        XCTAssertFalse(TierEnforcement.canSearch(tier: .free))
        XCTAssertFalse(TierEnforcement.canShareWithFamily(tier: .free))
    }

    @MainActor
    func testPremiumUnlocksEverythingExceptFamilySharing() {
        XCTAssertTrue(TierEnforcement.canUseAI(tier: .premium))
        XCTAssertTrue(TierEnforcement.canSync(tier: .premium))
        XCTAssertTrue(TierEnforcement.canUseWidget(tier: .premium))
        XCTAssertTrue(TierEnforcement.canSearch(tier: .premium))
        // The Family tier's only differentiator — if this ever returns true,
        // the Family plan has nothing left to sell.
        XCTAssertFalse(TierEnforcement.canShareWithFamily(tier: .premium))
    }

    @MainActor
    func testFamilyUnlocksEverything() {
        XCTAssertTrue(TierEnforcement.canUseAI(tier: .family))
        XCTAssertTrue(TierEnforcement.canSync(tier: .family))
        XCTAssertTrue(TierEnforcement.canUseWidget(tier: .family))
        XCTAssertTrue(TierEnforcement.canSearch(tier: .family))
        XCTAssertTrue(TierEnforcement.canShareWithFamily(tier: .family))
    }

    @MainActor
    func testTierLimitsMatchThePublishedPricingTable() {
        // CLAUDE.md documents the tier table; these numbers are what the paywall
        // copy promises.
        XCTAssertEqual(SubscriptionTier.free.limits.maxLoci, 10)
        XCTAssertEqual(SubscriptionTier.premium.limits.maxLoci, .max)
        XCTAssertEqual(SubscriptionTier.family.limits.maxLoci, .max)
    }

    // MARK: - blockedFeature mapping

    @MainActor
    func testBlockedFeatureReportsTheRightReasonForFreeUsers() {
        XCTAssertEqual(
            TierEnforcement.blockedFeature(for: .aiCategorization, tier: .free),
            .aiCategorization
        )
        XCTAssertEqual(TierEnforcement.blockedFeature(for: .cloudSync, tier: .free), .cloudSync)
        XCTAssertEqual(TierEnforcement.blockedFeature(for: .widget, tier: .free), .widget)
        XCTAssertEqual(TierEnforcement.blockedFeature(for: .search, tier: .free), .search)
        XCTAssertEqual(
            TierEnforcement.blockedFeature(for: .familySharing, tier: .free),
            .familySharing
        )
    }

    @MainActor
    func testBlockedFeatureReturnsNilWhenTheTierAllowsIt() {
        XCTAssertNil(TierEnforcement.blockedFeature(for: .aiCategorization, tier: .premium))
        XCTAssertNil(TierEnforcement.blockedFeature(for: .familySharing, tier: .family))
    }

    @MainActor
    func testUnlimitedLociIsOnlyBlockedOnceTheCapIsReached() {
        insertLoci(count: AppConstants.maxFreeLocis - 1)
        XCTAssertNil(
            TierEnforcement.blockedFeature(
                for: .unlimitedLoci, tier: .free, modelContext: context
            )
        )

        insertLoci(count: 1)
        XCTAssertEqual(
            TierEnforcement.blockedFeature(
                for: .unlimitedLoci, tier: .free, modelContext: context
            ),
            .lociLimit
        )
    }

    @MainActor
    func testUnlimitedLociWithoutAContextCannotBlock() {
        // The overload takes an optional context; passing none must not
        // accidentally report a limit the caller cannot have checked.
        XCTAssertNil(TierEnforcement.blockedFeature(for: .unlimitedLoci, tier: .free))
    }
}
