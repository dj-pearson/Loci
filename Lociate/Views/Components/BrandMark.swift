import SwiftUI

/// The pin and sound waves of the app icon as one flat shape, drawn like the logo on
/// lociate.app: the waves stand clear of the pin, so they show in a single color.
struct BrandMark: View {
    /// Height. The mark is a little wider than it is high.
    var size: CGFloat = 72

    var body: some View {
        BrandMarkShape()
            .fill(Palette.brand, style: FillStyle(eoFill: true))
            .frame(width: size * BrandMarkShape.artwork.width / BrandMarkShape.artwork.height, height: size)
            .accessibilityHidden(true)
    }
}

private struct BrandMarkShape: Shape {
    static let artwork = CGRect(x: 4.6, y: 5.2, width: 22.8, height: 21.2)

    func path(in rect: CGRect) -> Path {
        var path = PinShape.pin(centerX: 16, top: 5.2, radius: 6.8)
        path.addEllipse(in: CGRect(x: 13, y: 9, width: 6, height: 6))
        for (center, start) in [(13.494, 154.06), (18.506, -25.94)] {
            var wave = Path()
            wave.addArc(
                center: CGPoint(x: center, y: 12),
                radius: 8,
                startAngle: .degrees(start),
                endAngle: .degrees(start + 51.88),
                clockwise: false
            )
            path.addPath(wave.strokedPath(StrokeStyle(lineWidth: 1.8, lineCap: .round)))
        }
        return path.fitted(from: Self.artwork, to: rect)
    }
}

/// The pin on its own, with the point at the bottom center.
struct PinShape: Shape {
    static let aspectRatio: CGFloat = 13.6 / 21.2

    func path(in rect: CGRect) -> Path {
        Self.pin(centerX: 6.8, top: 0, radius: 6.8)
            .fitted(from: CGRect(x: 0, y: 0, width: 13.6, height: 21.2), to: rect)
    }

    fileprivate static func pin(centerX x: CGFloat, top: CGFloat, radius: CGFloat) -> Path {
        let shoulder = top + radius
        let point = CGPoint(x: x, y: shoulder + 14.4)
        var path = Path()
        path.move(to: CGPoint(x: x - radius, y: shoulder))
        path.addArc(
            center: CGPoint(x: x, y: shoulder),
            radius: radius,
            startAngle: .degrees(180),
            endAngle: .degrees(0),
            clockwise: false
        )
        path.addCurve(
            to: point,
            control1: CGPoint(x: x + radius, y: shoulder + 5.4),
            control2: point
        )
        path.addCurve(
            to: CGPoint(x: x - radius, y: shoulder),
            control1: point,
            control2: CGPoint(x: x - radius, y: shoulder + 5.4)
        )
        path.closeSubpath()
        return path
    }
}

private extension Path {
    func fitted(from source: CGRect, to target: CGRect) -> Path {
        let scale = min(target.width / source.width, target.height / source.height)
        return applying(
            CGAffineTransform(translationX: target.midX, y: target.midY)
                .scaledBy(x: scale, y: scale)
                .translatedBy(x: -source.midX, y: -source.midY)
        )
    }
}

#Preview {
    HStack(spacing: Space.lg) {
        BrandMark()
        PinShape().fill(Palette.brand).frame(width: 40, height: 60)
    }
}
