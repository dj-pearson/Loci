import Foundation

/// A recording that has no note yet. Written when recording starts and removed when the
/// note is saved or the recording is discarded, so one left over at launch means the app
/// ended in between.
struct RecordingDraft: Codable, Equatable, Sendable, Identifiable {
    var fileName: String
    var startedAt: Date
    /// Nil until there is a fix good enough to pin a note to.
    var latitude: Double?
    var longitude: Double?

    var id: String { fileName }
}

struct RecordingDraftStore {
    private static let key = "loci_recording_drafts"

    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var all: [RecordingDraft] {
        guard let data = defaults.data(forKey: Self.key) else { return [] }
        return (try? JSONDecoder().decode([RecordingDraft].self, from: data)) ?? []
    }

    /// Adds a draft, or replaces the one for the same file.
    func save(_ draft: RecordingDraft) {
        write(all.filter { $0.fileName != draft.fileName } + [draft])
    }

    func remove(fileName: String) {
        write(all.filter { $0.fileName != fileName })
    }

    func removeAll() {
        write([])
    }

    private func write(_ drafts: [RecordingDraft]) {
        guard !drafts.isEmpty, let data = try? JSONEncoder().encode(drafts) else {
            defaults.removeObject(forKey: Self.key)
            return
        }
        defaults.set(data, forKey: Self.key)
    }
}

/// What happened to the recordings an earlier launch left behind.
enum RecordingRecovery {
    struct Findings: Equatable {
        var recoverable: [RecordingDraft] = []
        /// Cut off so abruptly that the file was never finished and cannot be played.
        var lostCount = 0
    }

    enum Playability {
        case playable
        case damaged
        /// Encrypted, and the key cannot be read right now.
        case unknown
    }

    /// Call before anything is recorded in this launch: a live recording has a draft too.
    static func inspect(
        _ store: RecordingDraftStore,
        in directory: URL = .documentsDirectory,
        playability: (URL) -> Playability
    ) -> Findings {
        var findings = Findings()
        for draft in store.all {
            let url = directory.appendingPathComponent(draft.fileName)
            guard FileManager.default.fileExists(atPath: url.path) else {
                store.remove(fileName: draft.fileName)
                continue
            }
            switch playability(url) {
            case .playable:
                findings.recoverable.append(draft)
            case .damaged:
                try? FileManager.default.removeItem(at: url)
                store.remove(fileName: draft.fileName)
                findings.lostCount += 1
            case .unknown:
                break
            }
        }
        return findings
    }
}
