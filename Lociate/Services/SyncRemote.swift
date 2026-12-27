import Foundation
import Supabase

/// The requests sync makes. A protocol so its rules can be tested without a server.
///
/// Requests throw `SyncRejection` when the server answered no, and anything else when
/// there was no answer.
protocol SyncRemote: Sendable {
    /// Saves a note and returns the row as it now stands. When someone else's newer edit
    /// won, that is their version.
    func push(_ note: LocusUploadPayload) async throws -> LocusRemotePayload

    /// Notes changed at or after `since`, oldest change first.
    func notes(of userId: UUID, since: Date?, offset: Int, limit: Int) async throws -> [LocusRemotePayload]
    func sharedNotes(in householdId: UUID, since: Date?, offset: Int, limit: Int) async throws -> [LocusRemotePayload]
    /// Ids of every note shared with the household, in order, after `last`.
    func sharedNoteIds(in householdId: UUID, after last: UUID?, limit: Int) async throws -> [UUID]
    /// Tells the household that a note was shared. The server sends it once.
    func announceShare(of noteId: UUID) async throws

    func uploadAudio(_ data: Data, to path: String) async throws
    func downloadAudio(from path: String) async throws -> Data
    func removeAudio(at paths: [String]) async throws
}

struct SupabaseSyncRemote: SyncRemote {
    private let supabase: SupabaseClient

    init(supabase: SupabaseClient = SupabaseClientProvider.shared) {
        self.supabase = supabase
    }

    // MARK: - Notes

    func push(_ note: LocusUploadPayload) async throws -> LocusRemotePayload {
        try await request {
            try await supabase
                .from("loci")
                .upsert(note, onConflict: "id")
                .select()
                .single()
                .execute()
                .value
        }
    }

    func notes(of userId: UUID, since: Date?, offset: Int, limit: Int) async throws -> [LocusRemotePayload] {
        try await request {
            var query = supabase.from("loci").select().eq("user_id", value: userId.uuidString.lowercased())
            if let since {
                query = query.gte("updated_at", value: ServerTimestamp.string(from: since))
            }
            return try await query
                .order("updated_at", ascending: true)
                .order("id", ascending: true)
                .range(from: offset, to: offset + limit - 1)
                .execute()
                .value
        }
    }

    func sharedNotes(
        in householdId: UUID,
        since: Date?,
        offset: Int,
        limit: Int
    ) async throws -> [LocusRemotePayload] {
        try await request {
            var query = supabase
                .from("loci")
                .select()
                .eq("household_id", value: householdId.uuidString.lowercased())
                .is("is_shared", value: true)
            if let since {
                query = query.gte("updated_at", value: ServerTimestamp.string(from: since))
            }
            return try await query
                .order("updated_at", ascending: true)
                .order("id", ascending: true)
                .range(from: offset, to: offset + limit - 1)
                .execute()
                .value
        }
    }

    private struct NoteId: Decodable {
        let id: UUID
    }

    func sharedNoteIds(in householdId: UUID, after last: UUID?, limit: Int) async throws -> [UUID] {
        let rows: [NoteId] = try await request {
            var query = supabase
                .from("loci")
                .select("id")
                .eq("household_id", value: householdId.uuidString.lowercased())
                .is("is_shared", value: true)
            if let last {
                query = query.gt("id", value: last.uuidString.lowercased())
            }
            return try await query.order("id", ascending: true).limit(limit).execute().value
        }
        return rows.map(\.id)
    }

    private struct ShareNotice: Encodable {
        let locusId: String
    }

    func announceShare(of noteId: UUID) async throws {
        try await request {
            try await supabase.functions.invoke(
                "api/household/notify-share",
                options: .init(body: ShareNotice(locusId: noteId.uuidString.lowercased()))
            )
        }
    }

    // MARK: - Audio

    func uploadAudio(_ data: Data, to path: String) async throws {
        try await request {
            _ = try await supabase.storage.from("loci-audio").upload(
                path,
                data: data,
                options: FileOptions(contentType: "audio/mp4", upsert: true)
            )
        }
    }

    func downloadAudio(from path: String) async throws -> Data {
        try await request {
            // The path stays the same when a recording is replaced, so a cached copy
            // could be the old one.
            try await supabase.storage.from("loci-audio").download(path: path, cacheNonce: UUID().uuidString)
        }
    }

    func removeAudio(at paths: [String]) async throws {
        try await request {
            _ = try await supabase.storage.from("loci-audio").remove(paths: paths)
        }
    }

    // MARK: - Requests

    /// Retries lost connections, and turns every SDK's way of saying no into one error.
    private func request<T>(_ operation: () async throws -> T) async throws -> T {
        do {
            return try await RetryHelper.withRetry(
                shouldRetry: RetryHelper.isTransientError,
                operation: operation
            )
        } catch {
            throw ServerErrors.rejection(from: error) ?? error
        }
    }
}

/// Reads the errors the three server APIs return.
enum ServerErrors {
    private struct EdgeError: Decodable {
        let error: String
        let message: String?
    }

    /// Nil when the server gave no answer.
    static func rejection(from error: any Error) -> SyncRejection? {
        switch error {
        case let error as SyncRejection:
            return error
        case let error as PostgrestError:
            return SyncRejection(code: error.code, hint: error.hint, message: error.message)
        case let error as StorageError:
            return SyncRejection(code: error.error ?? error.statusCode, message: error.message)
        case FunctionsError.httpError(let status, let data):
            let body = try? JSONDecoder().decode(EdgeError.self, from: data)
            return SyncRejection(code: body?.error ?? String(status), message: body?.message ?? "")
        default:
            return nil
        }
    }
}
