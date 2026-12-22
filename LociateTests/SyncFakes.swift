import Foundation
import SwiftData
import XCTest

@testable import Lociate

/// A server in memory that follows docs/API_CONTRACT.md where sync depends on it.
@MainActor
final class FakeSyncServer: SyncRemote {
    /// `public.users.id` of the caller.
    let me: UUID
    /// The caller's households. Decides which shared notes they can see.
    var households: [UUID] = []
    var rows: [UUID: LocusRemotePayload] = [:]
    var audio: [String: Data] = [:]

    var isOffline = false
    /// Thrown for the next pushes, one each.
    var pushErrors: [SyncRejection] = []
    /// Runs while a push is on its way.
    var duringPush: (() async throws -> Void)?
    /// Runs before each page of notes is returned.
    var duringPage: (() async -> Void)?

    private(set) var requestCount = 0
    private(set) var pushCount = 0
    private(set) var pageCount = 0
    private(set) var audioUploads: [String] = []
    private(set) var audioDownloads: [String] = []
    private(set) var removedAudio: [String] = []
    private(set) var announced: [UUID] = []

    private var clock = Date(timeIntervalSince1970: 1_700_000_000)

    init(me: UUID) {
        self.me = me
    }

    private func request() throws {
        requestCount += 1
        if isOffline { throw URLError(.notConnectedToInternet) }
    }

    private func tick() -> String {
        clock.addTimeInterval(1)
        return ServerTimestamp.string(from: clock)
    }

    /// Puts a note on the server, as if another device had sent it.
    @discardableResult
    func add(
        id: UUID = UUID(),
        owner: UUID? = nil,
        household: UUID? = nil,
        text: String = "note",
        latitude: Double? = 1,
        audioPath: String? = nil,
        isArchived: Bool = false,
        deletedAt: String? = nil
    ) -> UUID {
        rows[id] = LocusRemotePayload(
            id: id,
            userId: owner ?? me,
            householdId: household,
            latitude: latitude,
            longitude: 2,
            locationName: nil,
            audioURL: audioPath,
            transcription: text,
            category: "general",
            isShared: household != nil,
            createdByName: "Ann",
            isArchived: isArchived,
            createdAt: "2026-01-02T03:04:05Z",
            updatedAt: tick(),
            deletedAt: deletedAt
        )
        return id
    }

    func push(_ note: LocusUploadPayload) async throws -> LocusRemotePayload {
        try request()
        pushCount += 1
        try await duringPush?()
        if !pushErrors.isEmpty { throw pushErrors.removeFirst() }
        return try accept(note)
    }

    private func accept(_ note: LocusUploadPayload) throws -> LocusRemotePayload {
        let id = try XCTUnwrap(UUID(uuidString: note.id))
        // "SRID=4326;POINT(lon lat)"
        let numbers = note.location.split(whereSeparator: { "( )".contains($0) }).suffix(2).compactMap { Double($0) }
        let row = LocusRemotePayload(
            id: id,
            userId: try XCTUnwrap(UUID(uuidString: note.userId)),
            householdId: note.householdId.flatMap(UUID.init(uuidString:)),
            latitude: numbers.last,
            longitude: numbers.first,
            locationName: note.locationName,
            audioURL: note.audioURL,
            transcription: note.transcription,
            category: note.category,
            isShared: note.isShared,
            createdByName: "Me",
            isArchived: note.isArchived,
            createdAt: note.createdAt,
            updatedAt: tick(),
            deletedAt: rows[id]?.deletedAt ?? note.deletedAt
        )
        rows[id] = row
        return row
    }

    private func page(
        _ matching: (LocusRemotePayload) -> Bool, since: Date?, offset: Int, limit: Int
    ) async throws -> [LocusRemotePayload] {
        try request()
        pageCount += 1
        await duringPage?()
        return Array(select(matching, since: since).dropFirst(offset).prefix(limit))
    }

    private func select(_ matching: (LocusRemotePayload) -> Bool, since: Date?) -> [LocusRemotePayload] {
        let sinceText = since.map(ServerTimestamp.string(from:)) ?? ""
        return rows.values
            .filter { matching($0) && $0.updatedAt >= sinceText }
            .sorted { ($0.updatedAt, $0.id.uuidString) < ($1.updatedAt, $1.id.uuidString) }
    }

