import CoreLocation
import MapKit
import SwiftUI

/// Lets the user say where a note belongs, by moving the map under a fixed pin.
struct PinPlacementView: View {
    /// Where to start: the pin so far, or the last known place.
    let start: CLLocationCoordinate2D?
    let onPlace: (CLLocationCoordinate2D) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var camera: MapCameraPosition
    @State private var region: MKCoordinateRegion?
    /// What is under the tip of the pin.
    @State private var pinned: CLLocationCoordinate2D?

    /// Zoomed out further than this, a pin could land streets away from where it was meant.
    private static let largestSpan: CLLocationDegrees = 0.05

    init(start: CLLocationCoordinate2D?, onPlace: @escaping (CLLocationCoordinate2D) -> Void) {
        self.start = start
        self.onPlace = onPlace
        if let start {
            _camera = State(initialValue: .region(MKCoordinateRegion(
                center: start,
                span: MKCoordinateSpan(latitudeDelta: 0.005, longitudeDelta: 0.005)
            )))
        } else {
            _camera = State(initialValue: .automatic)
        }
    }

    private var isCloseEnough: Bool {
        region.map { $0.span.latitudeDelta <= Self.largestSpan } ?? false
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                map

                Text(isCloseEnough
                     ? String(localized: "Move the map until the pin is where this note belongs.")
                     : String(localized: "Zoom in to place the pin."))
                    .font(.subheadline)
                    .foregroundStyle(Palette.ink)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(Space.md)
            }
            .background(Palette.paper.ignoresSafeArea())
            .navigationTitle(String(localized: "Place the Pin"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel")) {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Use This Spot")) {
                        guard let pinned else { return }
                        onPlace(pinned)
                        dismiss()
                    }
                    .disabled(!isCloseEnough || pinned == nil)
                }
            }
        }
    }

    private var map: some View {
        GeometryReader { geometry in
            MapReader { proxy in
                Map(position: $camera) {
                    UserAnnotation()
                }
                .onMapCameraChange(frequency: .onEnd) { context in
                    region = context.region
                    // Not the region's centre, which leaves out whatever the navigation
                    // bar covers and so may not be the middle of this view.
                    let middle = CGPoint(x: geometry.size.width / 2, y: geometry.size.height / 2)
                    pinned = proxy.convert(middle, from: .local)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .overlay {
                PinView(color: Palette.brand, systemImage: nil, height: 56)
                    // The tip of the pin, not its middle, marks the spot.
                    .alignmentGuide(VerticalAlignment.center) { $0[.bottom] }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}
