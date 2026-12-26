import Foundation
import SwiftData

/// The household the user belongs to. The server decides who is in it; what is stored
/// here is a copy, so the screens work offline.
@MainActor
@Observable
final class HouseholdViewModel {
    // MARK: - Published State

    private(set) var currentHousehold: Household?
    private(set) var members: [HouseholdMember] = []
    private(set) var inviteCode: String?
    private(set) var isLoading = false
    private(set) var errorMessage: String?

    /// The auth uid of the signed-in account, or nil.
    @ObservationIgnored var signedInAccount: () -> UUID? = { nil }
    /// Brings the notes on this phone in line with the households the user is in.
    /// Gets the user's id and the ids of those households.
    @ObservationIgnored var applyMembership: (UUID, [UUID]) async throws -> Void = { _, _ in }

    /// Called after the user changed something about the household, so notes can sync.
    @ObservationIgnored var householdDidChange: () -> Void = {}

    /// Called when the server says the plan does not cover this. Returns whether it is
    /// worth another try.
    @ObservationIgnored var confirmPlan: () async -> Bool = { false }

    private let backend: any HouseholdBackend
    private let profile: ProfileService
    @ObservationIgnored private var modelContext: ModelContext?

    init(backend: (any HouseholdBackend)? = nil, profile: ProfileService? = nil) {
        self.backend = backend ?? SupabaseHouseholdBackend()
        self.profile = profile ?? .shared
    }

    /// Connects the store and shows what it has. Needs no connection.
    func attach(_ modelContext: ModelContext) {
        self.modelContext = modelContext
        loadLocalHousehold()
    }

    // MARK: - Create

    func createHousehold(name: String) async throws {
        try await perform { userId in
            let name = InputSanitizer.sanitizeHouseholdName(name)
            guard !name.isEmpty else { throw HouseholdError.invalidName }
            do {
                _ = try await self.createOnServer(name: name)
            } catch let error where HouseholdError(error) == .alreadyInHousehold {
                // Joined on another device, or an earlier answer got lost. Show it.
                try await self.refresh(userId: userId)
                throw error
            }
            AnalyticsService.shared.trackHouseholdCreated()
        }
    }

    private func createOnServer(name: String) async throws -> RemoteHousehold {
        do {
            return try await backend.create(name: name)
        } catch let error where HouseholdError(error) == .familyPlanRequired {
            // Bought before signing in, for example.
            guard await confirmPlan() else { throw error }
            return try await backend.create(name: name)
        }
    }

    // MARK: - Join

    /// Joins with an invite code. Free accounts can, because the owner's plan covers them.
    func joinHousehold(code: String) async throws {
        try await perform { userId in
            let code = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            guard !code.isEmpty else { throw HouseholdError.invalidCode }
            do {
                try await self.backend.join(code: code)
            } catch let error where HouseholdError(error) == .alreadyInHousehold {
                try await self.refresh(userId: userId)
                throw error
            }
            AnalyticsService.shared.trackHouseholdJoined()
        }
    }

    // MARK: - Leave & Delete

    /// Owners cannot leave; they delete the household.
    func leaveHousehold() async throws {
        try await perform(refreshingAfter: false) { userId in
            guard let household = self.currentHousehold else { throw HouseholdError.noHousehold }
            guard household.ownerId != userId else { throw HouseholdError.ownerCannotLeave }
            try await self.backend.leave(householdId: household.id, userId: userId)
            try await self.didLeave(userId: userId)
        }
    }

    func deleteHousehold() async throws {
        try await perform(refreshingAfter: false) { userId in
            guard let household = self.currentHousehold else { throw HouseholdError.noHousehold }
            guard household.ownerId == userId else { throw HouseholdError.notOwner }
            try await self.backend.delete(householdId: household.id)
            try await self.didLeave(userId: userId)
        }
    }

    /// The server has let go of the household, so other people's notes go now and not at
    /// the next refresh, which could be a while without a connection.
    private func didLeave(userId: UUID) async throws {
        try store([], members: [])
        loadLocalHousehold()
        try await applyMembership(userId, [])
    }

    // MARK: - Members

    func removeMember(_ member: HouseholdMember) async throws {
        let memberId = member.id
        let isOwnerRow = member.role == .owner
        try await perform { userId in
            guard let household = self.currentHousehold else { throw HouseholdError.noHousehold }
            guard household.ownerId == userId else { throw HouseholdError.notOwner }
            guard !isOwnerRow else { throw HouseholdError.ownerCannotLeave }
            try await self.backend.remove(memberId: memberId, householdId: household.id)
        }
    }

    // MARK: - Invites

    func generateInviteCode() async throws {
        try await perform(refreshingAfter: false) { _ in
            guard let household = self.currentHousehold else { throw HouseholdError.noHousehold }
            let invite = try await self.backend.generateInvite(householdId: household.id)
            guard let expiresAt = ServerTimestamp.date(from: invite.expiresAt) else {
                throw HouseholdError.failed
            }
            household.inviteCode = invite.code
            household.inviteExpiresAt = expiresAt
            self.inviteCode = invite.code
            try? self.modelContext?.save()
        }
    }

