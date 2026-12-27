import Foundation
import os.log
import Supabase
import SwiftData

/// The user's own row in `public.users`.
struct RemoteProfile: Decodable, Equatable, Sendable {
    let id: UUID
    let displayName: String?
    let subscriptionTier: String?
    let digestEnabled: Bool?
    let timezone: String?

    enum CodingKeys: String, CodingKey {
        case id
        case displayName = "display_name"
        case subscriptionTier = "subscription_tier"
        case digestEnabled = "digest_enabled"
        case timezone
    }
}

/// Columns to change. Nil leaves a column as it is, because it is not sent.
struct ProfileUpdate: Codable, Equatable, Sendable {
    var displayName: String?
    var digestEnabled: Bool?
    var timezone: String?

    enum CodingKeys: String, CodingKey {
        case displayName = "display_name"
        case digestEnabled = "digest_enabled"
        case timezone
    }

    var isEmpty: Bool {
        self == ProfileUpdate()
    }
}

protocol ProfileBackend: Sendable {
    /// Nil when the account has no profile row.
    func fetch(authId: UUID) async throws -> RemoteProfile?
    func update(_ update: ProfileUpdate, authId: UUID) async throws
}

struct SupabaseProfileBackend: ProfileBackend {
    private let supabase: SupabaseClient

    init(supabase: SupabaseClient = SupabaseClientProvider.shared) {
        self.supabase = supabase
    }

    func fetch(authId: UUID) async throws -> RemoteProfile? {
        do {
            let rows: [RemoteProfile] = try await supabase
                .from("users")
                .select("id, display_name, subscription_tier, digest_enabled, timezone")
                .eq("auth_id", value: authId.uuidString.lowercased())
                .execute()
                .value
            return rows.first
        } catch {
            throw ServerErrors.rejection(from: error) ?? error
        }
    }

    func update(_ update: ProfileUpdate, authId: UUID) async throws {
        do {
            try await supabase
                .from("users")
                .update(update)
                .eq("auth_id", value: authId.uuidString.lowercased())
                .execute()
        } catch {
            throw ServerErrors.rejection(from: error) ?? error
        }
    }
}

/// Knows the user's `public.users.id`, which every table and audio path refers to and
/// which is not the auth uid, and writes the settings the server keeps for them.
///
/// The id is remembered, so who wrote which note is known offline. Changes are stored
/// until the server has them.
@MainActor
@Observable
final class ProfileService {
    static let shared = ProfileService()

    private struct KnownUser: Codable {
        let authId: UUID
        let userId: UUID
    }

    private enum Keys {
        static let knownUser = "loci_current_user"
        static let digestEnabled = "loci_digest_enabled"
        static func pending(_ authId: UUID) -> String { "loci_pending_profile_\(authId.uuidString)" }
    }

    /// The last user signed in on this phone. Kept after signing out, when the notes on
    /// the phone are still theirs.
    private(set) var currentUserId: UUID?
    /// The auth uid of whoever is signed in now.
    @ObservationIgnored var signedInAccount: () -> UUID? = { nil }
    /// Nil when nobody is signed in, or their id has never been fetched.
    var signedInUserId: UUID? {
        signedInAccount().flatMap(knownUserId(for:))
    }
    private(set) var isDigestEnabled: Bool

    private let backend: any ProfileBackend
    private let defaults: UserDefaults
    private let currentTimezone: () -> String
    private let logger = Logger(subsystem: "app.lociate.ios", category: "Profile")
    @ObservationIgnored private var modelContext: ModelContext?

    init(
        backend: (any ProfileBackend)? = nil,
        defaults: UserDefaults = .standard,
        currentTimezone: @escaping () -> String = { TimeZone.current.identifier }
    ) {
        self.backend = backend ?? SupabaseProfileBackend()
        self.defaults = defaults
        self.currentTimezone = currentTimezone
        isDigestEnabled = defaults.object(forKey: Keys.digestEnabled) as? Bool ?? true
        currentUserId = Self.knownUser(in: defaults)?.userId
    }

    func attach(_ modelContext: ModelContext) {
        self.modelContext = modelContext
    }

    // MARK: - User id

    /// The id for this account if it has been fetched before.
    func knownUserId(for authId: UUID) -> UUID? {
        Self.knownUser(in: defaults).flatMap { $0.authId == authId ? $0.userId : nil }
    }

    /// The id for this account, fetched if necessary.
    func userId(for authId: UUID) async throws -> UUID {
        if let known = knownUserId(for: authId) { return known }
        return try await refresh(authId: authId).id
    }

    private static func knownUser(in defaults: UserDefaults) -> KnownUser? {
        defaults.data(forKey: Keys.knownUser).flatMap { try? JSONDecoder().decode(KnownUser.self, from: $0) }
    }

    // MARK: - Refresh

    /// Sends waiting changes, then takes over what the server has.
    @discardableResult
    func refresh(authId: UUID) async throws -> RemoteProfile {
        try await sendPending(authId: authId)
        guard let profile = try await backend.fetch(authId: authId) else {
            throw SyncRejection(code: "profile_not_found")
        }
        remember(profile, authId: authId)

        let timezone = currentTimezone()
        if profile.timezone != timezone {
            // The weekly summary goes out on Sunday morning, wherever the user is.
            try await backend.update(ProfileUpdate(timezone: timezone), authId: authId)
        }
        return profile
    }

