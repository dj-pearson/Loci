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
    @State private var detectedCategory: LocusCategory = .general

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(NavigationRouter.self) private var router

    var body: some View {
        NavigationStack {
            ZStack {
                // Background gradient based on detected category
                backgroundGradient
                    .ignoresSafeArea()

                recordingControls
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

    private var recordingControls: some View {
        VStack(spacing: Theme.Spacing.lg) {
            // Location name at top
            locationHeader

            Spacer()

            // Transcription area
            transcriptionArea

            Spacer()

            // Record button centered
            RecordButton(
                isRecording: viewModel.isRecording,
                amplitude: viewModel.amplitude
            ) {
                Task {
                    if viewModel.isRecording {
                        await viewModel.stopRecording()
                    } else {
                        await viewModel.startRecording()
                    }
                }
            }
            .disabled(viewModel.progressMessage != nil)

            // Duration timer below button
            durationLabel

            Spacer()
                .frame(height: Theme.Spacing.xl)
        }
        .padding(.horizontal, Theme.Spacing.lg)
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
        .presentationDetents([.medium, .large])
        .onAppear {
            detectedCategory = viewModel.suggestedCategory(for: result.transcription)
        }
    }

    // MARK: - Location Header

    private var locationHeader: some View {
        HStack(spacing: Theme.Spacing.sm) {
            // US-180: Different icon when we're pinning at a non-current
            // location so the user sees they're recording about a place
            // they long-pressed, not about where they are right now.
            Image(systemName: viewModel.pinnedCoordinate != nil ? "mappin.circle.fill" : "location.fill")
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)

            if viewModel.pinnedCoordinate != nil {
                Text(String(localized: "Pinned at"))
                    .font(Theme.Typography.caption)
                    .foregroundStyle(Theme.textSecondary)
            }

            if let name = locationName {
                Text(name)
                    .font(Theme.Typography.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
            } else if viewModel.expectedCoordinate == nil && !viewModel.isLocationAuthorized {
                Text(String(localized: "Location is off. You can place the pin after recording."))
                    .font(Theme.Typography.caption)
                    .foregroundStyle(Theme.textSecondary)
            } else {
                Text(String(localized: "Locating..."))
                    .font(Theme.Typography.caption)
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        .padding(.top, Theme.Spacing.md)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Transcription Area

    private var transcriptionArea: some View {
        Group {
            if viewModel.isRecording && !viewModel.transcription.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView {
                        Text(viewModel.transcription)
                            .font(Theme.Typography.body)
                            .foregroundStyle(Theme.textPrimary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, Theme.Spacing.md)
                            .id("transcriptionEnd")
                    }
                    .frame(maxHeight: 200)
                    .onChange(of: viewModel.transcription) {
                        if reduceMotion {
                            proxy.scrollTo("transcriptionEnd", anchor: .bottom)
                        } else {
                            withAnimation(.easeOut(duration: 0.2)) {
                                proxy.scrollTo("transcriptionEnd", anchor: .bottom)
                            }
                        }
                    }
                }
                .transition(.opacity)
            } else if !viewModel.isRecording {
                Text(String(localized: "Tap to record a voice note"))
                    .font(Theme.Typography.headline)
                    .foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
                    .transition(.opacity)
            } else {
                // Recording but no transcription yet
                Text(viewModel.isTranscriptionAvailable
                     ? String(localized: "Listening...")
                     : String(localized: "Recording. Transcription isn't available for your language on this iPhone, but the audio is kept."))
                    .font(Theme.Typography.body)
                    .foregroundStyle(Theme.textSecondary)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.3), value: viewModel.isRecording)
        .animation(.easeInOut(duration: 0.3), value: viewModel.transcription.isEmpty)
    }

    // MARK: - Duration Label

    private var durationLabel: some View {
        Group {
            if viewModel.isRecording {
                Text(formattedDuration)
                    .font(.system(.title3, design: .monospaced))
                    .foregroundStyle(Theme.textSecondary)
                    .contentTransition(.numericText())
                    .accessibilityLabel(String(localized: "Recording duration: \(formattedDuration)"))
            } else {
                // Reserve space so layout doesn't jump
                Text(" ")
                    .font(.system(.title3, design: .monospaced))
            }
        }
        .animation(.easeInOut(duration: 0.3), value: viewModel.isRecording)
    }

    // MARK: - Background Gradient

    private var backgroundGradient: some View {
        LinearGradient(
            colors: [
                detectedCategory.color.opacity(0.08),
                Theme.background,
                Theme.background
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.5), value: detectedCategory)
    }

    // MARK: - Helpers

    /// Looks the name up again once the place has changed by about 100 m. GPS updates every
    /// second here, and Apple limits how often an app may ask.
    private var locationTaskID: String {
        guard let coordinate = viewModel.expectedCoordinate else { return "none" }
        return ReverseGeocodingService.cacheKey(for: coordinate)
    }

    private var formattedDuration: String {
        let totalSeconds = Int(viewModel.recordingDuration)
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        return String(format: "%02d:%02d", minutes, seconds)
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
