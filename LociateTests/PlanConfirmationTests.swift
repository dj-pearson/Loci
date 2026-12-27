import XCTest

@testable import Lociate

/// A plan bought before signing in reaches the server only when somebody asks it to look.
final class PlanConfirmationTests: XCTestCase {
    @MainActor
    private final class Server {
        var answers: [Result<SubscriptionTier, any Error>] = []
        private(set) var questions = 0

        func ask() throws -> SubscriptionTier {
            questions += 1
            return try answers.removeFirst().get()
        }
    }

    @MainActor
    func testAsksUntilTheServerHasThePlanAndThenNoMore() async throws {
        let server = Server()
        let account = UUID()
        let defaults = try TestSupport.makeDefaults()
        let confirmation = PlanConfirmation(defaults: defaults) { try server.ask() }

        server.answers = [.failure(URLError(.notConnectedToInternet)), .success(.free), .success(.family)]
        var isConfirmed = await confirmation.confirm(.family, for: account)
        XCTAssertFalse(isConfirmed, "Offline")
        isConfirmed = await confirmation.confirm(.family, for: account)
        XCTAssertFalse(isConfirmed, "The store has not told the server yet")
        isConfirmed = await confirmation.confirm(.family, for: account)
        XCTAssertTrue(isConfirmed)

        // Also after a relaunch.
        let relaunched = PlanConfirmation(defaults: defaults) { try server.ask() }
        isConfirmed = await relaunched.confirm(.family, for: account)
        XCTAssertTrue(isConfirmed)
        XCTAssertEqual(server.questions, 3)
    }

    @MainActor
    func testAnotherAccountAnotherPlanAndARefusalAreAskedAbout() async throws {
        let server = Server()
        let account = UUID()
        let confirmation = PlanConfirmation(defaults: try TestSupport.makeDefaults()) { try server.ask() }
        server.answers = [.success(.premium), .success(.premium), .success(.family), .success(.family)]

        await confirmation.confirm(.premium, for: account)
        await confirmation.confirm(.premium, for: UUID())
        await confirmation.confirm(.family, for: account)
        await confirmation.confirm(.family, for: account, isRefused: true)
        XCTAssertEqual(server.questions, 4)
    }

    @MainActor
    func testTheFreePlanIsNotAskedAbout() async throws {
        let server = Server()
        let confirmation = PlanConfirmation(defaults: try TestSupport.makeDefaults()) { try server.ask() }
        let isConfirmed = await confirmation.confirm(.free, for: UUID())
        XCTAssertFalse(isConfirmed)
        XCTAssertEqual(server.questions, 0)
    }
}
