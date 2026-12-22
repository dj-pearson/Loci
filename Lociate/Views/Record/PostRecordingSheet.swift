import CoreLocation
import SwiftUI

struct PostRecordingSheet: View {
    let audioURL: URL
    let transcription: String
    /// Nil when the phone had no usable fix. The user then has to place the pin.
    let coordinate: CLLocationCoordinate2D?
    let locationName: String?
    let detectedCategory: LocusCategory
    /// False when the plan does not include picking a category for the user.
    let suggestsCategories: Bool
    let householdName: String?
    /// Where to open the map when placing the pin.
    var mapStart: CLLocationCoordinate2D?
    var isLocationAuthorized = true
    /// Why the recording ended, if the user did not stop it.
    var notice: String?
    var isSaving = false
    let onSave: (LocusCategory, Bool, CLLocationCoordinate2D) -> Void
    let onDiscard: () -> Void

    @State private var placedCoordinate: CLLocationCoordinate2D?
    @State private var showPinPlacement = false
    @State private var showPaywall = false
    @State private var selectedCategory: LocusCategory
    @State private var shareWithFamily = false

    @State private var playerService = AudioPlayerService()
    @Environment(SubscriptionService.self) private var subscriptionService

    init(
        audioURL: URL,
        transcription: String,
        coordinate: CLLocationCoordinate2D?,
        locationName: String?,
        detectedCategory: LocusCategory,
        suggestsCategories: Bool = true,
        householdName: String?,
        mapStart: CLLocationCoordinate2D? = nil,
        isLocationAuthorized: Bool = true,
        notice: String? = nil,
        isSaving: Bool = false,
        onSave: @escaping (LocusCategory, Bool, CLLocationCoordinate2D) -> Void,
        onDiscard: @escaping () -> Void
    ) {
        self.audioURL = audioURL
        self.transcription = transcription
        self.coordinate = coordinate
        self.locationName = locationName
        self.detectedCategory = detectedCategory
        self.suggestsCategories = suggestsCategories
        self.householdName = householdName
        self.mapStart = mapStart
        self.isLocationAuthorized = isLocationAuthorized
        self.notice = notice
        self.isSaving = isSaving
        self.onSave = onSave
        self.onDiscard = onDiscard
        _selectedCategory = State(initialValue: detectedCategory)
    }