    private func remember(_ profile: RemoteProfile, authId: UUID) {
        if let data = try? JSONEncoder().encode(KnownUser(authId: authId, userId: profile.id)) {
            defaults.set(data, forKey: Keys.knownUser)
        }
        currentUserId = profile.id
        claimNotes(for: authId)

        // Something changed while this was loading wins; it is sent next time.
        let pending = pendingUpdate(for: authId)
        if pending.digestEnabled == nil, let isEnabled = profile.digestEnabled {
            storeDigestEnabled(isEnabled)
        }

        let owner: UUID? = authId
        guard let modelContext,
              let local = try? modelContext.fetch(
                  FetchDescriptor<UserProfile>(predicate: #Predicate { $0.authId == owner })
              ).first else { return }
        if local.id != profile.id {
            local.id = profile.id
        }
        if pending.displayName == nil, let name = profile.displayName, !name.isEmpty, name != local.displayName {
            local.displayName = name
        }
        if let tier = profile.subscriptionTier, tier != local.subscriptionTierRawValue {
            local.subscriptionTierRawValue = tier
        }
        guard modelContext.hasChanges else { return }
        do {
            try modelContext.save()
        } catch {
            modelContext.rollback()
            CrashReportingService.capture(error, context: ["operation": "save_profile"])
        }
    }

    /// Makes notes that belong to nobody the user's: those recorded before signing in, or
    /// before their id was known. Once claimed, a note stays with its author when somebody
    /// else signs in on this phone.
    func claimNotes(for authId: UUID) {
        guard let modelContext, let userId = knownUserId(for: authId) else { return }
        do {
            let unclaimed = try modelContext.fetch(
                FetchDescriptor<Locus>(predicate: #Predicate { $0.ownerUserId == nil })
            )
            guard !unclaimed.isEmpty else { return }
            unclaimed.forEach { $0.ownerUserId = userId }
            try modelContext.save()
        } catch {
            modelContext.rollback()
            CrashReportingService.capture(error, context: ["operation": "claim_notes"])
        }
    }

    // MARK: - Changes

    /// The name family members see. The server copies it to memberships and notes.
    func setDisplayName(_ name: String, authId: UUID) async {
        let name = InputSanitizer.sanitizeDisplayName(name)
        guard !name.isEmpty else { return }
        await change(authId: authId) { $0.displayName = name }
    }

    func setDigestEnabled(_ isEnabled: Bool, authId: UUID) async {
        storeDigestEnabled(isEnabled)
        await change(authId: authId) { $0.digestEnabled = isEnabled }
    }

    private func storeDigestEnabled(_ isEnabled: Bool) {
        isDigestEnabled = isEnabled
        defaults.set(isEnabled, forKey: Keys.digestEnabled)
    }

    private func change(authId: UUID, _ edit: (inout ProfileUpdate) -> Void) async {
        var pending = pendingUpdate(for: authId)
        edit(&pending)
        storePending(pending, for: authId)
        do {
            try await sendPending(authId: authId)
        } catch {
            // Stays stored; the next refresh sends it.
            logger.error("Profile update failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func hasPendingChanges(for authId: UUID) -> Bool {
        !pendingUpdate(for: authId).isEmpty
    }

    private func pendingUpdate(for authId: UUID) -> ProfileUpdate {
        defaults.data(forKey: Keys.pending(authId))
            .flatMap { try? JSONDecoder().decode(ProfileUpdate.self, from: $0) } ?? ProfileUpdate()
    }

    private func storePending(_ update: ProfileUpdate, for authId: UUID) {
        if update.isEmpty {
            defaults.removeObject(forKey: Keys.pending(authId))
        } else if let data = try? JSONEncoder().encode(update) {
            defaults.set(data, forKey: Keys.pending(authId))
        }
    }

    private func sendPending(authId: UUID) async throws {
        let sent = pendingUpdate(for: authId)
        guard !sent.isEmpty else { return }
        do {
            try await backend.update(sent, authId: authId)
        } catch let rejection as SyncRejection where rejection.kind == .invalid {
            // It will never be accepted, so it must not block the rest.
            CrashReportingService.capture(rejection, context: ["operation": "update_profile"])
        }

        // Keep only what changed while the request was running.
        var left = pendingUpdate(for: authId)
        if left.displayName == sent.displayName { left.displayName = nil }
        if left.digestEnabled == sent.digestEnabled { left.digestEnabled = nil }
        storePending(left, for: authId)
    }

    // MARK: - Account deletion

    func forgetEverything(authId: UUID?) {
        defaults.removeObject(forKey: Keys.knownUser)
        defaults.removeObject(forKey: Keys.digestEnabled)
        if let authId {
            defaults.removeObject(forKey: Keys.pending(authId))
        }
        currentUserId = nil
        isDigestEnabled = true
    }
}
