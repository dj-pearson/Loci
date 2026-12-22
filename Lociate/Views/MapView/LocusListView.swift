import CoreLocation
import SwiftData
import SwiftUI
import UIKit

enum LocusSortOrder: String, CaseIterable, Identifiable {
    case nearest
    case newest
    case oldest

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .nearest: String(localized: "Nearest")
        case .newest: String(localized: "Newest")
        case .oldest: String(localized: "Oldest")
        }
    }
}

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
    @State private var paginatedQuery = PaginatedLocusQuery()
    @State private var appearedItems: Set<UUID> = []
    @State private var searchText = ""
    @State private var debouncedSearchText = ""
    @State private var pendingSearchDebounce: Task<Void, Never>?
    @State private var showUpgradeForSearch = false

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

    private var hasHousehold: Bool {
        !householdMembers.isEmpty
    }

    /// Whether we use paginated data (time-based sorts) or all data (nearest sort).
    private var usesPagination: Bool {
        sortOrder != .nearest
    }

    /// The loci to display, filtered by category, family settings, and search text.
    /// For time-based sorts, uses paginated data. For nearest, uses all data sorted by distance.
    private var displayLoci: [Locus] {
        var loci: [Locus]
        if usesPagination {
            loci = viewModel.filteredLoci(from: paginatedQuery.loci)
        } else {
            let filtered = viewModel.filteredLoci(from: allLoci)
            guard let location = locationService.currentLocation else {
                loci = filtered
                return applySearch(to: loci)
            }
            loci = filtered.sorted {
                $0.coordinate.distance(to: location.coordinate) <
                    $1.coordinate.distance(to: location.coordinate)
            }
        }
        return applySearch(to: loci)
    }

    private func applySearch(to loci: [Locus]) -> [Locus] {
        let query = debouncedSearchText.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return loci }
        return loci.filter { locus in
            locus.transcription.lowercased().contains(query)
                || (locus.locationName?.lowercased().contains(query) ?? false)
                || locus.category.displayName.lowercased().contains(query)
        }
    }

    private var sections: [(title: String, loci: [Locus])] {
        guard sortOrder != .nearest else {
            return [(title: "", loci: displayLoci)]
        }

        let calendar = Calendar.current
        let now = Date()
        let startOfToday = calendar.startOfDay(for: now)
        // Falling back to `startOfToday` would collapse the "This Week" bucket into
        // "Today" rather than crash — but subtracting 7 days never fails in a Gregorian
        // calendar, so the fallback is unreachable in practice.
        let startOfWeek = calendar.date(byAdding: .day, value: -7, to: startOfToday) ?? startOfToday

        var today: [Locus] = []
        var thisWeek: [Locus] = []
        var earlier: [Locus] = []

        for locus in displayLoci {
            if locus.createdAt >= startOfToday {
                today.append(locus)
            } else if locus.createdAt >= startOfWeek {
                thisWeek.append(locus)
            } else {
                earlier.append(locus)
            }
        }

        var result: [(String, [Locus])] = []
        if !today.isEmpty { result.append((String(localized: "Today"), today)) }
        if !thisWeek.isEmpty { result.append((String(localized: "This Week"), thisWeek)) }
        if !earlier.isEmpty { result.append((String(localized: "Earlier"), earlier)) }
        return result
    }

    @State private var showNotificationBanner = true

    var body: some View {
        List {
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

            ForEach(sections, id: \.title) { section in
                Section {
                    ForEach(Array(section.loci.enumerated()), id: \.element.id) { index, locus in
                        Button {
                            if isEditingSelection {
                                toggleSelection(for: locus)
                            } else {
                                navigationRouter.selectedLocusId = locus.id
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
                            withAnimation(.easeOut(duration: 0.3).delay(Double(index) * 0.05)) {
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
                                navigationRouter.selectedLocusId = locus.id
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

            // Load more trigger at scroll bottom (paginated sorts only)
            if usesPagination && paginatedQuery.hasMore {
                Section {
                    HStack {
                        Spacer()
                        if paginatedQuery.isLoading {
                            ProgressView()
                        } else {
                            Text(String(localized: "Loading more..."))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .onAppear {
                        paginatedQuery.loadMore(modelContext: modelContext)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .onAppear {
            resetPagination()
        }
        .onChange(of: sortOrder) {
            resetPagination()
        }
        .onChange(of: viewModel.selectedCategories) {
            resetPagination()
        }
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
                .disabled(displayLoci.isEmpty)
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
            if usesPagination {
                resetPagination()
            }
            await syncManager.performFullSync()
        }
        .overlay {
            if displayLoci.isEmpty && !paginatedQuery.isLoading {
                ContentUnavailableView(
                    String(localized: "No Loci"),
                    systemImage: "mappin.slash",
                    description: Text(String(localized: "Record a voice note to pin it here."))
                )
            }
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
            BulkShareSheet(text: bulkShareText)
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
        .searchable(
            text: $searchText,
            prompt: String(localized: "Search voice notes...")
        )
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
        .overlay {
            if !debouncedSearchText.isEmpty && displayLoci.isEmpty {
                ContentUnavailableView(
                    String(localized: "No Results"),
                    systemImage: "magnifyingglass",
                    description: Text(String(localized: "No voice notes match \"\(debouncedSearchText)\""))
                )
            }
        }
        .refreshable {
            await syncManager.performFullSync()
            resetPagination()
        }
        .saveFailureAlert(isPresented: $showSaveFailure)
    }

    // MARK: - Pagination

    private func resetPagination() {
        guard usesPagination else { return }
        paginatedQuery.reset(
            sortOrder: sortOrder == .oldest ? .forward : .reverse,
            modelContext: modelContext
        )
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
        paginatedQuery.remove(ids: Set(loci.map(\.id)))
        if attempt({ try repository.delete(loci) }) {
            HapticManager.delete()
        } else {
            // Nothing was deleted, so put the rows back.
            resetPagination()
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

// MARK: - US-181: Bulk Share Sheet

private struct BulkShareSheet: UIViewControllerRepresentable {
    let text: String

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [text], applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

// MARK: - Locus Row

struct LocusRowView: View {
    let locus: Locus
    let userLocation: CLLocation?

    var body: some View {
        HStack(spacing: DesignSystem.Space.sm) {
            // Category glyph tile — premium 44x44 rounded square with gradient.
            RoundedRectangle(cornerRadius: DesignSystem.Radius.sm, style: .continuous)
                .fill(locus.category.color)
                .frame(width: 44, height: 44)
                .overlay(
                    RoundedRectangle(cornerRadius: DesignSystem.Radius.sm, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(0.55),
                                    Color.white.opacity(0.05)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 1
                        )
                )
                .overlay(
                    Image(systemName: locus.category.systemImageName)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.white)
                )
                .elevation(.level1)

            VStack(alignment: .leading, spacing: 3) {
                Text(locus.transcription.isEmpty
                     ? String(localized: "Voice Note")
                     : locus.transcription)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)
                    .foregroundStyle(Theme.textPrimary)

                if locus.isShared, !locus.isMine, let creatorName = locus.createdByName {
                    HStack(spacing: 4) {
                        Image(systemName: "person.2.fill")
                            .font(.caption2)
                        Text(String(localized: "Shared by \(creatorName)"))
                    }
                    .font(.caption)
                    .foregroundStyle(Theme.primary)
                }

                HStack(spacing: 6) {
                    if let name = locus.locationName {
                        Image(systemName: "mappin.circle.fill")
                            .font(.caption2)
                            .foregroundStyle(Theme.primary.opacity(0.7))
                        Text(name)
                            .font(.caption)
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(1)
                    }

                    Text("·")
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary.opacity(0.6))

                    Text(locus.createdAt.formatted(.relative(presentation: .named)))
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary.opacity(0.8))
                }
            }

            Spacer(minLength: DesignSystem.Space.xs)

            if let userLocation {
                let distance = locus.coordinate.distance(to: userLocation.coordinate)
                Text(formatDistance(distance))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.primary)
                    .padding(.horizontal, DesignSystem.Space.xs)
                    .padding(.vertical, 3)
                    .background(
                        Capsule().fill(Theme.primary.opacity(0.12))
                    )
            }
        }
        .padding(.vertical, DesignSystem.Space.xxs)
        .accessibilityElement(children: .combine)
    }

    private func formatDistance(_ meters: CLLocationDistance) -> String {
        let measurement = Measurement(value: meters, unit: UnitLength.meters)
        let formatter = MeasurementFormatter()
        formatter.unitOptions = .naturalScale
        formatter.numberFormatter.maximumFractionDigits = 1
        return formatter.string(from: measurement)
    }
}
