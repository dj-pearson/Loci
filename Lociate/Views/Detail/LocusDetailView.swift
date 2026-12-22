import MapKit
import SwiftData
import SwiftUI
import UIKit

/// Shows the note with `locusId`, for deep links, notifications, and the map and list.
struct LocusDeepLinkView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(BackgroundSyncManager.self) private var syncManager
    @Query private var matches: [Locus]

    init(locusId: UUID) {
        _matches = Query(filter: #Predicate<Locus> { $0.id == locusId && $0.deletedAt == nil })
    }

    var body: some View {
        if let locus = matches.first {
            LocusDetailScreen(locus: locus, modelContext: modelContext)
                .id(locus.id)
        } else if syncManager.isSyncing {
            // A note someone just shared, opened from its notification.
            ProgressView(String(localized: "Getting the note..."))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onPaper()
        } else {
            EmptyStateView(
                systemImage: "mappin.slash",
                title: String(localized: "Note Not Found"),
                subtitle: String(localized: "This note may have been deleted.")
            )
            .frame(maxHeight: .infinity)
            .onPaper()
        }
    }
}

/// Owns the view model, so a refresh of the query above does not replace it and stop
/// playback half way.
private struct LocusDetailScreen: View {
    @State private var viewModel: LocusDetailViewModel

    init(locus: Locus, modelContext: ModelContext) {
        _viewModel = State(initialValue: LocusDetailViewModel(locus: locus, modelContext: modelContext))
    }

    var body: some View {
        LocusDetailView(viewModel: viewModel)
    }
}

struct LocusDetailView: View {
    @Bindable var viewModel: LocusDetailViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(NavigationRouter.self) private var router
    @Environment(SubscriptionService.self) private var subscriptionService
    @Environment(BackgroundSyncManager.self) private var syncManager
    @State private var showEditSheet = false
    @State private var showDeleteConfirmation = false
    // US-182: Share sheet state.
    @State private var shareItems: [Any] = []
    @State private var showShareSheet = false
    @State private var isPreparingShare = false
    @State private var shareDecryptedAudioURL: URL?

    private var locus: Locus { viewModel.locus }

