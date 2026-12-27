import SwiftUI

/// The round microphone button. Blue when idle, red while recording.
struct RecordButton: View {
    let isRecording: Bool
    var size: CGFloat = 76
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(isRecording ? Palette.signal : Palette.brand)
                .frame(width: size, height: size)
                .overlay {
                    if isRecording {
                        RoundedRectangle(cornerRadius: size * 0.04, style: .continuous)
                            .frame(width: size * 0.26, height: size * 0.26)
                    } else {
                        Image(systemName: "mic.fill")
                            .font(.system(size: size * 0.38, weight: .medium))
                    }
                }
                .foregroundStyle(Palette.onBrand)
        }
        .buttonStyle(PressedButtonStyle())
        .accessibilityLabel(isRecording
            ? String(localized: "Stop recording")
            : String(localized: "Record voice note"))
    }
}

private struct PressedButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.4)
    }
}

/// The record button with the sound waves of the app icon, which move with the voice.
struct RecordControl: View {
    let isRecording: Bool
    /// Loudness from 0 to 1.
    let level: Float
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var reach: CGFloat {
        isRecording && !reduceMotion ? CGFloat(min(max(level, 0), 1)) : 0
    }

    var body: some View {
        ZStack {
            waves(radius: 62 + 10 * reach, opacity: 0.75)
            waves(radius: 82 + 20 * reach, opacity: 0.4)
            RecordButton(isRecording: isRecording, size: 96) {
                // Before the microphone is on: iOS keeps the phone still while recording.
                if !isRecording { HapticManager.recordStart() }
                action()
            }
            .onChange(of: isRecording) { _, isRecording in
                if !isRecording { HapticManager.recordStop() }
            }
        }
        // Follows the voice, so it is short and has no rhythm of its own.
        .animation(.easeOut(duration: 0.09), value: reach)
        .frame(width: 216, height: 112)
    }

    private func waves(radius: CGFloat, opacity: Double) -> some View {
        SoundWaves(radius: radius)
            .stroke(
                (isRecording ? Palette.signal : Palette.brand).opacity(opacity),
                style: StrokeStyle(lineWidth: 5, lineCap: .round)
            )
            .accessibilityHidden(true)
    }
}

/// The same arc on both sides of the center.
private struct SoundWaves: Shape {
    var radius: CGFloat

    var animatableData: CGFloat {
        get { radius }
        set { radius = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        for middle in [0.0, 180.0] {
            let start = (middle - 28) * .pi / 180
            // Without the move, a line would join the arcs.
            path.move(to: CGPoint(x: rect.midX + radius * cos(start), y: rect.midY + radius * sin(start)))
            path.addArc(
                center: CGPoint(x: rect.midX, y: rect.midY),
                radius: radius,
                startAngle: .degrees(middle - 28),
                endAngle: .degrees(middle + 28),
                clockwise: false
            )
        }
        return path
    }
}

/// The last few seconds of a recording as bars, newest on the right.
struct RecordingLevelsView: View {
    static let count = 48

    /// Loudness from 0 to 1, oldest first, at most `count`.
    let levels: [Float]

    var body: some View {
        Canvas { context, size in
            let step = size.width / CGFloat(Self.count)
            let start = Self.count - levels.count
            for index in 0..<Self.count {
                // Dots for the time before the recording started.
                let level = index < start ? 0 : levels[index - start]
                let height = max(4, size.height * CGFloat(min(max(level, 0), 1)))
                let bar = CGRect(
                    x: CGFloat(index) * step, y: (size.height - height) / 2, width: 4, height: height
                )
                context.fill(Path(roundedRect: bar, cornerRadius: 2), with: .color(index < start ? Palette.line : Palette.signal))
            }
        }
        .frame(height: 56)
        .accessibilityHidden(true)
    }
}

#Preview("Idle") {
    RecordControl(isRecording: false, level: 0) {}
        .padding(60)
        .background(Palette.paper)
}

#Preview("Recording") {
    VStack {
        RecordingLevelsView(levels: [0.1, 0.4, 0.8, 0.5, 0.2, 0.7])
        RecordControl(isRecording: true, level: 0.6) {}
    }
    .padding(60)
    .background(Palette.paper)
}
