import SwiftUI

/// Draws a recording's measured loudness, with the part already played filled in.
struct AudioWaveformView: View {
    /// Values from 0 to 1, one per bar.
    let peaks: [Float]
    /// How much has been played, from 0 to 1.
    let progress: Double
    var barColor: Color = Theme.primary
    var height: CGFloat = 40

    private let minimumBarHeight: CGFloat = 3

    var body: some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(peaks.indices, id: \.self) { index in
                Capsule()
                    .fill(isPlayed(index) ? barColor : barColor.opacity(0.3))
                    .frame(maxWidth: .infinity)
                    .frame(height: max(minimumBarHeight, height * CGFloat(peaks[index])))
            }
        }
        .frame(height: height)
        // The slider below says the same thing in a way VoiceOver can use.
        .accessibilityHidden(true)
    }

    private func isPlayed(_ index: Int) -> Bool {
        Double(index) < progress * Double(peaks.count)
    }
}

#Preview {
    AudioWaveformView(
        peaks: [0.1, 0.4, 0.9, 0.6, 0.3, 0.7, 1, 0.5, 0.2, 0.1],
        progress: 0.4
    )
    .padding()
}
