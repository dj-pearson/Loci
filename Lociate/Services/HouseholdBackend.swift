import Foundation
import Supabase

struct RemoteHousehold: Decodable, Equatable, Sendable {
    let id: UUID
    let name: String
    let ownerId: UUID
    let inviteCode: String?
    let inviteExpiresAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case ownerId = "owner_id"
        case inviteCode = "invite_code"
        case inviteExpiresAt = "invite_expires_at"
    }
}

struct RemoteMember: Decodable, Equatable, Sendable {
    let id: UUID
    let householdId: UUID
    let userId: UUID
    let displayName: String
    let role: String

    enum CodingKeys: String, CodingKey {
        case id
        case householdId = "household_id"
        case userId = "user_id"
        case displayName = "display_name"
        case role
    }
}

struct HouseholdInvite: Decodable, Equatable, Sendable {
    let code: String
    let expiresAt: String
}

/// The household requests. A protocol so the rules around them can be tested.
///
/// Requests throw `SyncRejection` when the server answered no, and anything else when
/// there was no answer.
protocol HouseholdBackend: Sendable {
    func create(name: String) async throws -> RemoteHousehold
    func join(code: String) async throws
    func leave(householdId: UUID, userId: UUID) async throws
    func delete(householdId: UUID) async throws
    func remove(memberId: UUID, householdId: UUID) async throws
    func generateInvite(householdId: UUID) async throws -> HouseholdInvite
    /// Every household the caller can see, and everyone in them.
    func fetch() async throws -> (households: [RemoteHousehold], members: [RemoteMember])
}

struct SupabaseHouseholdBackend: HouseholdBackend {
    private let supabase: SupabaseClient

    init(supabase: SupabaseClient = SupabaseClientProvider.shared) {
        self.supabase = supabase
    }

    private struct CodeRequest: Encodable {
        let code: String
    }

    private struct HouseholdRequest: Encodable {
        let householdId: String
    }

    private struct DeletedRow: Decodable {
        let id: UUID
    }

    func create(name: String) async throws -> RemoteHousehold {
        try await request {
            try await supabase
                .rpc("create_household", params: ["p_name": name])
                .execute()
                .value
        }
    }

    func join(code: String) async throws {
        try await request {
            try await supabase.functions.invoke(
                "api/household/invite/accept",
                options: .init(body: CodeRequest(code: code))
            )
        }
    }

    func leave(householdId: UUID, userId: UUID) async throws {
        try await request {
            _ = try await supabase
                .from("household_members")
                .delete()
                .eq("household_id", value: householdId.uuidString.lowercased())
                .eq("user_id", value: userId.uuidString.lowercased())
                .execute()
        }
    }

    func delete(householdId: UUID) async throws {
        let deleted: [DeletedRow] = try await request {
            try await supabase
                .from("households")
                .delete()
                .eq("id", value: householdId.uuidString.lowercased())
                .select("id")
                .execute()
                .value
        }
        // Deleting a row one may not delete is not an error to the database.
        guard !deleted.isEmpty else { throw SyncRejection(code: "not_owner") }
    }

    func remove(memberId: UUID, householdId: UUID) async throws {
        try await request {
            _ = try await supabase
                .from("household_members")
                .delete()
                .eq("id", value: memberId.uuidString.lowercased())
                .eq("household_id", value: householdId.uuidString.lowercased())
                .execute()
        }
    }

    func generateInvite(householdId: UUID) async throws -> HouseholdInvite {
        try await request {
            try await supabase.functions.invoke(
                "api/household/invite/generate",
                options: .init(body: HouseholdRequest(householdId: householdId.uuidString.lowercased()))
            )
        }
    }

    func fetch() async throws -> (households: [RemoteHousehold], members: [RemoteMember]) {
        try await request {
            let members: [RemoteMember] = try await supabase
                .from("household_members")
                .select("id, household_id, user_id, display_name, role")
                .execute()
                .value
            guard !members.isEmpty else { return ([], []) }
            let households: [RemoteHousehold] = try await supabase
                .from("households")
                .select("id, name, owner_id, invite_code, invite_expires_at")
                .order("created_at", ascending: true)
                .execute()
                .value
            return (households, members)
        }
    }

    private func request<T>(_ operation: () async throws -> T) async throws -> T {
        do {
            return try await operation()
        } catch {
            throw ServerErrors.rejection(from: error) ?? error
        }
    }
}
