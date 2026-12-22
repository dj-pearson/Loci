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
    @State private var archivedLocus: Locus?
    @State private var showUndoSnackbar = false
    @State private var showSaveFailure = false
    @State private var locusToEdit: Locus?
    /// Set while the recording sheet is open.
    @State private var recordViewModel: RecordViewModel?
    @State private var recoveredDraft: RecordingDraft?
    @State private var showMapStylePicker = false
    @State private var geocodingService = ReverseGeocodingService()
    /// US-180: Drives a brief highlight pulse at the long-pressed point.
    @State private var longPressHighlight: CLLocationCoordinate2D?

    @AppStorage("loci_map_type") private var mapTypeRaw: Int = 0

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var hasHousehold: Bool {
        !householdMembers.isEmpty
    }

    private var currentHousehold: Household? {
        households.first
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            MapReader { proxy in
            Map(position: $mapCameraPosition, selection: $selectedLocus) {
                UserAnnotation()

                let clustered = viewModel.viewportAnnotations(
                    from: allLoci,
                    screenWidth: UIScreen.main.bounds.width
                )

                ForEach(clustered.singles) { locus in
                    Annotation(
                        locus.locationName ?? "",
                        coordinate: locus.coordinate
                    ) {
                        CategoryPinView(
                            category: locus.category,
                            isShared: locus.isShared,
                            isSelected: selectedLocus?.id == locus.id
                        ) {
                            selectedLocus = locus
                        }
                        .accessibilityConfigured(locationName: locus.locationName)
                    }
                    .tag(locus)
                    .annotationTitles(.hidden)
                }

                ForEach(clustered.clusters) { cluster in
                    Annotation(
                        "",
                        coordinate: cluster.coordinate
                    ) {
                        ClusterAnnotationView(
                            count: cluster.loci.count,
                            dominantCategory: cluster.dominantCategory
                        ) {
                            if reduceMotion {
                                mapCameraPosition = .region(cluster.boundingRegion)
                            } else {
                                withAnimation {
                                    mapCameraPosition = .region(cluster.boundingRegion)
                                }
                            }
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(String(localized: "\(cluster.loci.count) notes clustered"))
                        .accessibilityHint(String(localized: "Double tap to zoom in"))
                        .accessibilityAddTraits(.isButton)
                    }
                    .annotationTitles(.hidden)
                }

                // US-180: Highlight the long-pressed point while the
                // recording sheet is being prepared. A simple pulsing
                // ring so the user confirms they're pinning the right spot.
                if let highlight = longPressHighlight {
                    Annotation("", coordinate: highlight) {
                        ZStack {
                            Circle()
                                .stroke(Color.accentColor, lineWidth: 3)
                                .frame(width: 44, height: 44)
                                .opacity(0.8)
                            Image(systemName: "mappin.circle.fill")
                                .font(.title2)
                                .foregroundStyle(.white, Color.accentColor)
                        }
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
            .safeAreaInset(edge: .trailing) {
                mapControlButtons
                    .padding(.trailing, 8)
                    .padding(.bottom, 100) // Clear record button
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
            } // MapReader

            // Selected locus callout
            if let locus = selectedLocus {
                LocusCalloutView(locus: locus) {
                    navigationRouter.mapPath.append(.note(locus.id))
                    selectedLocus = nil
                } onDismiss: {
                    selectedLocus = nil
                }
                .modifier(LocusContextMenu(
                    locus: locus,
                    hasHousehold: hasHousehold,
                    onViewDetails: {
                        navigationRouter.mapPath.append(.note(locus.id))
                        selectedLocus = nil
                    },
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
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                .padding(.bottom, 80)
                .padding(.horizontal, 16)
            }

            // A callout for a selected note uses the same space.
            if selectedLocus == nil {
                VStack(spacing: 12) {
                    if allLoci.isEmpty {
                        EmptyStateView.map { openRecorder() }
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                    }
                    LocationAccessNotice()
                }
                .padding(.horizontal, 16)
                .padding(.bottom, networkMonitor.isConnected ? 100 : 136)
            }

            // Offline indicator
            if !networkMonitor.isConnected {
                HStack(spacing: 6) {
                    Image(systemName: "wifi.slash")
                        .font(.caption2)
                    Text(String(localized: "Offline — notes saved locally"))
                        .font(.caption2)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.ultraThinMaterial, in: Capsule())
                .padding(.bottom, 96) // Above record button
            }

            // Record button
            Button {
                openRecorder()
            } label: {
                Image(systemName: "mic.circle.fill")
                    .font(.system(size: 64))
                    .foregroundStyle(.white, Color.accentColor)
                    .shadow(color: .black.opacity(0.2), radius: 8, y: 4)
            }
            .accessibilityLabel(String(localized: "Record voice note"))
            .accessibilityHint(String(localized: "Double tap to start recording"))
            .padding(.bottom, 24)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: selectedLocus?.id)
        .onAppear {
            centerOnUserIfNeeded()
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
        .overlay(alignment: .bottom) {
            if showUndoSnackbar, let locus = archivedLocus {
                UndoSnackbar(
                    message: String(localized: "Voice note archived"),
                    onUndo: {
                        if attempt({ try repository.setArchived(false, for: [locus]) }) {
                            HapticManager.saveSuccess()
                        }
                        withAnimation {
                            showUndoSnackbar = false
                            archivedLocus = nil
                        }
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
        archivedLocus = locus
        withAnimation {
            showUndoSnackbar = true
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
        VStack(spacing: 8) {
            // Re-center on user location
            Button {
                if reduceMotion {
                    centerOnUserIfNeeded()
                } else {
                    withAnimation(.easeInOut(duration: 0.3)) {
                        centerOnUserIfNeeded()
                    }
                }
            } label: {
                Image(systemName: "location.fill")
                    .font(.body)
                    .frame(width: 36, height: 36)
                    .background(.ultraThinMaterial, in: Circle())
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
                Image(systemName: mapStyleIcon)
                    .font(.body)
                    .frame(width: 36, height: 36)
                    .background(.ultraThinMaterial, in: Circle())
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

private struct LocusCalloutView: View {
    let locus: Locus
    let onNavigate: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(locus.category.color)
                .frame(width: 40, height: 40)
                .overlay(
                    Image(systemName: locus.category.systemImageName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                )

            VStack(alignment: .leading, spacing: 2) {
                Text(locus.locationName ?? String(localized: "Unknown Location"))
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)

                Text(locus.transcription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer()

            Button {
                onNavigate()
            } label: {
                Image(systemName: "chevron.right.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .onTapGesture {
            onNavigate()
        }
        .gesture(
            DragGesture(minimumDistance: 20)
                .onEnded { _ in onDismiss() }
        )
    }
}
