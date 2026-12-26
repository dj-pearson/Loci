import SwiftData
import SwiftUI

/// Every note the user has archived, with the ways back and out.
struct ArchivedNotesView: View {
    @Query(filter: #Predicate<Locus> { $0.isArchived && $0.deletedAt == nil },
           sort: \Locus.updatedAt, order: .reverse)
    private var archived: [Locus]

    @Environment(\.modelContext) private var modelContext
    @Environment(NavigationRouter.self) private var router
    @Environment(SubscriptionService.self) private var subscriptionService
    @Environment(LocationService.self) private var locationService

    @State private var lociToDelete: [Locus] = []
    @State private var showDeleteConfirmation = false
    @State private var showSaveFailure = false

    /// Leaves out notes that someone else archived. Reading a note that was just deleted
    /// would crash, and the query can hold one for another moment.
    private var loci: [Locus] {
        archived.filter { !$0.isDeleted && $0.modelContext != nil && !$0.isReadOnly }
    }

    var body: some View {
        let loci = loci

        return List(loci) { locus in
            NavigationLink(value: AppRoute.note(locus.id)) {
                LocusRowView(locus: locus, userLocation: locationService.currentLocation)
            }
            .listRowBackground(Palette.card)
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                unarchiveButton(for: locus)
                    .tint(Palette.brand)
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                deleteButton(for: locus)
                    .tint(Palette.signal)
            }
            .contextMenu {
                unarchiveButton(for: locus)
                deleteButton(for: locus)
            }
        }
        .onPaper()
        .overlay {
            if loci.isEmpty {
                EmptyStateView.archive()
            }
        }
        .navigationTitle(String(localized: "Archived Notes"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(String(localized: "Delete All"), role: .destructive) {
                    confirmDelete(loci)
                }
                .tint(Palette.signal)
                .disabled(loci.isEmpty)
            }
        }
        .alert(
            lociToDelete.count == 1
                ? String(localized: "Delete Voice Note")
                : String(localized: "Delete All Archived Notes"),
            isPresented: $showDeleteConfirmation
        ) {
            Button(String(localized: "Delete"), role: .destructive) {
                delete()
            }
            Button(String(localized: "Cancel"), role: .cancel) {
                lociToDelete = []
            }
        } message: {
            Text(lociToDelete.count == 1
                ? String(localized: "This will permanently delete the voice note and its audio recording.")
                : String(localized: "This will permanently delete all archived voice notes and their audio files. This cannot be undone."))
        }
        .saveFailureAlert(isPresented: $showSaveFailure)
    }

    private func unarchiveButton(for locus: Locus) -> some View {
        Button {
            unarchive(locus)
        } label: {
            Label(String(localized: "Unarchive"), systemImage: "tray.and.arrow.up")
        }
    }

    private func deleteButton(for locus: Locus) -> some View {
        Button(role: .destructive) {
            confirmDelete([locus])
        } label: {
            Label(String(localized: "Delete"), systemImage: "trash")
        }
    }

    private func unarchive(_ locus: Locus) {
        // Another account's note never counts, so there is always room for it.
        guard locus.isFromAnotherAccount
              || TierEnforcement.canCreateLocus(tier: subscriptionService.currentTier, modelContext: modelContext) else {
            router.openPaywall(for: .lociLimit)
            return
        }
        do {
            try LocusRepository(modelContext: modelContext).setArchived(false, for: [locus])
            HapticManager.saveSuccess()
        } catch {
            showSaveFailure = true
        }
    }

    private func confirmDelete(_ loci: [Locus]) {
        lociToDelete = loci
        showDeleteConfirmation = true
    }

    private func delete() {
        let loci = lociToDelete
        lociToDelete = []
        do {
            try LocusRepository(modelContext: modelContext).delete(loci)
            HapticManager.delete()
        } catch {
            showSaveFailure = true
        }
    }
}
