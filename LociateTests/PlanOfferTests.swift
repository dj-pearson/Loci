import XCTest

@testable import Lociate

/// US-295: the plans screen showed prices, savings and trials that were written into the
/// app instead of coming from the store.
final class PlanOfferTests: XCTestCase {
    private func offer(
        _ price: Decimal, _ text: String, _ period: PlanOffer.Period?, trial: PlanOffer.Period? = nil
    ) -> PlanOffer {
        PlanOffer(id: "plan", price: price, priceText: text, period: period, freeTrial: trial)
    }

    private let month = PlanOffer.Period(value: 1, unit: .month)
    private let year = PlanOffer.Period(value: 1, unit: .year)

    func testSavingsComeFromThePricesAndAreNeverRoundedUp() {
        let monthly = offer(4, "4", month)
        XCTAssertEqual(offer(30, "30", year).savingsPercent(comparedTo: monthly), 37, "37.5% is shown as 37%")
        XCTAssertNil(offer(48, "48", year).savingsPercent(comparedTo: monthly))
        XCTAssertNil(offer(60, "60", year).savingsPercent(comparedTo: monthly), "Dearer is no saving")
        XCTAssertNil(offer(30, "30", year).savingsPercent(comparedTo: nil))
        XCTAssertNil(monthly.savingsPercent(comparedTo: monthly))
        XCTAssertNil(offer(30, "30", nil).savingsPercent(comparedTo: monthly), "A single payment is not a year")
    }

    func testTheTermsNameThePriceThePeriodAndTheTrial() {
        let price = "CHF 30.00"
        let plain = offer(30, price, year)
        XCTAssertTrue(plain.disclosure.contains(price))
        XCTAssertTrue(plain.disclosure.contains("Renews automatically"))
        XCTAssertTrue(plain.disclosure.contains("24 hours"))
        XCTAssertFalse(plain.disclosure.contains("Free"))

        let trial = offer(30, price, year, trial: PlanOffer.Period(value: 2, unit: .week))
        XCTAssertTrue(trial.disclosure.contains("2 weeks"), trial.disclosure)
        XCTAssertTrue(trial.disclosure.contains(plain.billedText))
    }

    func testASinglePaymentDoesNotClaimToRenew() {
        let lifetime = offer(60, "EUR 60", nil)
        XCTAssertEqual(lifetime.billedText, "EUR 60")
        XCTAssertFalse(lifetime.disclosure.contains("Renews automatically"))
        XCTAssertFalse(lifetime.disclosure.contains("24 hours"))
    }
}

/// A Release build with no RevenueCat key used to show a paywall whose every button failed.
final class PurchasesAvailabilityTests: XCTestCase {
    func testOnlyARealKeyConfiguresPurchases() {
        XCTAssertFalse(RevenueCatConfiguration.isUsableKey(""))
        XCTAssertFalse(RevenueCatConfiguration.isUsableKey("  \n"))
        XCTAssertFalse(RevenueCatConfiguration.isUsableKey("appl_REPLACE_WITH_KEY"))
        XCTAssertTrue(RevenueCatConfiguration.isUsableKey("appl_AbCdEf123"))
    }

    @MainActor
    func testWithoutAKeyNothingWaitsForTheStore() async throws {
        let service = SubscriptionService(defaults: try TestSupport.makeDefaults())
        XCTAssertTrue(service.isStoreAvailable)
        service.markStoreUnavailable()
        XCTAssertFalse(service.isStoreAvailable)

        do {
            _ = try await service.restorePurchases()
            XCTFail("Restoring must say purchases are unavailable, not hang or reach RevenueCat")
        } catch is SubscriptionService.StoreUnavailable {
            // Expected.
        }
        XCTAssertFalse(service.isLoading)
    }
}
