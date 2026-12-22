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
    @State private var undoableChange: UndoableChange?
    @State private var showSaveFailure = false
    @State private var locusToEdit: Locus?
    @State private var searchText = ""
    @State private var debouncedSearchText = ""
    @State private var pendingSearchDebounce: Task<Void, Never>?

    // MARK: - US-181: Bulk Selection
    @State private var isEditingSelection = false
    @State private var selectedLocusIDs: Set<UUID> = []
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
            if !allLoci.isEmpty {
                Section {
                    EmptyView()
                } header: {
                    // A header, because a row would cut the corners off the chips.
                    CategoryFilterBar(
                        selectedCategories: $viewModel.selectedCategories,
                        lociCounts: Dictionary(allLoci.map { ($0.category, 1) }, uniquingKeysWith: +),
                        authors: hasHousehold ? $viewModel.authors : nil,
                        inset: 0
                    )
                    .scrollClipDisabled()
                    .textCase(nil)
                    .listRowInsets(EdgeInsets())
                }
                .listSectionSpacing(Space.xs)
            }

            if !canSearch && !allLoci.isEmpty {
                Section {
                    searchUpgradeRow
                }
                .listRowBackground(Palette.card)
            }

            if notificationService.authorizationStatus == .denied && showNotificationBanner {
                Section {
                    Notice(
                        systemImage: "bell.slash.fill",
                        title: String(localized: "Proximity alerts are off"),
                        text: String(localized: "Enable notifications to be reminded when you return to a saved location."),
                        actionTitle: String(localized: "Open Settings"),
                        action: AppSettings.open,
                        onDismiss: { showNotificationBanner = false }
                    )
                    .listRowInsets(EdgeInsets())
                }
            }

            ForEach(contents.sections(), id: \.title) { section in
                Section {
                    ForEach(section.loci) { locus in
                        Button {
                            if isEditingSelection {
                                toggleSelection(for: locus)
                            } else {
                                navigationRouter.listPath.append(.note(locus.id))
                            }
                        } label: {
                            HStack(spacing: Space.xs) {
                                // US-181: Selection indicator visible only in edit mode.
                                if isEditingSelection {
                                    Image(systemName: selectedLocusIDs.contains(locus.id)
                                          ? "checkmark.circle.fill"
                                          : "circle")
                                        .font(.title3)
                                        .foregroundStyle(selectedLocusIDs.contains(locus.id)
                                                         ? Palette.brand
                                                         : Palette.inkSecondary)
                                        .accessibilityHidden(true)
                                }
                                LocusRowView(
                                    locus: locus,
                                    userLocation: locationService.currentLocation
                                )
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(
                            isEditingSelection && selectedLocusIDs.contains(locus.id) ? .isSelected : []
                        )
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if !locus.isReadOnly {
                                Button(role: .destructive) {
                                    locusToDelete = locus
                                    showDeleteConfirmation = true
                                } label: {
                                    Label(String(localized: "Delete"), systemImage: "trash")
                                }
                                .tint(Palette.signal)

                                Button {
                                    archiveLocus(locus)
                                } label: {
                                    Label(String(localized: "Archive"), systemImage: "archivebox")
                                }
                                .tint(Palette.inkSecondary)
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
                                .tint(Palette.brand)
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
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Palette.inkSecondary)
                            .textCase(nil)
                    }
                }
                .listRowBackground(Palette.card)
            }
        }
        .listStyle(.insetGrouped)
        .contentMargins(.top, Space.xs, for: .scrollContent)
        .onPaper()
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                // US-181: Toggle bulk-edit mode.
                Button {
                    withAnimation(reduceMotion ? nil : Motion.quick) {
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
                Menu {
                    Picker(String(localized: "Sort"), selection: $sortOrder) {
                        ForEach(LocusSortOrder.allCases) { order in
                            Text(order.displayName).tag(order)
                        }
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel(String(localized: "Sort"))
                .accessibilityValue(sortOrder.displayName)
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

                    Text(String(localized: "selected_count", count: selectedLocusIDs.count))
                        .font(.footnote)
                        .foregroundStyle(Palette.inkSecondary)

                    Spacer()

                    Button {
                        bulkShareText = composeBulkShareText()
                        showBulkShareSheet = true
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .accessibilityLabel(String(localized: "Share"))
                    .disabled(selectedLocusIDs.isEmpty)

                    Button {
                        archiveSelected()
                    } label: {
                        Image(systemName: "archivebox")
                    }
                    .accessibilityLabel(String(localized: "Archive"))
                    .disabled(selectedWritableLoci().isEmpty)

                    Button(role: .destructive) {
                        showBulkDeleteConfirmation = true
                    } label: {
                        Image(systemName: "trash")
                    }
                    .accessibilityLabel(String(localized: "Delete"))
                    .disabled(selectedWritableLoci().isEmpty)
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
        .undoSnackbar($undoableChange)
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
            Button(String(localized: "delete_notes_count", count: selectedWritableLoci().count), role: .destructive) {
                deleteSelected()
            }
            Button(String(localized: "Cancel"), role: .cancel) {}
        } message: {
            Text(String(localized: "delete_notes_warning", count: selectedWritableLoci().count))
        }
        .sheet(isPresented: $showBulkShareSheet) {
            ShareSheet(items: [bulkShareText])
                .makesWayForLinks()
        }
        .modifier(SearchableNotes(isAvailable: canSearch, text: $searchText))
        .onChange(of: hasHousehold) { _, hasHousehold in
            // The menu to change it back goes away with the household.
            if !hasHousehold { viewModel.authors = .everyone }
        }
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
                    .foregroundStyle(Palette.inkSecondary)
                Spacer()
                Text(String(localized: "Premium"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Palette.brand)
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

    private func archive(_ loci: [Locus], message: String) {
        guard attempt({ try repository.setArchived(true, for: loci) }) else { return }
        HapticManager.archive()
        undoableChange = UndoableChange(message: message) {
            if attempt({ try repository.setArchived(false, for: loci) }) {
                HapticManager.saveSuccess()
            }
        }
    }

    private func archiveLocus(_ locus: Locus) {
        archive([locus], message: String(localized: "Voice note archived"))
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
    private func selectedWritableLoci() -> [Locus] {
        selectedLoci().filter { !$0.isReadOnly }
    }

    /// Archives every selected note in one save, with one undo for all of them.
    private func archiveSelected() {
        let targets = selectedWritableLoci()
        guard !targets.isEmpty else { return }
        archive(targets, message: String(localized: "archived_notes_count", count: targets.count))
        selectedLocusIDs.removeAll()
        isEditingSelection = false
    }

    /// Permanently deletes every selected locus in a single save. No undo —
    /// the confirmation dialog is the undo point.
    private func deleteSelected() {
        let targets = selectedWritableLoci()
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