    private var cloudRecording: AudioPlaybackBar.CloudRecording? {
        guard locus.remoteAudioPath != nil else { return nil }
        let id = locus.id
        return .init(canDownload: syncManager.canDownloadRecordings && !locus.isFromAnotherAccount) { [syncManager] in
            try await syncManager.downloadRecording(ofNoteWithID: id)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.lg) {
                headerSection

                if locus.isFromAnotherAccount {
                    anotherAccountNotice
                }

                // What was said is what the user came back for.
                TranscriptText(text: locus.transcription, font: .title3)

                AudioPlaybackBar(
                    playerService: viewModel.playerService,
                    audioURL: viewModel.audioURL,
                    cloud: cloudRecording
                )

                placeSection
            }
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
            .padding(Space.md)
        }
        .onPaper()
        .mapScreenTitle(String(localized: "Note"))
        .onAppear {
            AnalyticsService.shared.trackLocusViewed()
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                // US-182: Share transcription, location, and audio outside
                // of family sharing (Messages, Mail, Notes, AirDrop, etc.).
                Button {
                    Task { await prepareAndShowShareSheet() }
                } label: {
                    if isPreparingShare {
                        ProgressView()
                    } else {
                        Image(systemName: "square.and.arrow.up")
                    }
                }
                .accessibilityLabel(String(localized: "Share voice note"))
                .disabled(isPreparingShare)

                // Notes other people share are read-only.
                if !locus.isReadOnly {
                    Button {
                        showEditSheet = true
                    } label: {
                        Image(systemName: "pencil")
                    }
                    .accessibilityLabel(String(localized: "Edit"))

                    Button {
                        if locus.isArchived {
                            unarchive()
                        } else if viewModel.archiveLocus() {
                            dismiss()
                        }
                    } label: {
                        Image(systemName: locus.isArchived ? "tray.and.arrow.up" : "archivebox")
                    }
                    .accessibilityLabel(locus.isArchived
                        ? String(localized: "Unarchive")
                        : String(localized: "Archive"))

                    Button(role: .destructive) {
                        showDeleteConfirmation = true
                    } label: {
                        Image(systemName: "trash")
                    }
                    .accessibilityLabel(String(localized: "Delete"))
                }
            }
        }
        .sheet(isPresented: $showShareSheet, onDismiss: {
            // US-182: Release the decrypted audio temp file so plaintext
            // audio doesn't linger in /tmp after sharing.
            if let url = shareDecryptedAudioURL {
                AudioEncryptionService.releaseTempFile(at: url)
                shareDecryptedAudioURL = nil
            }
            shareItems = []
        }, content: {
            ShareSheet(items: shareItems)
                .makesWayForLinks()
        })
        .sheet(isPresented: $showEditSheet) {
            EditLocusSheet(viewModel: viewModel)
        }
        .confirmationDialog(
            String(localized: "Delete Voice Note"),
            isPresented: $showDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button(String(localized: "Delete"), role: .destructive) {
                if viewModel.deleteLocus() {
                    dismiss()
                }
            }
        } message: {
            Text(String(localized: "This will permanently delete the voice note and its audio recording."))
        }
        .alert(
            String(localized: "Error"),
            isPresented: .init(
                // The edit sheet shows its own errors; only one alert can be up.
                get: { viewModel.errorMessage != nil && !showEditSheet },
                set: { if !$0 { viewModel.clearError() } }
            )
        ) {
            Button(String(localized: "OK")) { viewModel.clearError() }
        } message: {
            if let error = viewModel.errorMessage {
                Text(error)
            }
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack(spacing: Space.sm) {
            CategoryBadge(category: locus.category)
            VStack(alignment: .leading, spacing: 2) {
                Text(locus.category.displayName)
                    .font(.sectionTitle)
                    .foregroundStyle(Palette.ink)
                Text(locus.createdAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.subheadline)
                    .foregroundStyle(Palette.inkSecondary)
                if locus.showsSharing {
                    Label(sharedText, systemImage: "person.2.fill")
                        .font(.subheadline)
                        .foregroundStyle(Palette.brand)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var anotherAccountNotice: some View {
        let text = String(localized: "This note was recorded with another account. To share it or back up changes, sign in to that account.")
        return Notice(systemImage: "person.crop.circle", text: text)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
    }

    private var sharedText: String {
        if !locus.isMine, let name = locus.createdByName {
            return String(localized: "Shared by \(name)")
        }
        return String(localized: "Shared with family")
    }

    // MARK: - Place

    private var placeSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            Map(initialPosition: .region(
                MKCoordinateRegion(
                    center: locus.coordinate,
                    span: MKCoordinateSpan(latitudeDelta: 0.005, longitudeDelta: 0.005)
                )
            )) {
                Annotation("", coordinate: locus.coordinate, anchor: .bottom) {
                    CategoryPinView(category: locus.category)
                }
            }
            .frame(height: 200)
            .allowsHitTesting(false)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                if let name = locus.locationName {
                    Text(name)
                        .font(.headline)
                        .foregroundStyle(Palette.ink)
                }
                Text(coordinateText)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(Palette.inkSecondary)
            }
            .padding(Space.md)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card)
        .clipShape(RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private var coordinateText: String {
        [locus.latitude, locus.longitude]
            .map { $0.formatted(.number.precision(.fractionLength(5)).locale(Locale(identifier: "en_US_POSIX"))) }
            .joined(separator: ", ")
    }

    private func unarchive() {
        // Another account's note never counts, so there is always room for it.
        guard locus.isFromAnotherAccount
              || TierEnforcement.canCreateLocus(tier: subscriptionService.currentTier, modelContext: modelContext) else {
            router.openPaywall(for: .lociLimit)
            return
        }
        _ = viewModel.unarchiveLocus()
    }

    // MARK: - US-182: Share

    /// Builds the share payload (transcription, Apple Maps link, audio file)
    /// and presents UIActivityViewController. Audio is decrypted into a
    /// tracked temp file that is released when the share sheet dismisses.
    private func prepareAndShowShareSheet() async {
        isPreparingShare = true
        defer { isPreparingShare = false }

        var items: [Any] = []

        let transcript = locus.transcription
        if !transcript.isEmpty {
            items.append(transcript)
        }

        let coord = locus.coordinate
        let place = locus.locationName.map { $0.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? $0 }
            ?? ""
        let mapsURLString = "https://maps.apple.com/?ll=\(coord.latitude),\(coord.longitude)&q=\(place)"
        if let mapsURL = URL(string: mapsURLString) {
            items.append(mapsURL)
        }

        if let audioURL = viewModel.audioURL,
           FileManager.default.fileExists(atPath: audioURL.path) {
            if AudioEncryptionService.isFileEncrypted(at: audioURL) {
                if let decrypted = try? AudioEncryptionService.decryptFileForPlayback(at: audioURL) {
                    shareDecryptedAudioURL = decrypted
                    items.append(decrypted)
                }
            } else {
                items.append(audioURL)
            }
        }

        shareItems = items
        showShareSheet = true
    }
}