    func notes(of userId: UUID, since: Date?, offset: Int, limit: Int) async throws -> [LocusRemotePayload] {
        try await page({ $0.userId == userId }, since: since, offset: offset, limit: limit)
    }

    func sharedNotes(in householdId: UUID, since: Date?, offset: Int, limit: Int) async throws -> [LocusRemotePayload] {
        guard households.contains(householdId) else { return [] }
        return try await page(
            { $0.householdId == householdId && $0.isShared }, since: since, offset: offset, limit: limit
        )
    }

    func sharedNoteIds(in householdId: UUID, after last: UUID?, limit: Int) async throws -> [UUID] {
        try request()
        guard households.contains(householdId) else { return [] }
        return Array(sharedIds(in: householdId, after: last?.uuidString ?? "").prefix(limit))
    }

    private func sharedIds(in householdId: UUID, after last: String) -> [UUID] {
        rows.values
            .filter { $0.householdId == householdId && $0.isShared && $0.id.uuidString > last }
            .map(\.id)
            .sorted { $0.uuidString < $1.uuidString }
    }

    func announceShare(of noteId: UUID) async throws {
        try request()
        announced.append(noteId)
    }

    func uploadAudio(_ data: Data, to path: String) async throws {
        try request()
        audioUploads.append(path)
        audio[path] = data
    }

    func downloadAudio(from path: String) async throws -> Data {
        try request()
        audioDownloads.append(path)
        guard let data = audio[path] else { throw SyncRejection(code: "not_found") }
        return data
    }

    func removeAudio(at paths: [String]) async throws {
        try request()
        removedAudio += paths
        paths.forEach { audio[$0] = nil }
    }
}

@MainActor
final class FakeProfileBackend: ProfileBackend {
    var profile: RemoteProfile?
    var error: Error?
    private(set) var updates: [ProfileUpdate] = []

    func fetch(authId: UUID) async throws -> RemoteProfile? {
        if let error { throw error }
        return profile
    }

    func update(_ update: ProfileUpdate, authId: UUID) async throws {
        if let error { throw error }
        updates.append(update)
    }
}

@MainActor
final class FakeHouseholdBackend: HouseholdBackend {
    var households: [RemoteHousehold] = []
    var members: [RemoteMember] = []
    var error: Error?
    var invite = HouseholdInvite(code: "ABC234", expiresAt: "2030-01-02T03:04:05.123456+00:00")
    /// The household `join` puts the caller in.
    var joinable: (RemoteHousehold, [RemoteMember])?
    var me: UUID

    init(me: UUID) {
        self.me = me
    }

    /// Adds a household with the caller and, if someone else owns it, its owner.
    @discardableResult
    func add(named name: String = "Smith", ownedBy owner: UUID? = nil) -> UUID {
        let id = UUID()
        let owner = owner ?? me
        households.append(RemoteHousehold(
            id: id, name: name, ownerId: owner, inviteCode: nil, inviteExpiresAt: nil
        ))
        for user in Set([owner, me]) {
            members.append(RemoteMember(
                id: UUID(), householdId: id, userId: user,
                displayName: user == me ? "Me" : "Ann", role: user == owner ? "owner" : "member"
            ))
        }
        return id
    }

    func create(name: String) async throws -> RemoteHousehold {
        if let error { throw error }
        add(named: name)
        return households[households.count - 1]
    }

    func join(code: String) async throws {
        if let error { throw error }
        guard let joinable else { throw SyncRejection(code: "invalid_code") }
        households.append(joinable.0)
        members += joinable.1
    }

    func leave(householdId: UUID, userId: UUID) async throws {
        if let error { throw error }
        drop(householdId)
    }

    private func drop(_ householdId: UUID) {
        households.removeAll { $0.id == householdId }
        members.removeAll { $0.householdId == householdId }
    }

    func delete(householdId: UUID) async throws {
        try await leave(householdId: householdId, userId: me)
    }

    func remove(memberId: UUID, householdId: UUID) async throws {
        if let error { throw error }
        members.removeAll { $0.id == memberId }
    }

    func generateInvite(householdId: UUID) async throws -> HouseholdInvite {
        if let error { throw error }
        return invite
    }

    func fetch() async throws -> (households: [RemoteHousehold], members: [RemoteMember]) {
        if let error { throw error }
        return (households, members)
    }
}