    /// The pin placed here wins over the phone's own fix.
    private var noteCoordinate: CLLocationCoordinate2D? {
        placedCoordinate ?? coordinate
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Theme.Spacing.lg) {
                    if let notice {
                        RecordingNotice(text: notice)
                    }

                    // Location
                    locationSection

                    // Transcription preview
                    transcriptionSection

                    // Audio playback
                    playbackButton
                    if let error = playerService.playbackError {
                        RecordingNotice(text: error.message)
                    }

                    // Category picker
                    categorySection

                    // Share with family toggle
                    if let householdName {
                        ShareWithFamilyToggle(
                            isShared: $shareWithFamily,
                            householdName: householdName
                        )
                    }
                }
                .padding(Theme.Spacing.md)
            }
            .background(Theme.background)
            .navigationTitle(String(localized: "New Voice Note"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Discard")) {
                        playerService.stop()
                        onDiscard()
                    }
                    .foregroundStyle(Theme.error)
                    .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                            .accessibilityLabel(String(localized: "Saving..."))
                    } else {
                        Button(String(localized: "Save")) {
                            guard let noteCoordinate else { return }
                            playerService.stop()
                            onSave(selectedCategory, shareWithFamily, noteCoordinate)
                        }
                        .fontWeight(.semibold)
                        .disabled(noteCoordinate == nil)
                    }
                }
            }
        }
        .sheet(isPresented: $showPinPlacement) {
            PinPlacementView(start: noteCoordinate ?? mapStart) { place in
                placedCoordinate = place
            }
        }
        .sheet(isPresented: $showPaywall) {
            PaywallView(subscriptionService: subscriptionService, blockedFeature: .aiCategorization)
        }
        .onChange(of: suggestsCategories) { _, isIncluded in
            // Just bought here. Fill in the category unless the user already chose one.
            if isIncluded, selectedCategory == .general {
                selectedCategory = detectedCategory
            }
        }
        .onDisappear {
            playerService.stop()
        }
    }

    // MARK: - Location Section

    @ViewBuilder
    private var locationSection: some View {
        if noteCoordinate == nil {
            missingLocationSection
        } else {
            HStack(spacing: Theme.Spacing.sm) {
                Label(placeLabel, systemImage: placedCoordinate == nil ? "location.fill" : "mappin")
                    .font(Theme.Typography.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(2)
                    .accessibilityLabel(String(localized: "Location: \(placeLabel)"))

                Spacer()

                Button(String(localized: "Move Pin")) {
                    showPinPlacement = true
                }
                .font(Theme.Typography.caption.weight(.medium))
                .frame(minHeight: 44)
            }
        }
    }

    private var placeLabel: String {
        if placedCoordinate != nil {
            return String(localized: "Where you placed the pin")
        }
        return locationName ?? String(localized: "Your current location")
    }

    private var missingLocationSection: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            Text(String(localized: "Where does this note belong?"))
                .font(Theme.Typography.headline)
                .foregroundStyle(Theme.textPrimary)

            Text(isLocationAuthorized
                 ? String(localized: "Your location wasn't accurate enough to pin this note. Your recording is safe. Place the pin to save it.")
                 : String(localized: "Lociate can't see your location. Your recording is safe. Place the pin to save it."))
                .font(.subheadline)
                .foregroundStyle(Theme.textPrimary)

            Button {
                showPinPlacement = true
            } label: {
                Label(String(localized: "Place the Pin"), systemImage: "mappin")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)

            if !isLocationAuthorized {
                Button(String(localized: "Open Settings")) {
                    AppSettings.open()
                }
                .frame(maxWidth: .infinity, minHeight: 44)
            }
        }
        .padding(Theme.Spacing.md)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.CornerRadius.medium))
    }

    // MARK: - Transcription Section

    private var transcriptionSection: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            Text(String(localized: "Transcription"))
                .font(Theme.Typography.caption)
                .foregroundStyle(Theme.textSecondary)

            Text(transcription.isEmpty ? String(localized: "No transcription available") : transcription)
                .font(Theme.Typography.body)
                .foregroundStyle(transcription.isEmpty ? Theme.textSecondary : Theme.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Theme.Spacing.md)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.CornerRadius.medium))
        }
    }

    // MARK: - Playback Button

    private var playbackButton: some View {
        Button {
            if playerService.isPlaying {
                playerService.pause()
            } else {
                playerService.play(url: audioURL)
            }
        } label: {
            HStack(spacing: Theme.Spacing.sm) {
                Image(systemName: playerService.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.title2)

                if playerService.isPlaying {
                    Text(String(localized: "Pause Preview"))
                        .font(Theme.Typography.body)
                } else {
                    Text(String(localized: "Play Preview"))
                        .font(Theme.Typography.body)
                }

                Spacer()

                if playerService.duration > 0 {
                    Text(formattedTime(playerService.currentTime))
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(Theme.textSecondary)
                    Text("/")
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                    Text(formattedTime(playerService.duration))
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            .padding(Theme.Spacing.md)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.CornerRadius.medium))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(playerService.isPlaying
            ? String(localized: "Pause audio preview")
            : String(localized: "Play audio preview"))
    }

    // MARK: - Category Section

    private var categorySection: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            Text(String(localized: "Category"))
                .font(Theme.Typography.caption)
                .foregroundStyle(Theme.textSecondary)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Theme.Spacing.sm) {
                    ForEach(LocusCategory.allCases) { category in
                        CategoryPill(
                            category: category,
                            isSelected: selectedCategory == category
                        ) {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                selectedCategory = category
                            }
                        }
                    }
                }
                .padding(.horizontal, 1)
            }

            if !suggestsCategories {
                Button {
                    showPaywall = true
                } label: {
                    Text(String(localized: "Have Premium pick the category for you"))
                        .font(Theme.Typography.caption)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
            }
        }
    }

    // MARK: - Helpers

    private func formattedTime(_ time: TimeInterval) -> String {
        let totalSeconds = Int(time)
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        return String(format: "%d:%02d", minutes, seconds)
    }
}

// MARK: - Category Pill

private struct CategoryPill: View {
    let category: LocusCategory
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Theme.Spacing.xs) {
                Image(systemName: category.systemImageName)
                    .font(.caption)
                Text(category.displayName)
                    .font(Theme.Typography.caption)
                    .fontWeight(isSelected ? .semibold : .regular)
            }
            .padding(.horizontal, Theme.Spacing.md)
            .padding(.vertical, Theme.Spacing.sm)
            .background(
                isSelected ? category.color.opacity(0.15) : Color.clear,
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .strokeBorder(isSelected ? category.color : Theme.textSecondary.opacity(0.3), lineWidth: 1)
            )
            .foregroundStyle(isSelected ? category.color : Theme.textSecondary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(category.displayName)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

#Preview {
    PostRecordingSheet(
        audioURL: URL(fileURLWithPath: "/tmp/test.m4a"),
        transcription: "Remember to check out that new Italian restaurant on Main Street. The pasta was amazing last time.",
        coordinate: CLLocationCoordinate2D(latitude: 37.7749, longitude: -122.4194),
        locationName: "123 Main St, San Francisco",
        detectedCategory: .food,
        householdName: "The Smiths",
        onSave: { _, _, _ in },
        onDiscard: {}
    )
    .environment(SubscriptionService())
}
