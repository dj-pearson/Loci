import Foundation
import Supabase

/// Finds the signed-in user's `public.users.id`, which is what every table and audio path
/// refers to. It is not the auth uid.
enum CurrentUserLookup {
    private struct Row: Decodable {
        let id: UUID
    }

    /// Nil when signed out, offline, or when the profile row does not exist.
    static func userId(using supabase: SupabaseClient) async -> UUID? {
        guard let session = try? await supabase.auth.session else { return nil }
        let rows: [Row]? = try? await supabase
            .from("users")
            .select("id")
            .eq("auth_id", value: session.user.id.uuidString.lowercased())
            .execute()
            .value
        return rows?.first?.id
    }
}
