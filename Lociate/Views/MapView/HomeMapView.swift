import MapKit
import SwiftData
import SwiftUI
import UIKit

struct HomeMapView: View {
    @Query(filter: #Predicate<Locus> { !$0.isArchived && $0.deletedAt == nil },
           sort: \Locus.createdAt, order: .reverse)
    private var allLoci: [Locus]

    @Query private var householdMembers: [HouseholdMember]
    @Query private var households: [Household]

    @Environment(\.modelContext) private var modelContext
    @Environment(LocationService.self) private var locationService
    @Environment(NetworkMonitor.self) private var networkMonitor
    @Environment(SubscriptionService.self) private var subscriptionService
    @Environment(AuthService.self) private var authService

    @Bindable var viewModel: HomeMapViewModel
    let navigationRouter: NavigationRouter

    @Environment(\.colorScheme) private var colorScheme

    @State private var selectedLocus: Locus?
    @State private var mapCameraPosition: MapCameraPosition = .automatic
    @State private var locusToDelete: Locus?
    @State private var showDeleteConfirmation = false
    @State private var undoableChange: UndoableChange?
    @State private var showSaveFailure = false
    @State private var locusToEdit: Locus?
    /// Set while the recording sheet is open.
    @State private var recordViewModel: RecordViewModel?
    @State private var recoveredDraft: RecordingDraft?
    @State private var geocodingService = ReverseGeocodingService()
    /// US-180: The long-pressed point, marked until the recorder closes.
    @State private var longPressHighlight: CLLocationCoordinate2D?

    @AppStorage("loci_map_type") private var mapTypeRaw: Int = 0

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControlEnabled

    private var hasHousehold: Bool {
        !householdMembers.isEmpty
    }

    private var currentHousehold: Household? {
        households.first
    }