    // MARK: - Refresh

    /// Asks the server which households the user is in, stores the answer, and drops notes
    /// from households they are no longer in.
    ///
    /// - Returns: The ids of those households.
    @discardableResult
    func refresh(userId: UUID) async throws -> [UUID] {
        // Without an answer, what is stored stays.
        let remote = try await RetryHelper.withRetry(shouldRetry: RetryHelper.isTransientError) {
            try await self.backend.fetch()
        }
        let myHouseholdIds = Set(remote.members.filter { $0.userId == userId }.map(\.householdId))
        let households = remote.households.filter { myHouseholdIds.contains($0.id) }
        // Both requests have to agree before anything is removed.
        guard households.count == myHouseholdIds.count else { throw HouseholdError.failed }

        try store(households, members: remote.members.filter { myHouseholdIds.contains($0.householdId) })
        loadLocalHousehold()
        let ids = Array(myHouseholdIds)
        try await applyMembership(userId, ids)
        return ids
    }

    /// Pull to refresh.
    func refreshMembers() async {
        do {
            guard let account = signedInAccount() else { throw HouseholdError.notAuthenticated }
            try await refresh(userId: try await profile.userId(for: account))
            householdDidChange()
        } catch {
            errorMessage = HouseholdError(error).localizedDescription
        }
    }

    /// Updates rows in place, because a screen may be showing them.
    private func store(_ households: [RemoteHousehold], members: [RemoteMember]) throws {
        guard let modelContext else { return }
        do {
            for local in try modelContext.fetch(FetchDescriptor<Household>())
            where !households.contains(where: { $0.id == local.id }) {
                modelContext.delete(local)
            }
            for local in try modelContext.fetch(FetchDescriptor<HouseholdMember>())
            where !members.contains(where: { $0.id == local.id }) {
                modelContext.delete(local)
            }

            for remote in households {
                let expiresAt = remote.inviteExpiresAt.flatMap(ServerTimestamp.date(from:)) ?? .distantPast
                let id = remote.id
                if let local = try modelContext.fetch(
                    FetchDescriptor<Household>(predicate: #Predicate { $0.id == id })
                ).first {
                    local.name = remote.name
                    local.ownerId = remote.ownerId
                    local.inviteCode = remote.inviteCode ?? ""
                    local.inviteExpiresAt = expiresAt
                } else {
                    modelContext.insert(Household(
                        id: remote.id,
                        name: remote.name,
                        ownerId: remote.ownerId,
                        inviteCode: remote.inviteCode ?? "",
                        inviteExpiresAt: expiresAt
                    ))
                }
            }
            for remote in members {
                let role = MemberRole(rawValue: remote.role) ?? .member
                let id = remote.id
                if let local = try modelContext.fetch(
                    FetchDescriptor<HouseholdMember>(predicate: #Predicate { $0.id == id })
                ).first {
                    local.displayName = remote.displayName
                    local.role = role
                } else {
                    modelContext.insert(HouseholdMember(
                        id: remote.id,
                        householdId: remote.householdId,
                        userId: remote.userId,
                        displayName: remote.displayName,
                        role: role
                    ))
                }
            }
            try modelContext.save()
        } catch {
            modelContext.rollback()
            CrashReportingService.capture(error, context: ["operation": "save_household"])
            throw error
        }
    }

    private func loadLocalHousehold() {
        guard let modelContext else { return }
        // Only the user's own households are ever stored.
        let household = try? modelContext.fetch(FetchDescriptor<Household>()).first
        currentHousehold = household
        guard let household else {
            members = []
            inviteCode = nil
            return
        }
        let householdId = household.id
        members = (try? modelContext.fetch(
            FetchDescriptor<HouseholdMember>(predicate: #Predicate { $0.householdId == householdId })
        )) ?? []
        inviteCode = household.inviteCode.isEmpty || household.isInviteExpired ? nil : household.inviteCode
    }

    /// Account deletion has emptied the store.
    func forgetHousehold() {
        currentHousehold = nil
        members = []
        inviteCode = nil
        errorMessage = nil
    }

    // MARK: - Computed Properties

    /// Whether the signed-in user owns the household. Decides who sees the owner's
    /// controls; the server enforces it.
    var isOwner: Bool {
        guard let household = currentHousehold, let userId = profile.currentUserId else { return false }
        return household.ownerId == userId
    }

    var hasHousehold: Bool {
        currentHousehold != nil
    }

    var memberCount: Int {
        members.count
    }

    // MARK: - Helpers

    /// Runs one request for the signed-in user. Every failure ends up in `errorMessage`,
    /// and is thrown so the screen stays open.
    private func perform(
        refreshingAfter: Bool = true,
        _ operation: (UUID) async throws -> Void
    ) async throws {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            guard let account = signedInAccount() else { throw HouseholdError.notAuthenticated }
            let userId = try await profile.userId(for: account)
            try await operation(userId)
            if refreshingAfter {
                try await refresh(userId: userId)
            }
            householdDidChange()
        } catch {
            let problem = HouseholdError(error)
            errorMessage = problem.localizedDescription
            throw problem
        }
    }

    func clearError() {
        errorMessage = nil
    }
}
