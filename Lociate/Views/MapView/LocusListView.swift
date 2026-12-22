import CoreLocation
import SwiftData
import SwiftUI
import UIKit

struct LocusListView: View {
    @Query(filter: #Predicate<Locus> { !$0.isArchived && $0.deletedAt == nil },
           sort: \Locus.createdAt, order: .reverse)
    private var allLoci: [Locus]

    @Query private var householdMembers: [HouseholdMember]
    @Query private var households: [Household]

    @Environment(\.modelContext) private var modelContext

    @Bindable var viewModel: HomeMapViewModel
    let locationService: LocationService
    let navigationRouter: NavigationRouter

    @State private var sortOrder: LocusSortOrder = .newest
    @State private var locusToDelete: Locus?
    @State private var showDeleteConfirmation = false
    @State private var archivedLocus: Locus?
    @State private var showUndoSnackbar = false
    @State private var showSaveFailure = false
    @State private var locusToEdit: Locus?
    @State private var appearedItems: Set<UUID> = []
    @State private var searchText = ""
    @State private var debouncedSearchText = ""
    @State private var pendingSearchDebounce: Task<Void, Never>?

    // MARK: - US-181: Bulk Selection
    @State private var isEditingSelection = false
    @State private var selectedLocusIDs: Set<UUID> = []
    @State private var bulkArchivedLoci: [Locus] = []
    @State private var showBulkUndoSnackbar = false
    @State private var showBulkDeleteConfirmation = false
    @State private var showBulkShareSheet = false
    @State private var bulkShareText: String = ""

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(NotificationService.self) private var notificationService
    @Environment(AuthService.self) private var authService
    @Environment(BackgroundSyncManager.self) private var syncManager
    @Environment(SubscriptionService.self) private var subscriptionService

    private var hasHousehold: Bool {
        !householdMembers.isEmpty
    }

    private var canSearch: Bool {
        TierEnforcement.canSearch(tier: subscriptionService.currentTier)
    }

    /// Every note that matches, not only the ones that have been scrolled to.
    private var contents: LocusListContents {
        LocusListContents(
            all: allLoci,
            filtered: viewModel.filteredLoci(from: allLoci),
            query: canSearch ? debouncedSearchText : "",
            sortOrder: sortOrder,
            location: locationService.currentLocation?.coordinate
        )
    }

    private var displayLoci: [Locus] { contents.loci }

    @State private var showNotificationBanner = true

