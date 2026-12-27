import SwiftData
import SwiftUI

/// Exports everything on this phone into one zip file and offers to share it.
struct ExportDataButton: View {
    let biometricService: BiometricLockService
    var title = String(localized: "Export My Data")

    @Environment(\.modelContext) private var modelContext
    @Environment(BackgroundSyncManager.self) private var syncManager
    @State private var isExporting = false
    /// Finished, but the user has to be told what is not in it first.
    @State private var incomplete: DataExportService.Export?
    @State private var shared: DataExportService.Export?
    @State private var errorMessage: String?

    private let service = DataExportService()

    var body: some View {
        Button {
            Task { await export() }
        } label: {
            if isExporting {
                HStack {
                    Label(String(localized: "Exporting Data..."), systemImage: "square.and.arrow.up")
                    Spacer()
                    ProgressView()
                }
            } else {
                Label(title, systemImage: "square.and.arrow.up")
            }
        }
        // US-184: refuse on compromised devices.
        .disabled(isExporting || IntegrityCheckService.shared.shouldBlockSensitiveOperations)
        .sheet(item: $shared, onDismiss: service.deleteExports) { export in
            ShareSheet(items: [export.archive])
                .makesWayForLinks()
        }
        .alert(
            String(localized: "Some Recordings Are Missing"),
            isPresented: .init(get: { incomplete != nil }, set: { if !$0 { incomplete = nil } }),
            presenting: incomplete
        ) { export in
            Button(String(localized: "Share Anyway")) { shared = export }
            Button(String(localized: "Cancel"), role: .cancel) { service.deleteExports() }
        } message: { export in
            Text(missingText(export.withoutRecording))
        }
        .alert(
            String(localized: "Export Failed"),
            isPresented: .init(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
        ) {
            Button(String(localized: "OK"), role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func missingText(_ names: [String]) -> String {
        // An alert has room for a few. The archive's loci.json has them all.
        let limit = 8
        var lines = [String(localized: "The text of these notes is in the export, but their recordings are not:")]
        lines += names.prefix(limit)
        if names.count > limit {
            lines.append(String(localized: "export_missing_count", count: names.count - limit))
        }
        return lines.joined(separator: "\n")
    }

    private func export() async {
        isExporting = true
        defer { isExporting = false }

        do {
            guard try await biometricService.confirmOwner(
                reason: String(localized: "Confirm it's you to export your notes")
            ) else { return }

            await syncManager.downloadAllRecordings()
            // Its own context, because the screen's can be a moment behind the download.
            let context = ModelContext(modelContext.container)
            let loci = try context.fetch(FetchDescriptor<Locus>(
                predicate: #Predicate { $0.deletedAt == nil },
                sortBy: [SortDescriptor(\.createdAt)]
            ))
            let profile = try context.fetch(FetchDescriptor<UserProfile>()).first.map {
                DataExportService.Profile(displayName: $0.displayName, subscriptionTier: $0.subscriptionTierRawValue)
            }
            let result = try await service.export(loci.map(DataExportService.Source.init), profile: profile)
            if result.withoutRecording.isEmpty {
                shared = result
            } else {
                incomplete = result
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
