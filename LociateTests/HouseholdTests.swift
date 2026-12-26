import SwiftData
import XCTest

@testable import Lociate

/// US-290: the household on this phone is a copy of what the server says.
final class HouseholdTests: XCTestCase {
    @MainActor
    private struct Fixture {
        let me = UUID()
        let account = UUID()
        let backend: FakeHouseholdBackend
        let profiles = FakeProfileBackend()
        let defaults: UserDefaults
        let container: ModelContainer

        init() throws {
            backend = FakeHouseholdBackend(me: me)
            defaults = try TestSupport.makeDefaults()
            container = try TestSupport.makeContainer()
            profiles.profile = RemoteProfile(
                id: me, displayName: "Me", subscriptionTier: "family", digestEnabled: true, timezone: nil
            )
        }

        func launch(isSignedIn: Bool = true) -> HouseholdViewModel {
            let model = HouseholdViewModel(
                backend: backend, profile: ProfileService(backend: profiles, defaults: defaults)
            )
            let account = isSignedIn ? account : nil
            model.signedInAccount = { account }
            model.attach(container.mainContext)
            return model
        }
    }

    @MainActor
    func testANewHouseholdIsThereAfterARelaunchWithoutAConnection() async throws {
        let fixture = try Fixture()
        let model = fixture.launch()
        try await model.createHousehold(name: "  Smith ")
        XCTAssertTrue(model.isOwner)

        fixture.backend.error = URLError(.notConnectedToInternet)
        let relaunched = fixture.launch()
        XCTAssertEqual(relaunched.currentHousehold?.name, "Smith")
        XCTAssertEqual(relaunched.members.count, 1)
        XCTAssertTrue(relaunched.isOwner)
        await relaunched.refreshMembers()
        XCTAssertTrue(relaunched.hasHousehold, "A lost connection must not remove the household")
    }

    /// A plan bought before signing in has not reached the server by then.
    @MainActor
    func testAPlanTheServerDoesNotKnowYetIsLookedUp() async throws {
        let fixture = try Fixture()
        let model = fixture.launch()
        fixture.backend.error = SyncRejection(code: "P0001", hint: "family_required")
        do {
            try await model.createHousehold(name: "Smith")
            XCTFail("Should have failed")
        } catch {
            XCTAssertEqual(HouseholdError(error), .familyPlanRequired)
        }

        model.confirmPlan = {
            fixture.backend.error = nil
            return true
        }
        try await model.createHousehold(name: "Smith")
        XCTAssertTrue(model.isOwner)
        XCTAssertNil(model.errorMessage)
    }

    @MainActor
    func testJoiningShowsTheRealOwner() async throws {
        let fixture = try Fixture()
        let owner = UUID()
        let id = UUID()
        fixture.backend.joinable = (
            RemoteHousehold(id: id, name: "Jones", ownerId: owner, inviteCode: nil, inviteExpiresAt: nil),
            [
                RemoteMember(id: UUID(), householdId: id, userId: owner, displayName: "Ann", role: "owner"),
                RemoteMember(id: UUID(), householdId: id, userId: fixture.me, displayName: "Me", role: "member"),
            ]
        )
        let model = fixture.launch()
        try await model.joinHousehold(code: " abc234 ")
        XCTAssertEqual(model.currentHousehold?.ownerId, owner)
        XCTAssertEqual(model.memberCount, 2)
        XCTAssertFalse(model.isOwner)
    }

    @MainActor
    func testTheInviteKeepsTheServersExpiry() async throws {
        let fixture = try Fixture()
        let model = fixture.launch()
        try await model.createHousehold(name: "Smith")
        try await model.generateInviteCode()
        XCTAssertEqual(model.inviteCode, "ABC234")
        let expected = try XCTUnwrap(ServerTimestamp.date(from: fixture.backend.invite.expiresAt))
        XCTAssertEqual(model.currentHousehold?.inviteExpiresAt, expected)

        // A date that cannot be read is an error, not a guess.
        fixture.backend.invite = HouseholdInvite(code: "XYZ789", expiresAt: "soon")
        do {
            try await model.generateInviteCode()
            XCTFail("Should have failed")
        } catch {
            XCTAssertEqual(model.inviteCode, "ABC234")
            XCTAssertNotNil(model.errorMessage)
        }
    }

