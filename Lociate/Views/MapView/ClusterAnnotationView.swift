import MapKit
import SwiftUI

/// Several notes too close together to show apart.
struct ClusterAnnotationView: View {
    let count: Int
    var onTap: (() -> Void)?

    var body: some View {
        Text(count, format: .number)
            .font(.headline)
            // The circles must not cover the map they are on.
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .foregroundStyle(Palette.brand)
            .padding(.horizontal, Space.xs)
            .frame(minWidth: 44, minHeight: 44)
            .background(Palette.card, in: Capsule())
            .overlay(Capsule().strokeBorder(Palette.brand, lineWidth: 3))
            .contentShape(Capsule())
            .onTapGesture {
                onTap?()
            }
    }
}

// MARK: - Clustering Logic

struct LocusCluster: Identifiable {
    let id = UUID()
    let loci: [Locus]

    var coordinate: CLLocationCoordinate2D {
        let avgLat = loci.map(\.latitude).reduce(0, +) / Double(loci.count)
        let avgLon = loci.map(\.longitude).reduce(0, +) / Double(loci.count)
        return CLLocationCoordinate2D(latitude: avgLat, longitude: avgLon)
    }

    var boundingRegion: MKCoordinateRegion {
        let lats = loci.map(\.latitude)
        let lons = loci.map(\.longitude)
        // A single `guard` over the four extremes replaces the `loci.isEmpty` check:
        // min()/max() return nil for exactly the empty case, so the compiler enforces
        // what the old force unwraps only assumed.
        guard let minLat = lats.min(), let maxLat = lats.max(),
              let minLon = lons.min(), let maxLon = lons.max() else {
            return MKCoordinateRegion()
        }

        let center = CLLocationCoordinate2D(
            latitude: (minLat + maxLat) / 2,
            longitude: (minLon + maxLon) / 2
        )
        let span = MKCoordinateSpan(
            latitudeDelta: (maxLat - minLat) * 1.5 + 0.005,
            longitudeDelta: (maxLon - minLon) * 1.5 + 0.005
        )
        return MKCoordinateRegion(center: center, span: span)
    }
}

enum LocusClusterEngine {
    /// Clusters loci that are within `thresholdPoints` screen distance of each other.
    /// Returns a mix of single-locus entries and multi-locus clusters.
    static func cluster(
        loci: [Locus],
        region: MKCoordinateRegion,
        screenWidth: CGFloat,
        thresholdPoints: CGFloat
    ) -> (singles: [Locus], clusters: [LocusCluster]) {
        guard !loci.isEmpty else { return ([], []) }

        // Convert the threshold from screen points to degrees. A point is as many meters
        // north as it is east, and a degree of longitude shrinks towards the poles.
        let degreesPerPointLon = region.span.longitudeDelta / Double(screenWidth)
        let degreesPerPointLat = degreesPerPointLon * cos(region.center.latitude * .pi / 180)
        let thresholdLat = Double(thresholdPoints) * degreesPerPointLat
        let thresholdLon = Double(thresholdPoints) * degreesPerPointLon

        var assigned = [Bool](repeating: false, count: loci.count)
        var clusters: [LocusCluster] = []
        var singles: [Locus] = []

        for i in 0..<loci.count {
            guard !assigned[i] else { continue }

            var group = [loci[i]]
            assigned[i] = true

            for j in (i + 1)..<loci.count {
                guard !assigned[j] else { continue }

                let dLat = abs(loci[i].latitude - loci[j].latitude)
                let dLon = abs(loci[i].longitude - loci[j].longitude)

                if dLat < thresholdLat && dLon < thresholdLon {
                    group.append(loci[j])
                    assigned[j] = true
                }
            }

            if group.count == 1 {
                singles.append(group[0])
            } else {
                clusters.append(LocusCluster(loci: group))
            }
        }

        return (singles, clusters)
    }
}

#Preview {
    HStack(spacing: 20) {
        ClusterAnnotationView(count: 3)
        ClusterAnnotationView(count: 99)
    }
    .padding()
}
