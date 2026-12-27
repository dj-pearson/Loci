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
    @State private var showDiscardConfirmation = false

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
                VStack(spacing: Space.lg) {
                    if let notice {
                        RecordingNotice(text: notice)
                    }

                    // Location
                    locationSection

                    // Transcription preview
                    transcriptionSection

                    AudioPlaybackBar(playerService: playerService, audioURL: audioURL)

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
                .padding(Space.md)
            }
            .onPaper()
            .pinnedActions {
                Button {
                    guard let noteCoordinate else { return }
                    playerService.stop()
                    onSave(selectedCategory, shareWithFamily, noteCoordinate)
                } label: {
                    if isSaving {
                        ProgressView()
                            .accessibilityLabel(String(localized: "Saving..."))
                    } else {
                        Text(String(localized: "Save Note"))
                    }
                }
                .buttonStyle(.primary)
                .disabled(noteCoordinate == nil || isSaving)
            }
            .navigationTitle(String(localized: "New Voice Note"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Discard")) {
                        showDiscardConfirmation = true
                    }
                    .tint(Palette.signal)
                    .disabled(isSaving)
                    .confirmationDialog(
                        String(localized: "Discard this recording?"),
                        isPresented: $showDiscardConfirmation,
                        titleVisibility: .visible
                    ) {
                        Button(String(localized: "Discard Recording"), role: .destructive) {
                            playerService.stop()
                            onDiscard()
                        }
                        Button(String(localized: "Keep Recording"), role: .cancel) {}
                    } message: {
                        Text(String(localized: "The audio and its transcription will be deleted. This can't be undone."))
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
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Space.xs) {
                    place
                    Spacer()
                    movePinButton
                }
                VStack(alignment: .leading, spacing: 0) {
                    place
                    movePinButton
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var place: some View {
        Label {
            Text(placeLabel)
                .foregroundStyle(Palette.ink)
        } icon: {
            Image(systemName: placedCoordinate == nil ? "location.fill" : "mappin")
                .foregroundStyle(Palette.brand)
        }
        .font(.subheadline)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Location: \(placeLabel)"))
    }

    private var movePinButton: some View {
        Button(String(localized: "Move Pin")) {
            showPinPlacement = true
        }
        .font(.subheadline.weight(.semibold))
        .frame(minHeight: TapTarget.minimum)
    }

    private var placeLabel: String {
        if placedCoordinate != nil {
            return String(localized: "Where you placed the pin")
        }
        return locationName ?? String(localized: "Your current location")
    }

    private var missingLocationSection: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Text(String(localized: "Where does this note belong?"))
                .font(.headline)
                .foregroundStyle(Palette.ink)

            Text(isLocationAuthorized
                 ? String(localized: "Your location wasn't accurate enough to pin this note. Your recording is safe. Place the pin to save it.")
                 : String(localized: "Lociate can't see your location. Your recording is safe. Place the pin to save it."))
                .font(.subheadline)
                .foregroundStyle(Palette.ink)

            Button(String(localized: "Place the Pin")) {
                showPinPlacement = true
            }
            .buttonStyle(.primary)

            if !isLocationAuthorized {
                Button(String(localized: "Open Settings"), action: AppSettings.open)
                    .buttonStyle(.secondary)
            }
        }
        .card()
    }

    // MARK: - Transcription Section

    private var transcriptionSection: some View {
        TranscriptText(text: transcription, font: .title3)
    }

    // MARK: - Category Section

    private var categorySection: some View {
        TitledBlock(title: String(localized: "Category")) {
            CategoryPicker(selection: $selectedCategory)

            if !suggestsCategories {
                Button(String(localized: "Have Premium pick the category for you")) {
                    showPaywall = true
                }
                .font(.subheadline)
                .frame(minHeight: TapTarget.minimum)
            }
        }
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
