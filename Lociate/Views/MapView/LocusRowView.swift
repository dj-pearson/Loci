import CoreLocation
import SwiftUI

struct LocusRowView: View {
    let locus: Locus
    let userLocation: CLLocation?

    var body: some View {
        HStack(spacing: DesignSystem.Space.sm) {
            // Category glyph tile — premium 44x44 rounded square with gradient.
            RoundedRectangle(cornerRadius: DesignSystem.Radius.sm, style: .continuous)
                .fill(locus.category.color)
                .frame(width: 44, height: 44)
                .overlay(
                    RoundedRectangle(cornerRadius: DesignSystem.Radius.sm, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(0.55),
                                    Color.white.opacity(0.05)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 1
                        )
                )
                .overlay(
                    Image(systemName: locus.category.systemImageName)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.white)
                )
                .elevation(.level1)

            VStack(alignment: .leading, spacing: 3) {
                Text(locus.transcription.isEmpty
                     ? String(localized: "Voice Note")
                     : locus.transcription)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)
                    .foregroundStyle(Theme.textPrimary)

                if locus.isShared, !locus.isMine, let creatorName = locus.createdByName {
                    HStack(spacing: 4) {
                        Image(systemName: "person.2.fill")
                            .font(.caption2)
                        Text(String(localized: "Shared by \(creatorName)"))
                    }
                    .font(.caption)
                    .foregroundStyle(Theme.primary)
                }

                HStack(spacing: 6) {
                    if let name = locus.locationName {
                        Image(systemName: "mappin.circle.fill")
                            .font(.caption2)
                            .foregroundStyle(Theme.primary.opacity(0.7))
                        Text(name)
                            .font(.caption)
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(1)
                    }

                    Text("·")
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary.opacity(0.6))

                    Text(locus.createdAt.formatted(.relative(presentation: .named)))
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary.opacity(0.8))
                }
            }

            Spacer(minLength: DesignSystem.Space.xs)

            if let userLocation {
                let distance = locus.coordinate.distance(to: userLocation.coordinate)
                Text(formatDistance(distance))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.primary)
                    .padding(.horizontal, DesignSystem.Space.xs)
                    .padding(.vertical, 3)
                    .background(
                        Capsule().fill(Theme.primary.opacity(0.12))
                    )
            }
        }
        .padding(.vertical, DesignSystem.Space.xxs)
        .accessibilityElement(children: .combine)
    }

    private func formatDistance(_ meters: CLLocationDistance) -> String {
        let measurement = Measurement(value: meters, unit: UnitLength.meters)
        let formatter = MeasurementFormatter()
        formatter.unitOptions = .naturalScale
        formatter.numberFormatter.maximumFractionDigits = 1
        return formatter.string(from: measurement)
    }
}