    @MainActor
    func testSignedOutUsersAreToldWhy() async throws {
        let fixture = try Fixture()
        let model = fixture.launch(isSignedIn: false)
        do {
            try await model.createHousehold(name: "Smith")
            XCTFail("Should have failed")
        } catch {
            XCTAssertEqual(error as? HouseholdError, .notAuthenticated)
            XCTAssertEqual(model.errorMessage, HouseholdError.notAuthenticated.localizedDescription)
        }
    }

    @MainActor
    func testOwnersCannotLeave() async throws {
        // Kept in a variable, because the context does not keep its container alive.
        let fixture = try Fixture()
        let model = fixture.launch()
        try await model.createHousehold(name: "Smith")
        do {
            try await model.leaveHousehold()
            XCTFail("Should have failed")
        } catch {
            XCTAssertEqual(error as? HouseholdError, .ownerCannotLeave)
        }
        try await model.deleteHousehold()
        XCTAssertFalse(model.hasHousehold)
        XCTAssertTrue(model.members.isEmpty)
        XCTAssertEqual(try fixture.container.mainContext.fetchCount(FetchDescriptor<Household>()), 0)
    }

    func testErrorsFollowTheServersCodes() {
        let cases: [(SyncRejection, HouseholdError)] = [
            (.init(code: "P0001", hint: "family_required"), .familyPlanRequired),
            (.init(code: "P0001", hint: "already_in_household"), .alreadyInHousehold),
            (.init(code: "P0001", hint: "invalid_name"), .invalidName),
            (.init(code: "invalid_code"), .invalidCode),
            (.init(code: "expired"), .codeExpired),
            (.init(code: "full"), .householdFull),
            (.init(code: "already_in_household"), .alreadyInHousehold),
            (.init(code: "owner_plan_inactive"), .ownerPlanInactive),
            (.init(code: "not_owner"), .notOwner),
            (.init(code: "rate_limited"), .tooManyAttempts),
            (.init(code: "unauthorized"), .notAuthenticated),
            (.init(code: "internal_error"), .failed),
        ]
        for (rejection, expected) in cases {
            XCTAssertEqual(HouseholdError(rejection), expected, rejection.hint ?? rejection.code ?? "")
        }
        XCTAssertEqual(HouseholdError(URLError(.timedOut)), .offline)
    }

    // MARK: - Profile

    @MainActor
    func testProfileChangesWaitForAConnection() async throws {
        let defaults = try TestSupport.makeDefaults()
        let backend = FakeProfileBackend()
        let account = UUID()
        let service = ProfileService(backend: backend, defaults: defaults) { "Asia/Tokyo" }

        backend.error = URLError(.notConnectedToInternet)
        await service.setDisplayName("Ann", authId: account)
        await service.setDigestEnabled(false, authId: account)
        XCTAssertFalse(service.isDigestEnabled)
        XCTAssertTrue(service.hasPendingChanges(for: account))

        backend.error = nil
        backend.profile = RemoteProfile(
            id: UUID(), displayName: "Ann", subscriptionTier: "free", digestEnabled: false, timezone: "UTC"
        )
        let relaunched = ProfileService(backend: backend, defaults: defaults) { "Asia/Tokyo" }
        try await relaunched.refresh(authId: account)
        XCTAssertEqual(backend.updates, [
            ProfileUpdate(displayName: "Ann", digestEnabled: false),
            ProfileUpdate(timezone: "Asia/Tokyo"),
        ])
        XCTAssertFalse(relaunched.isDigestEnabled)
        XCTAssertFalse(relaunched.hasPendingChanges(for: account))
        XCTAssertEqual(relaunched.currentUserId, backend.profile?.id)
    }
}