    var body: some View {
        let contents = contents

        return List {
            if !canSearch && !allLoci.isEmpty {
                Section {
                    searchUpgradeRow
                }
            }

            if notificationService.authorizationStatus == .denied && showNotificationBanner {
                Section {
                    HStack(spacing: Theme.Spacing.sm) {
                        Image(systemName: "bell.slash")
                            .foregroundStyle(Theme.warning)
                            .font(.body)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(String(localized: "Proximity alerts are off"))
                                .font(.subheadline.weight(.medium))
                            Text(String(localized: "Enable notifications to be reminded when you return to a saved location."))
                                .font(.caption)
                                .foregroundStyle(Theme.textSecondary)
                        }

                        Spacer(minLength: 0)

                        Button {
                            showNotificationBanner = false
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2)
                                .foregroundStyle(Theme.textSecondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.vertical, Theme.Spacing.xs)
                }
            }

            ForEach(contents.sections(), id: \.title) { section in
                Section {
                    ForEach(Array(section.loci.enumerated()), id: \.element.id) { index, locus in
                        Button {
                            if isEditingSelection {
                                toggleSelection(for: locus)
                            } else {
                                navigationRouter.listPath.append(.note(locus.id))
                            }
                        } label: {
                            HStack(spacing: Theme.Spacing.sm) {
                                // US-181: Selection indicator visible only in edit mode.
                                if isEditingSelection {
                                    Image(systemName: selectedLocusIDs.contains(locus.id)
                                          ? "checkmark.circle.fill"
                                          : "circle")
                                        .font(.title3)
                                        .foregroundStyle(selectedLocusIDs.contains(locus.id)
                                                         ? Theme.primary
                                                         : Theme.textSecondary)
                                        .accessibilityLabel(
                                            selectedLocusIDs.contains(locus.id)
                                                ? String(localized: "Selected")
                                                : String(localized: "Not selected")
                                        )
                                }
                                LocusRowView(
                                    locus: locus,
                                    userLocation: locationService.currentLocation
                                )
                            }
                        }
                        .buttonStyle(.plain)
                        .opacity(appearedItems.contains(locus.id) || reduceMotion ? 1 : 0)
                        .offset(y: appearedItems.contains(locus.id) || reduceMotion ? 0 : 10)
                        .onAppear {
                            guard !reduceMotion, !appearedItems.contains(locus.id) else { return }
                            withAnimation(.easeOut(duration: 0.3).delay(Double(min(index, 8)) * 0.05)) {
                                appearedItems.insert(locus.id)
                            }
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if locus.isMine {
                                Button(role: .destructive) {
                                    locusToDelete = locus
                                    showDeleteConfirmation = true
                                } label: {
                                    Label(String(localized: "Delete"), systemImage: "trash")
                                }

                                Button {
                                    archiveLocus(locus)
                                } label: {
                                    Label(String(localized: "Archive"), systemImage: "archivebox")
                                }
                                .tint(.yellow)
                            }
                        }
                        .swipeActions(edge: .leading, allowsFullSwipe: true) {
                            if locus.isMine && hasHousehold {
                                Button {
                                    toggleSharing(locus)
                                } label: {
                                    Label(
                                        locus.isShared
                                            ? String(localized: "Unshare")
                                            : String(localized: "Share"),
                                        systemImage: "person.2"
                                    )
                                }
                                .tint(.green)
                            }
                        }
                        .modifier(LocusContextMenu(
                            locus: locus,
                            hasHousehold: hasHousehold,
                            onViewDetails: {
                                navigationRouter.listPath.append(.note(locus.id))
                            },
                            onEdit: {
                                locusToEdit = locus
                            },
                            onToggleSharing: {
                                toggleSharing(locus)
                            },
                            onArchive: {
                                archiveLocus(locus)
                            },
                            onDelete: {
                                locusToDelete = locus
                                showDeleteConfirmation = true
                            }
                        ))
                    }
                } header: {
                    if !section.title.isEmpty {
                        Text(section.title)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                // US-181: Toggle bulk-edit mode.
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                        isEditingSelection.toggle()
                        if !isEditingSelection { selectedLocusIDs.removeAll() }
                    }
                } label: {
                    Text(isEditingSelection
                         ? String(localized: "Done")
                         : String(localized: "Select"))
                }
                .disabled(contents.loci.isEmpty)
            }

            ToolbarItem(placement: .topBarTrailing) {
                Picker(String(localized: "Sort"), selection: $sortOrder) {
                    ForEach(LocusSortOrder.allCases) { order in
                        Text(order.displayName).tag(order)
                    }
                }
                .pickerStyle(.menu)
                .disabled(isEditingSelection)
            }

            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink(value: AppRoute.archivedNotes) {
                    Image(systemName: "archivebox")
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel(String(localized: "Archived Notes"))
                .disabled(isEditingSelection)
            }

            // US-181: Bottom action bar — visible only while in selection mode.
            ToolbarItemGroup(placement: .bottomBar) {
                if isEditingSelection {
                    Button {
                        if selectedLocusIDs.count == displayLoci.count {
                            selectedLocusIDs.removeAll()
                        } else {
                            selectedLocusIDs = Set(displayLoci.map(\.id))
                        }
                    } label: {
                        Text(selectedLocusIDs.count == displayLoci.count
                             ? String(localized: "Deselect All")
                             : String(localized: "Select All"))
                    }

                    Spacer()

                    Text(String(localized: "\(selectedLocusIDs.count) selected"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                    Spacer()

                    Button {
                        bulkShareText = composeBulkShareText()
                        showBulkShareSheet = true
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .disabled(selectedLocusIDs.isEmpty)

                    Button {
                        archiveSelected()
                    } label: {
                        Image(systemName: "archivebox")
                    }
                    .disabled(selectedOwnLoci().isEmpty)

                    Button(role: .destructive) {
                        showBulkDeleteConfirmation = true
                    } label: {
                        Image(systemName: "trash")
                    }
                    .disabled(selectedOwnLoci().isEmpty)
                }
            }
        }
        .refreshable {
            locationService.startMonitoringSignificantLocationChanges()
            await syncManager.performFullSync()
        }
        .overlay {
            emptyState(for: contents)
        }
        .overlay(alignment: .bottom) {
            if showUndoSnackbar, let locus = archivedLocus {
                UndoSnackbar(
                    message: String(localized: "Voice note archived"),
                    onUndo: {
                        undoArchive(locus)
                    },
                    onDismiss: {
                        showUndoSnackbar = false
                        archivedLocus = nil
                    }
                )
                .padding(.bottom, Theme.Spacing.lg)
            }
        }
        .alert(
            String(localized: "Delete Voice Note"),
            isPresented: $showDeleteConfirmation,
            presenting: locusToDelete
        ) { locus in
            Button(String(localized: "Delete"), role: .destructive) {
                delete([locus])
                locusToDelete = nil
            }
            Button(String(localized: "Cancel"), role: .cancel) {
                locusToDelete = nil
            }
        } message: { _ in
            Text(String(localized: "This will permanently delete the voice note and its audio recording."))
        }
        .sheet(item: $locusToEdit) { locus in
            EditLocusScreen(locus: locus, modelContext: modelContext)
        }
        .alert(
            String(localized: "Delete Voice Notes"),
            isPresented: $showBulkDeleteConfirmation
        ) {
            Button(String(localized: "Delete \(selectedOwnLoci().count)"), role: .destructive) {
                deleteSelected()
            }
            Button(String(localized: "Cancel"), role: .cancel) {}
        } message: {
            Text(String(localized: "This will permanently delete \(selectedOwnLoci().count) voice notes and their audio."))
        }
        .sheet(isPresented: $showBulkShareSheet) {
            ShareSheet(items: [bulkShareText])
                .makesWayForLinks()
        }
        .overlay(alignment: .bottom) {
            if showBulkUndoSnackbar {
                UndoSnackbar(
                    message: String(localized: "\(bulkArchivedLoci.count) voice notes archived"),
                    onUndo: { undoBulkArchive() },
                    onDismiss: {
                        withAnimation { showBulkUndoSnackbar = false }
                        bulkArchivedLoci.removeAll()
                    }
                )
                .padding(.bottom, Theme.Spacing.lg)
            }
        }
        .modifier(SearchableNotes(isAvailable: canSearch, text: $searchText))
        .onChange(of: searchText) { _, newValue in
            pendingSearchDebounce?.cancel()
            pendingSearchDebounce = Task {
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                debouncedSearchText = InputSanitizer.sanitizeSearchQuery(newValue)
                if !debouncedSearchText.isEmpty {
                    AnalyticsService.shared.trackSearchPerformed()
                }
            }
        }
        .saveFailureAlert(isPresented: $showSaveFailure)
    }

    // MARK: - Search and Empty States

    private var searchUpgradeRow: some View {
        Button {
            navigationRouter.openPaywall(for: .search)
        } label: {
            HStack {
                Label(String(localized: "Search your notes"), systemImage: "magnifyingglass")
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                Text(String(localized: "Premium"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.primary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(String(localized: "Shows the plans that include search"))
    }

    @ViewBuilder
    private func emptyState(for contents: LocusListContents) -> some View {
        switch contents.emptyState {
        case .noNotes:
            EmptyStateView.list { navigationRouter.openRecorder(.here) }
        case .noResults(let query):
            EmptyStateView.search(query)
        case .hiddenByFilter:
            EmptyStateView.filter { viewModel.clearFilters() }
        case nil:
            EmptyView()
        }
    }

    // MARK: - Actions

    private var repository: LocusRepository {
        LocusRepository(modelContext: modelContext)
    }

    /// Runs a change and shows an alert if it could not be saved.
    private func attempt(_ change: () throws -> Void) -> Bool {
        do {
            try change()
            return true
        } catch {
            showSaveFailure = true
            return false
        }
    }

    private func archiveLocus(_ locus: Locus) {
        guard attempt({ try repository.setArchived(true, for: [locus]) }) else { return }
        HapticManager.archive()
        archivedLocus = locus
        withAnimation {
            showUndoSnackbar = true
        }
    }

    private func undoArchive(_ locus: Locus) {
        if attempt({ try repository.setArchived(false, for: [locus]) }) {
            HapticManager.saveSuccess()
        }
        withAnimation {
            showUndoSnackbar = false
            archivedLocus = nil
        }
    }

    private func toggleSharing(_ locus: Locus) {
        guard let sharing = LocusRepository.Sharing(
            isShared: !locus.isShared,
            household: households.first,
            author: authService.currentUser
        ), attempt({ try repository.setSharing(sharing, for: locus) }) else { return }

        let generator = UIImpactFeedbackGenerator(style: .medium)
        generator.impactOccurred()
    }

    private func delete(_ loci: [Locus]) {
        if attempt({ try repository.delete(loci) }) {
            HapticManager.delete()
        }
    }

    // MARK: - US-181: Bulk Selection Actions

    private func toggleSelection(for locus: Locus) {
        if selectedLocusIDs.contains(locus.id) {
            selectedLocusIDs.remove(locus.id)
        } else {
            selectedLocusIDs.insert(locus.id)
        }
        let generator = UISelectionFeedbackGenerator()
        generator.selectionChanged()
    }

    private func selectedLoci() -> [Locus] {
        displayLoci.filter { selectedLocusIDs.contains($0.id) }
    }

    /// Notes other people share can be selected for sharing as text, but not changed.
    private func selectedOwnLoci() -> [Locus] {
        selectedLoci().filter(\.isMine)
    }

    /// Archives every selected locus in a single SwiftData save; stores the
    /// batch for a single-tap bulk undo.
    private func archiveSelected() {
        let targets = selectedOwnLoci()
        guard !targets.isEmpty else { return }

        guard attempt({ try repository.setArchived(true, for: targets) }) else { return }

        bulkArchivedLoci = targets
        selectedLocusIDs.removeAll()
        isEditingSelection = false
        HapticManager.archive()

        withAnimation { showBulkUndoSnackbar = true }
    }

    private func undoBulkArchive() {
        if attempt({ try repository.setArchived(false, for: bulkArchivedLoci) }) {
            HapticManager.saveSuccess()
        }
        bulkArchivedLoci.removeAll()
        withAnimation { showBulkUndoSnackbar = false }
    }

    /// Permanently deletes every selected locus in a single save. No undo —
    /// the confirmation dialog is the undo point.
    private func deleteSelected() {
        let targets = selectedOwnLoci()
        guard !targets.isEmpty else { return }

        delete(targets)
        selectedLocusIDs.removeAll()
        isEditingSelection = false
    }

    /// Builds a plain-text share payload concatenating every selected
    /// transcription with its location + timestamp.
    private func composeBulkShareText() -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return selectedLoci().map { locus in
            var line = locus.transcription
            if let name = locus.locationName {
                line += "\n— \(name)"
            }
            line += " (\(formatter.string(from: locus.createdAt)))"
            return line
        }.joined(separator: "\n\n")
    }
}

// MARK: - Search Field

/// Search is part of the paid plans. The free plan gets a row that says so instead.
private struct SearchableNotes: ViewModifier {
    let isAvailable: Bool
    @Binding var text: String

    func body(content: Content) -> some View {
        if isAvailable {
            content.searchable(text: $text, prompt: String(localized: "Search voice notes..."))
        } else {
            content
        }
    }
}
