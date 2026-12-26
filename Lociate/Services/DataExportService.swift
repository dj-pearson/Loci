import Foundation

/// Packs the user's notes and playable copies of their recordings into one zip file.
///
/// Works on plain values, so it can run away from the main actor and the store. What it
/// writes is not encrypted, so `deleteExports` has to follow once it has been shared.
struct DataExportService: Sendable {
    /// Kept as is in `loci.json`.
    struct Note: Encodable, Equatable, Sendable {
        enum Audio: String, Encodable, Sendable {
            case included
            /// The recording is not on this phone, only on the server.
            case notDownloaded
            case missing
            case unreadable
        }

        let id: UUID
        let latitude: Double
        let longitude: Double
        let locationName: String?
        let transcription: String
        let category: String
        let isShared: Bool
        let isArchived: Bool
        let createdByName: String?
        let householdId: UUID?
        let createdAt: Date
        let updatedAt: Date
        /// Where the recording is inside the zip, once it is there.
        var audioFile: String?
        var audio: Audio = .missing
    }

    struct Profile: Encodable, Sendable {
        let displayName: String
        let subscriptionTier: String
    }

    /// A note and where its recording is kept.
    struct Source: Sendable {
        let note: Note
        let recording: String
        let isOnServer: Bool
    }

    struct Export: Identifiable, Sendable {
        let archive: URL
        /// Notes whose recording could not be included, by name.
        let withoutRecording: [String]

        var id: URL { archive }
    }

    enum ExportError: LocalizedError {
        case noArchive

        var errorDescription: String? {
            String(localized: "Your data could not be exported. Check that your iPhone has free space, then try again.")
        }
    }

    static let folderPrefix = "loci-export-"

    var documentsDirectory: URL = .documentsDirectory
    var temporaryDirectory: URL = FileManager.default.temporaryDirectory

    // MARK: - Export

    /// - Throws: When there is no complete archive to share. A recording that cannot be
    ///   read is not a reason: it is listed in the result and in `loci.json`.
    func export(_ sources: [Source], profile: Profile?) async throws -> Export {
        let workFolder = temporaryDirectory
            .appendingPathComponent(Self.folderPrefix + UUID().uuidString, isDirectory: true)
        let contents = workFolder.appendingPathComponent(
            "Lociate Export \(Self.fileDate(Date(), includingTime: false))", isDirectory: true
        )
        do {
            let notes = try stage(sources, profile: profile, in: contents)
            let archive = try Self.zip(contents)
            // The zip is all that is needed from here on.
            try FileManager.default.removeItem(at: contents)
            return Export(archive: archive, withoutRecording: notes.filter { $0.audio != .included }.map(Self.name(of:)))
        } catch {
            try? FileManager.default.removeItem(at: workFolder)
            throw error
        }
    }

    /// Removes everything exports have left in the temporary directory.
    func deleteExports() {
        let items = (try? FileManager.default.contentsOfDirectory(
            at: temporaryDirectory, includingPropertiesForKeys: nil
        )) ?? []
        for item in items where item.lastPathComponent.hasPrefix(Self.folderPrefix) {
            try? FileManager.default.removeItem(at: item)
        }
    }

    // MARK: - Contents

    /// Writes what goes into the zip, and returns the notes as written.
    func stage(_ sources: [Source], profile: Profile?, in folder: URL) throws -> [Note] {
        let audioFolder = folder.appendingPathComponent("audio", isDirectory: true)
        try FileManager.default.createDirectory(at: audioFolder, withIntermediateDirectories: true)

        var takenNames: Set<String> = []
        var notes: [Note] = []
        for source in sources {
            try Task.checkCancellation()
            var note = source.note
            let recording = documentsDirectory.appendingPathComponent(source.recording)
            if source.recording.isEmpty || !FileManager.default.fileExists(atPath: recording.path) {
                note.audio = source.isOnServer ? .notDownloaded : .missing
            } else if let audio = try? Self.playableAudio(at: recording) {
                let name = Self.fileName(for: note, avoiding: &takenNames)
                // Out of space is worth stopping for, unlike one bad recording.
                try write(audio, to: audioFolder.appendingPathComponent(name))
                note.audio = .included
                note.audioFile = "audio/" + name
            } else {
                note.audio = .unreadable
            }
            notes.append(note)
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        try write(encoder.encode(notes), to: folder.appendingPathComponent("loci.json"))
        if let profile {
            try write(encoder.encode(profile), to: folder.appendingPathComponent("profile.json"))
        }
        return notes
    }

    private func write(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .completeFileProtection)
    }

    private static func playableAudio(at url: URL) throws -> Data {
        let data = try Data(contentsOf: url)
        // Recordings from before encryption, or whose encryption failed, are plain already.
        return AudioEncryptionService.isFileEncrypted(at: url)
            ? try AudioEncryptionService.decrypt(data: data)
            : data
    }

    // MARK: - Names

    /// "2026-12-22 14.05 Home.m4a"
    private static func fileName(for note: Note, avoiding taken: inout Set<String>) -> String {
        let base = [fileDate(note.createdAt, includingTime: true), place(of: note)]
            .compactMap { $0 }
            .joined(separator: " ")
        var name = base
        var number = 2
        // Not every file system tells upper and lower case apart.
        while !taken.insert(name.lowercased()).inserted {
            name = "\(base) \(number)"
            number += 1
        }
        return "\(name).\(AppConstants.Audio.fileExtension)"
    }

    private static func place(of note: Note) -> String? {
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters).union(.newlines)
        let cleaned = (note.locationName ?? "")
            .components(separatedBy: forbidden)
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? nil : String(cleaned.prefix(60))
    }

    private static func fileDate(_ date: Date, includingTime: Bool) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = includingTime ? "yyyy-MM-dd HH.mm" : "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    /// How a note is called when telling the user about it.
    private static func name(of note: Note) -> String {
        let date = note.createdAt.formatted(date: .abbreviated, time: .shortened)
        guard let place = note.locationName, !place.isEmpty else { return date }
        return "\(place), \(date)"
    }

    // MARK: - Zip

    /// The system zips a folder when asked for a copy to upload. The copy is gone when the
    /// accessor returns, so it is moved out inside it.
    private static func zip(_ folder: URL) throws -> URL {
        let target = folder.appendingPathExtension("zip")
        var coordinationError: NSError?
        var moveError: Error?
        NSFileCoordinator().coordinate(readingItemAt: folder, options: .forUploading, error: &coordinationError) { zipped in
            do {
                try FileManager.default.moveItem(at: zipped, to: target)
                try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: target.path)
            } catch {
                moveError = error
            }
        }
        if let error = coordinationError ?? moveError { throw error }
        guard FileManager.default.fileExists(atPath: target.path) else { throw ExportError.noArchive }
        return target
    }
}

extension DataExportService.Source {
    init(_ locus: Locus) {
        self.init(
            note: DataExportService.Note(
                id: locus.id,
                latitude: locus.latitude,
                longitude: locus.longitude,
                locationName: locus.locationName,
                transcription: locus.transcription,
                category: locus.categoryRawValue,
                isShared: locus.isShared,
                isArchived: locus.isArchived,
                createdByName: locus.createdByName,
                householdId: locus.householdId,
                createdAt: locus.createdAt,
                updatedAt: locus.updatedAt
            ),
            recording: locus.audioFileURL,
            isOnServer: locus.remoteAudioPath != nil
        )
    }
}
