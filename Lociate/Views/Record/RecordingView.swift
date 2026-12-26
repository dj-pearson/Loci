import CoreLocation
import SwiftUI

struct RecordingView: View {
    @Bindable var viewModel: RecordViewModel
    let geocodingService: ReverseGeocodingService
    /// Set when the user can share the note, with whom.
    var household: Household?
    var author: UserProfile?
    /// Set when picking up a recording that an earlier launch left behind.
    var recoveredDraft: RecordingDraft?
    var onDismiss: (() -> Void)?

    @State private var locationName: String?

    @Environment(NavigationRouter.self) private var router
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        NavigationStack {
            RecordingStage(
                viewModel: viewModel,
                title: String(localized: "What should you remember here?"),
                text: String(localized: "Say it out loud. The note stays pinned to this place and finds you when you come back.")
            ) {
                locationHeader
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel")) {
                        // `close()` deletes the recording when the screen goes away.
                        onDismiss?()
                    }
                    .disabled(viewModel.isSaving)
                }
            }
            .toolbarBackground(.hidden, for: .navigationBar)
        }
        .overlay {
            // The review sheet shows its own progress.
            if viewModel.finishedRecording == nil, let message = viewModel.progressMessage {
                RecordingProgressOverlay(message: message)
                    .allowsHitTesting(false)
            }
        }
        .interactiveDismissDisabled(viewModel.hasUnsavedWork)
        .onAppear {
            viewModel.open()
        }
        .onDisappear {
            viewModel.close()
        }
        .task {
            if let recoveredDraft {
                await viewModel.recover(recoveredDraft)
            }
        }
        .task(id: locationTaskID) {
            await updateLocationName()
        }
        .onChange(of: viewModel.blockedFeature) { _, blockedFeature in
            // The limit was reached while this screen was open, for example by a sync.
            guard let blockedFeature else { return }
            viewModel.clearBlockedFeature()
            router.openPaywall(for: blockedFeature)
        }
        .recordingErrorAlert(viewModel, isActive: viewModel.finishedRecording == nil)
        .sheet(isPresented: isReviewing) {
            if let result = viewModel.finishedRecording {
                reviewSheet(for: result)
            }
        }
        .onChange(of: viewModel.didSaveLocus) { _, saved in
            if saved {
                onDismiss?()
            }
        }
    }

    // MARK: - Review

    /// A finished recording opens the review sheet however the recording ended. Only
    /// saving or discarding closes it.
    private var isReviewing: Binding<Bool> {
        Binding(
            get: { viewModel.finishedRecording != nil },
            set: { _ in }
        )
    }

    private func reviewSheet(for result: RecordViewModel.RecordingResult) -> some View {
        PostRecordingSheet(
            audioURL: result.url,
            transcription: result.transcription,
            coordinate: result.coordinate,
            // The name is for where the user is now, which says nothing about a recording
            // from an earlier launch.
            locationName: recoveredDraft == nil ? locationName : String(localized: "Where you recorded it"),
            detectedCategory: viewModel.suggestedCategory(for: result.transcription),
            suggestsCategories: viewModel.suggestsCategories,
            householdName: household?.name,
            mapStart: viewModel.expectedCoordinate,
            isLocationAuthorized: viewModel.isLocationAuthorized,
            notice: viewModel.stopNotice,
            isSaving: viewModel.isSaving,
            onSave: { category, shared, coordinate in
                Task {
                    await viewModel.saveLocus(
                        audioURL: result.url,
                        transcription: result.transcription,
                        coordinate: coordinate,
                        category: category,
                        sharing: .init(isShared: shared, household: household, author: author) ?? .off
                    )
                }
            },
            onDiscard: {
                viewModel.discardRecording()
                onDismiss?()
            }
        )
        .recordingErrorAlert(viewModel)
        .interactiveDismissDisabled()
    }

    // MARK: - Location Header

    private var locationHeader: some View {
        Label {
            Text(locationText)
                // Leaves the room to the question below. VoiceOver reads all of it.
                .lineLimit(locationName != nil && dynamicTypeSize.isAccessibilitySize ? 1 : nil)
        } icon: {
            // US-180: A long-press on the map pins somewhere else than where the user is.
            Image(systemName: viewModel.pinnedCoordinate == nil ? "location.fill" : "mappin")
                .foregroundStyle(Palette.brand)
        }
        .font(.subheadline)
        .foregroundStyle(Palette.inkSecondary)
        .accessibilityElement(children: .combine)
    }

    private var locationText: String {
        if let locationName {
            return viewModel.pinnedCoordinate == nil
                ? locationName
                : String(localized: "Pinned at \(locationName)")
        }
        if viewModel.expectedCoordinate == nil && !viewModel.isLocationAuthorized {
            return String(localized: "Location is off. You can place the pin after recording.")
        }
        return String(localized: "Locating...")
    }

    // MARK: - Helpers

    /// Looks the name up again once the place has changed by about 100 m. GPS updates every
    /// second here, and Apple limits how often an app may ask.
    private var locationTaskID: String {
        guard let coordinate = viewModel.expectedCoordinate else { return "none" }
        return ReverseGeocodingService.cacheKey(for: coordinate)
    }

    private func updateLocationName() async {
        guard let coordinate = viewModel.expectedCoordinate else { return }
        locationName = try? await geocodingService.reverseGeocode(coordinate)
    }
}

#Preview {
    if let container = try? ModelContainerConfiguration.preview() {
        RecordingView(
            viewModel: RecordViewModel(
                modelContext: container.mainContext,
                subscriptionService: SubscriptionService(),
                locationService: LocationService()
            ),
            geocodingService: ReverseGeocodingService()
        )
        .modelContainer(container)
        .environment(NavigationRouter())
    }
}
