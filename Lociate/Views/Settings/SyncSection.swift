import SwiftUI

/// What syncs, when it last did, and what to do if it didn't.
struct SyncSection: View {
    @Environment(BackgroundSyncManager.self) private var syncManager
    @Environment(SubscriptionService.self) private var subscriptionService

    @State private var showPaywall = false

    var body: some View {
        Section {
            switch syncManager.scope {
            case .none, .deletions:
                Label(String(localized: "Sync Is Off"), systemImage: "icloud.slash")
                if syncManager.scope == .deletions {
                    seePlansButton
                }
            case .shared, .everything:
                lastSyncRow
                if let problem = syncManager.problem {
                    Label(problem.message, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(Theme.warning)
                    if problem == .tierLimit {
                        seePlansButton
                    }
                }
                syncButton
            }
        } header: {
            Text(String(localized: "Sync"))
        } footer: {
            Text(explanation)
        }
        .sheet(isPresented: $showPaywall) {
            PaywallView(subscriptionService: subscriptionService, blockedFeature: .cloudSync)
        }
    }

    private var explanation: String {
        switch syncManager.scope {
        case .none:
            String(localized: "Your notes stay on this iPhone. Sign in to sync them with a Premium or Family plan.")
        case .deletions:
            String(localized: "Your notes stay on this iPhone. Sync is part of the Premium and Family plans.")
        case .shared:
            String(localized: "Notes shared with your family sync. Your private notes stay on this iPhone.")
        case .everything:
            String(localized: "Your notes sync when you save them and when you open Lociate.")
        }
    }

    private var lastSyncRow: some View {
        HStack {
            Label(String(localized: "Last Sync"), systemImage: "arrow.triangle.2.circlepath")
            Spacer()
            if let date = syncManager.lastSyncDate {
                Text(date, format: .relative(presentation: .named))
                    .foregroundStyle(.secondary)
            } else {
                Text(String(localized: "Never"))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var syncButton: some View {
        Button {
            syncManager.requestSync()
        } label: {
            HStack {
                Text(syncManager.isSyncing
                    ? String(localized: "Syncing...")
                    : syncManager.problem == nil
                        ? String(localized: "Sync Now")
                        : String(localized: "Try Again"))
                if syncManager.isSyncing {
                    Spacer()
                    ProgressView()
                }
            }
        }
        .disabled(syncManager.isSyncing)
    }

    private var seePlansButton: some View {
        Button(String(localized: "See Plans")) { showPaywall = true }
    }
}
