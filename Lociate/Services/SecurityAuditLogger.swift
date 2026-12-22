import CryptoKit
import Foundation
import os.log
import SwiftData

// `SecurityAuditEvent` and the `AuditLogEntry` @Model live in
// Models/AuditLogEntry.swift so the widget extension can build the SwiftData
// schema without linking this logger (US-187).

// MARK: - Security Audit Logger (US-149)

/// Records sign-ins, sign-outs and unlocks for the user to review in Settings.
///
/// Entries stay on the device. They are not analytics events: who signed in, and a
/// digest of their address, is nobody else's business.
@MainActor
@Observable
final class SecurityAuditLogger {
    static let shared = SecurityAuditLogger()

    private let logger = Logger(subsystem: "app.lociate.ios", category: "SecurityAudit")
    private let maxEntries = 1000
    /// Stands where the digest would be, for events that name no account.
    static let noAddress = "anonymous"

    @ObservationIgnored private var modelContext: ModelContext?
    /// Events logged before the store was open.
    @ObservationIgnored private var pending: [AuditLogEntry] = []

    // MARK: - Public API

    /// Connects the store. Called once at launch.
    func attach(modelContext: ModelContext) {
        self.modelContext = modelContext
        let waiting = pending
        pending = []
        for entry in waiting {
            store(entry, in: modelContext)
        }
    }

    /// Log a security audit event with the user's email (hashed for privacy).
    func log(event: SecurityAuditEvent, email: String? = nil) {
        let entry = AuditLogEntry(
            eventType: event,
            emailHash: email.map(Self.digest(ofEmail:)) ?? Self.noAddress
        )
        if let modelContext {
            store(entry, in: modelContext)
        } else {
            pending.append(entry)
        }
        logger.info("Security event: \(event.rawValue, privacy: .public)")
    }

    private func store(_ entry: AuditLogEntry, in context: ModelContext) {
        context.insert(entry)
        // FIFO cleanup: cap at maxEntries
        cleanupOldEntries(context: context)
        do {
            try context.save()
        } catch {
            logger.error("Could not store security event: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Query

    /// Fetch the most recent audit log entries for display in Settings > Security.
    func recentEntries(modelContext: ModelContext, limit: Int = 50) -> [AuditLogEntry] {
        var descriptor = FetchDescriptor<AuditLogEntry>(
            sortBy: [SortDescriptor(\.timestamp, order: .reverse)]
        )
        descriptor.fetchLimit = limit
        return (try? modelContext.fetch(descriptor)) ?? []
    }

    // MARK: - Helpers

    /// SHA-256 hash of email for privacy — never store plaintext emails in logs.
    static func digest(ofEmail email: String) -> String {
        let data = Data(email.lowercased().utf8)
        let hash = SHA256.hash(data: data)
        return hash.compactMap { String(format: "%02x", $0) }.joined().prefix(16) + "..."
    }

    /// Remove oldest entries to keep the log capped at maxEntries (FIFO).
    private func cleanupOldEntries(context: ModelContext) {
        let countDescriptor = FetchDescriptor<AuditLogEntry>()
        guard let totalCount = try? context.fetchCount(countDescriptor),
              totalCount > maxEntries else { return }

        let deleteCount = totalCount - maxEntries
        var oldestDescriptor = FetchDescriptor<AuditLogEntry>(
            sortBy: [SortDescriptor(\.timestamp, order: .forward)]
        )
        oldestDescriptor.fetchLimit = deleteCount

        if let oldEntries = try? context.fetch(oldestDescriptor) {
            for entry in oldEntries {
                context.delete(entry)
            }
        }
    }
}