    var body: some View {
        // The map's own width, not the screen's: in Split View, Stage Manager or a
        // resized window they differ, and clustering measures pins in map points.
        GeometryReader { geometry in
            MapReader { proxy in
                Map(position: $mapCameraPosition, selection: $selectedLocus) {
                    UserAnnotation()

                    let clustered = viewModel.viewportAnnotations(
                        from: allLoci,
                        screenWidth: max(geometry.size.width, 1)
                    )

                    ForEach(clustered.singles) { locus in
                        Annotation(
                            locus.locationName ?? "",
                            coordinate: locus.coordinate,
                            anchor: .bottom
                        ) {
                            CategoryPinView(
                                category: locus.category,
                                isShared: locus.showsSharing,
                                isSelected: selectedLocus?.id == locus.id
                            ) {
                                selectedLocus = locus
                            }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(spokenName(of: locus))
                            .accessibilityHint(String(localized: "Shows the note"))
                            .accessibilityAddTraits(.isButton)
                        }
                        .tag(locus)
                        .annotationTitles(.hidden)
                    }

                    ForEach(clustered.clusters) { cluster in
                        Annotation(
                            "",
                            coordinate: cluster.coordinate
                        ) {
                            ClusterAnnotationView(count: cluster.loci.count) {
                                if reduceMotion {
                                    mapCameraPosition = .region(cluster.boundingRegion)
                                } else {
                                    withAnimation {
                                        mapCameraPosition = .region(cluster.boundingRegion)
                                    }
                                }
                            }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(String(localized: "notes_here_count", count: cluster.loci.count))
                            .accessibilityHint(String(localized: "Zooms in"))
                            .accessibilityAddTraits(.isButton)
                        }
                        .annotationTitles(.hidden)
                    }

                    // US-180: Highlight the long-pressed point while the
                    // recording sheet is being prepared, so the user can tell
                    // they're pinning the right spot.
                    if let highlight = longPressHighlight {
                        Annotation("", coordinate: highlight, anchor: .bottom) {
                            PinView(color: Palette.signal, systemImage: nil, height: CategoryPinView.height)
                                .accessibilityHidden(true)
                        }
                        .annotationTitles(.hidden)
                    }
                }
                .mapStyle(currentMapStyle)
                .mapControls {
                    MapCompass()
                    MapScaleView()
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(String(localized: "Voice notes map"))
                .onMapCameraChange { context in
                    viewModel.mapRegion = context.region
                    viewModel.scheduleRegionUpdate()
                }
                // US-180: Long-press-to-pin. `.simultaneousGesture` so the Map's
                // built-in pan / zoom recognisers still receive the touch events
                // — only a 0.55s steady press triggers the pin flow.
                .simultaneousGesture(
                    LongPressGesture(minimumDuration: 0.55)
                        .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .local))
                        .onEnded { value in
                            guard case .second(true, let drag?) = value else { return }
                            guard let coord = proxy.convert(drag.location, from: .local) else { return }
                            handleLongPress(at: coord)
                        }
                )
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if !allLoci.isEmpty {
                CategoryFilterBar(
                    selectedCategories: $viewModel.selectedCategories,
                    lociCounts: lociCounts,
                    authors: hasHousehold ? $viewModel.authors : nil
                )
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            bottomArea
        }
        .animation(reduceMotion ? nil : Motion.smooth, value: selectedLocus?.id)
        .onAppear {
            centerOnUserIfNeeded()
        }
        .onChange(of: hasHousehold) { _, hasHousehold in
            // The menu to change it back goes away with the household.
            if !hasHousehold { viewModel.authors = .everyone }
        }
        .onChange(of: navigationRouter.recordRequest, initial: true) { _, request in
            guard let request else { return }
            navigationRouter.finishRecordRequest()
            openRecorder(for: request)
        }
        .sheet(item: $recordViewModel, onDismiss: {
            longPressHighlight = nil
            recoveredDraft = nil
        }, content: { recorder in
            RecordingView(
                viewModel: recorder,
                geocodingService: geocodingService,
                household: currentHousehold,
                author: authService.currentUser,
                recoveredDraft: recoveredDraft,
                onDismiss: {
                    recordViewModel = nil
                }
            )
            .makesWayForLinks(hasUnsavedWork: recorder.hasUnsavedWork)
        })
        .offersRecordingRecovery { draft in
            recoveredDraft = draft
            // Already recorded, so the free limit has nothing to say about it.
            presentRecorder()
        }
        .sheet(item: $locusToEdit) { locus in
            EditLocusScreen(locus: locus, modelContext: modelContext)
        }
        .undoSnackbar($undoableChange)
        .alert(
            String(localized: "Delete Voice Note"),
            isPresented: $showDeleteConfirmation,
            presenting: locusToDelete
        ) { locus in
            Button(String(localized: "Delete"), role: .destructive) {
                if attempt({ try repository.delete([locus]) }) {
                    HapticManager.delete()
                }
                locusToDelete = nil
            }
            Button(String(localized: "Cancel"), role: .cancel) {
                locusToDelete = nil
            }
        } message: { _ in
            Text(String(localized: "This will permanently delete the voice note and its audio recording."))
        }
        .saveFailureAlert(isPresented: $showSaveFailure)
    }

    // MARK: - Over the Map

    private var lociCounts: [LocusCategory: Int] {
        Dictionary(allLoci.map { ($0.category, 1) }, uniquingKeysWith: +)
    }

    private func spokenName(of locus: Locus) -> String {
        let place = locus.locationName ?? String(localized: "Unknown location")
        return locus.showsSharing
            ? String(localized: "\(locus.category.displayName) note at \(place), shared")
            : String(localized: "\(locus.category.displayName) note at \(place)")
    }

    /// Everything at the bottom, stacked, so nothing covers anything else at any text size.
    private var bottomArea: some View {
        VStack(spacing: Space.sm) {
            // A callout for a selected note uses the same space as the notices.
            if let locus = selectedLocus {
                callout(for: locus)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            } else {
                if allLoci.isEmpty {
                    EmptyStateView.map { openRecorder() }
                        .floatingCard()
                }
                LocationAccessNotice()
                if !networkMonitor.isConnected {
                    Notice(systemImage: "wifi.slash", text: String(localized: "You're offline. Your notes still work."))
                        .floatingCard()
                }
            }

            RecordButton(isRecording: false) {
                openRecorder()
            }
            // Long-press-to-pin needs a touch on the map. This is the same thing for
            // VoiceOver and Switch Control, at the centre of the map.
            .accessibilityAction(named: Text(String(localized: "Record a note at the map centre"))) {
                recordAtMapCentre()
            }
            .background(Circle().fill(Palette.card).padding(-3))
            .frame(maxWidth: .infinity)
            .overlay(alignment: .bottomTrailing) {
                mapControlButtons
            }
        }
        .padding(.horizontal, Space.md)
        .padding(.bottom, Space.md)
    }

    private func callout(for locus: Locus) -> some View {
        LocusCalloutView(locus: locus, userLocation: locationService.currentLocation) {
            open(locus)
        } onDismiss: {
            selectedLocus = nil
        }
        .modifier(LocusContextMenu(
            locus: locus,
            hasHousehold: hasHousehold,
            onViewDetails: { open(locus) },
            onEdit: {
                locusToEdit = locus
                selectedLocus = nil
            },
            onToggleSharing: {
                toggleSharing(locus)
            },
            onArchive: {
                archive(locus)
                selectedLocus = nil
            },
            onDelete: {
                locusToDelete = locus
                showDeleteConfirmation = true
                selectedLocus = nil
            }
        ))
    }

    private func open(_ locus: Locus) {
        navigationRouter.mapPath.append(.note(locus.id))
        selectedLocus = nil
    }

    // MARK: - Note Actions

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

    private func archive(_ locus: Locus) {
        guard attempt({ try repository.setArchived(true, for: [locus]) }) else { return }
        HapticManager.archive()
        undoableChange = UndoableChange(message: String(localized: "Voice note archived")) {
            if attempt({ try repository.setArchived(false, for: [locus]) }) {
                HapticManager.saveSuccess()
            }
        }
    }

    private func toggleSharing(_ locus: Locus) {
        guard let sharing = LocusRepository.Sharing(
            isShared: !locus.isShared,
            household: currentHousehold,
            author: authService.currentUser
        ) else { return }
        _ = attempt { try repository.setSharing(sharing, for: locus) }
    }

    // MARK: - Map Style

    private var currentMapStyle: MapStyle {
        switch MKMapType(rawValue: UInt(mapTypeRaw)) ?? .standard {
        case .satellite, .satelliteFlyover:
            return .imagery
        case .hybrid, .hybridFlyover:
            return .hybrid
        default:
            return colorScheme == .dark ? .standard(elevation: .flat, emphasis: .muted) : .standard
        }
    }

    private var mapStyleIcon: String {
        switch MKMapType(rawValue: UInt(mapTypeRaw)) ?? .standard {
        case .satellite, .satelliteFlyover:
            return "globe.americas.fill"
        case .hybrid, .hybridFlyover:
            return "square.stack.3d.up.fill"
        default:
            return "map"
        }
    }

    // MARK: - Map Control Buttons

    private var mapControlButtons: some View {
        VStack(spacing: Space.xs) {
            if voiceOverEnabled || switchControlEnabled {
                Button {
                    recordAtMapCentre()
                } label: {
                    MapButtonLabel(systemImage: "mappin.and.ellipse")
                }
                .accessibilityLabel(String(localized: "Record a note at the map centre"))
                .accessibilityHint(String(localized: "Pins a new voice note where the map is centred. Move the map first to choose the place."))
            }

            // Re-center on user location
            Button {
                if reduceMotion {
                    centerOnUserIfNeeded()
                } else {
                    withAnimation(Motion.smooth) {
                        centerOnUserIfNeeded()
                    }
                }
            } label: {
                MapButtonLabel(systemImage: "location.fill")
            }
            .accessibilityLabel(String(localized: "Center on current location"))

            // Map style toggle
            Menu {
                Button {
                    mapTypeRaw = Int(MKMapType.standard.rawValue)
                } label: {
                    Label(String(localized: "Standard"), systemImage: "map")
                }

                Button {
                    mapTypeRaw = Int(MKMapType.satellite.rawValue)
                } label: {
                    Label(String(localized: "Satellite"), systemImage: "globe.americas.fill")
                }

                Button {
                    mapTypeRaw = Int(MKMapType.hybrid.rawValue)
                } label: {
                    Label(String(localized: "Hybrid"), systemImage: "square.stack.3d.up.fill")
                }
            } label: {
                MapButtonLabel(systemImage: mapStyleIcon)
            }
            .accessibilityLabel(String(localized: "Map style"))
        }
    }

    private func centerOnUserIfNeeded() {
        viewModel.centerOnUserLocation()
        mapCameraPosition = .region(viewModel.mapRegion)
    }

    // MARK: - US-180: Long-Press Pinning

    /// Opens the recording sheet for a note at the long-pressed place instead of at the
    /// user's own position.
    private func handleLongPress(at coordinate: CLLocationCoordinate2D) {
        longPressHighlight = coordinate

        let generator = UIImpactFeedbackGenerator(style: .medium)
        generator.impactOccurred()

        openRecorder(at: coordinate)
    }

    /// The assistive-technology version of a long press, at the middle of the map.
    private func recordAtMapCentre() {
        handleLongPress(at: viewModel.mapRegion.center)
    }

    private func openRecorder(for request: NavigationRouter.RecordRequest) {
        switch request {
        case .here:
            openRecorder()
        case .atNote(let id):
            // Without the note this pins to where the user is, which is close to it:
            // the request comes from an alert about being there.
            openRecorder(at: allLoci.first { $0.id == id }?.coordinate)
        }
    }

    /// Opens the recorder, or the plans when the free limit has been reached.
    private func openRecorder(at coordinate: CLLocationCoordinate2D? = nil) {
        guard TierEnforcement.canCreateLocus(tier: subscriptionService.currentTier, modelContext: modelContext) else {
            longPressHighlight = nil
            navigationRouter.openPaywall(for: .lociLimit)
            return
        }
        presentRecorder(at: coordinate)
    }

    private func presentRecorder(at coordinate: CLLocationCoordinate2D? = nil) {
        recordViewModel = RecordViewModel(
            modelContext: modelContext,
            subscriptionService: subscriptionService,
            locationService: locationService,
            pinnedCoordinate: coordinate
        )
    }
}

// MARK: - Locus Callout

/// The selected note, above the record button.
private struct LocusCalloutView: View {
    let locus: Locus
    let userLocation: CLLocation?
    let onOpen: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Button(action: onOpen) {
                LocusRowView(locus: locus, userLocation: userLocation)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(String(localized: "Opens the note"))

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Palette.inkSecondary)
                    .frame(width: TapTarget.minimum, height: TapTarget.minimum)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(String(localized: "Dismiss"))
        }
        .padding(.leading, Space.sm)
        .padding(.vertical, Space.xs)
        // The map behind it has to stay in sight.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .floatingCard()
        .gesture(
            DragGesture(minimumDistance: 20)
                .onEnded { _ in onDismiss() }
        )
    }
}
