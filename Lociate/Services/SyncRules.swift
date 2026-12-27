import Foundation

/// Which of the user's own notes may leave this device.
enum SyncScope: Equatable, Sendable {
    /// Signed out.
    case none
    /// Free, not in a household: nothing syncs, but a note the server still holds from a
    /// paid period is deleted there when the user deletes it here.
    case deletions
    /// Free, in someone's Family household: shared notes sync, private ones do not.
    case shared
    /// Premium and Family.
    case everything

    init(isSignedIn: Bool, tier: SubscriptionTier, isInHousehold: Bool) {
        if !isSignedIn {
            self = .none
        } else if tier.limits.hasCloudSync {
            self = .everything
        } else {
            self = isInHousehold ? .shared : .deletions
        }
    }

    /// Whether any notes of this account reach the server. The weekly summary is made
    /// there, so without them it never comes.
    var syncsNotes: Bool {
        self == .shared || self == .everything
    }

    /// Whether private notes exist only on this phone. The store and recordings are kept
    /// out of iCloud and device backups on purpose, so without sync a new or lost iPhone
    /// loses them, and Settings has to say so and offer an export.
    var leavesPrivateNotesOnlyOnThisPhone: Bool {
        self != .everything
    }

    /// - Parameter isOnServer: Whether the server has this note. In a household its edits
    ///   still go up when it is no longer shared, because that is how un-sharing arrives.
    func covers(isShared: Bool, isDeleted: Bool, isOnServer: Bool) -> Bool {
        switch self {
        case .none: false
        case .deletions: isDeleted
        case .shared: isShared || isDeleted || isOnServer
        case .everything: true
        }
    }
}

/// The server understood a request and turned it down.
struct SyncRejection: Error, Equatable, Sendable {
    /// PostgreSQL or PostgREST error code, or the edge route's `error`.
    var code: String?
    var hint: String?
    var message: String = ""

    enum Kind: Equatable {
        /// The free tier's note limit.
        case tierLimit
        /// The note names a household the author is not in.
        case notAMember
        /// The app sent something the schema does not allow.
        case invalid
        case sessionEnded
        case other
    }

    var kind: Kind {
        switch code {
        case "P0001" where hint == "tier_limit": .tierLimit
        case "42501": .notAMember
        case let code? where code.hasPrefix("22") || code.hasPrefix("23"): .invalid
        case "PGRST301", "PGRST302", "PGRST303", "unauthorized", "401": .sessionEnded
        default: .other
        }
    }
}

/// Why the last sync did not finish, in words for Settings.
enum SyncProblem: String, Codable, Equatable, Sendable {
    case offline
    case sessionEnded
    case tierLimit
    /// Bought here, but the server has not heard from the App Store yet.
    case planPending
    case server

    init(_ error: any Error) {
        if let rejection = error as? SyncRejection {
            self = rejection.kind == .sessionEnded ? .sessionEnded : .server
        } else {
            self = AuthFailureClassifier.isConnectivityProblem(error) ? .offline
                : AuthFailureClassifier.isSessionEnded(error) ? .sessionEnded : .server
        }
    }

    var message: String {
        switch self {
        case .offline:
            String(localized: "No connection. Your notes are safe on this iPhone and will sync later.")
        case .sessionEnded:
            String(localized: "Your session has ended. Sign in again to sync.")
        case .tierLimit:
            String(localized: "Some notes didn't sync because your account is at the free limit.")
        case .planPending:
            String(localized: "Your new plan hasn't reached our server yet. Try again in a few minutes.")
        case .server:
            String(localized: "Some notes didn't sync. Try again in a moment.")
        }
    }
}

/// What sync has to remember between passes. It belongs to one account: a different one
/// starts over, because the notes on this phone may since have been removed.
struct SyncState: Codable, Equatable, Sendable {
    var userId: UUID
    /// Largest server `updated_at` seen for the user's own notes, less the overlap.
    var ownCursor: Date?
    /// The same, for each household's shared notes.
    var sharedCursors: [UUID: Date] = [:]
    /// Notes refused at the free limit, with the version that was refused.
    var limitedNotes: [UUID: Date] = [:]
    /// Notes whose recording was replaced on another device.
    var staleAudio: Set<UUID> = []
    /// Storage objects of deleted notes, still to be removed.
    var audioToRemove: Set<String> = []
    /// Shared notes the household has not been told about yet.
    var sharesToAnnounce: Set<UUID> = []
    /// `<note>/<household>` of shares already announced.
    var announcedShares: Set<String> = []

    init(userId: UUID) {
        self.userId = userId
    }

    static func shareKey(note: UUID, household: UUID) -> String {
        "\(note.uuidString)/\(household.uuidString)"
    }
}

struct SyncStateStore: Sendable {
    private static let key = "loci_sync_state"
    private let defaults: UncheckedDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = UncheckedDefaults(value: defaults)
    }

    func load(userId: UUID) -> SyncState {
        guard let data = defaults.value.data(forKey: Self.key),
              let state = try? JSONDecoder().decode(SyncState.self, from: data),
              state.userId == userId else { return SyncState(userId: userId) }
        return state
    }

    func save(_ state: SyncState) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        defaults.value.set(data, forKey: Self.key)
    }

    /// Account deletion.
    ///
    /// - Parameter keepsOthers: Another account's notes stay on this phone. What sync still
    ///   has to do for them stays too, such as removing recordings of deleted notes. The
    ///   notes its household shared are gone, so those have to be downloaded again.
    func forget(userId: UUID?, keepsOthers: Bool) {
        guard keepsOthers, let data = defaults.value.data(forKey: Self.key),
              var state = try? JSONDecoder().decode(SyncState.self, from: data),
              state.userId != userId else {
            reset()
            return
        }
        state.sharedCursors = [:]
        save(state)
    }

    /// Makes the next pass download everything again.
    func reset() {
        defaults.value.removeObject(forKey: Self.key)
    }
}

/// UserDefaults is documented as thread-safe but not marked `Sendable`.
struct UncheckedDefaults: @unchecked Sendable {
    let value: UserDefaults
}

/// Notes whose text was edited here and not yet accepted by the server. Only for these is
/// a lost conflict worth keeping: the old text of a note that was merely archived is not.
struct EditedTranscriptions: Sendable {
    private let defaults: UncheckedDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = UncheckedDefaults(value: defaults)
    }

    private func key(_ id: UUID) -> String {
        "loci_edited_transcription_\(id.uuidString)"
    }

    func contains(_ id: UUID) -> Bool {
        defaults.value.bool(forKey: key(id))
    }

    func insert(_ id: UUID) {
        defaults.value.set(true, forKey: key(id))
    }

    func remove(_ id: UUID) {
        defaults.value.removeObject(forKey: key(id))
    }

    /// Both texts, or nil when the winner already contains the loser.
    static func combine(winner: String, loser: String) -> String? {
        let loser = loser.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !loser.isEmpty, !winner.contains(loser) else { return nil }
        return winner.isEmpty ? loser : winner + "\n\n" + loser
    }
}
