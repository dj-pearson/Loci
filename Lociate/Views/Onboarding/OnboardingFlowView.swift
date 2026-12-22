import SwiftUI
import UIKit

/// Full-screen onboarding flow that gates the main app on first launch.
/// Steps through welcome pages, permission requests, and first-locus prompt.
struct OnboardingFlowView: View {
    @Bindable var viewModel: OnboardingViewModel
    let locationService: LocationService
    let notificationService: NotificationService

    @State private var audioService = AudioService()

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            if viewModel.currentStep != .complete {
                progressIndicator
                    .padding(.vertical, Space.sm)
            }

            ZStack {
                step
                    .transition(reduceMotion
                        ? .opacity
                        : .asymmetric(insertion: .move(edge: .trailing), removal: .move(edge: .leading)))
            }
            .frame(maxHeight: .infinity)
            .clipped()
        }
        .background(Palette.paper.ignoresSafeArea())
        .animation(Motion.smooth, value: viewModel.currentStep)
        .onChange(of: viewModel.currentStep) {
            // The new screen takes the place of the old one without VoiceOver noticing.
            UIAccessibility.post(notification: .screenChanged, argument: nil)
        }
    }

    @ViewBuilder
    private var step: some View {
        switch viewModel.currentStep {
        case .welcome:
            WelcomeOnboardingView { viewModel.advance() }

        case .locationPermission:
            LocationPermissionView(
                locationService: locationService,
                onComplete: { viewModel.advance() },
                onSkip: { viewModel.skip() }
            )

        case .notificationPermission:
            NotificationPermissionView(
                notificationService: notificationService,
                onComplete: { viewModel.advance() },
                onSkip: { viewModel.skip() }
            )

        case .microphonePermission:
            MicrophonePermissionView(
                audioService: audioService,
                onComplete: { viewModel.advance() },
                onSkip: { viewModel.skip() }
            )

        case .firstLocus:
            OnboardingPage(
                symbol: "checkmark",
                title: String(localized: "Ready for Your First Note"),
                text: String(localized: "Tap the microphone on the map and say something you want to remember here.")
            ) {
                Button(String(localized: "Open the Map")) {
                    viewModel.completeOnboarding()
                }
                .buttonStyle(.primary)
            }

        case .complete:
            EmptyView()
        }
    }

    // MARK: - Progress Indicator

    private var progressIndicator: some View {
        let total = OnboardingStep.allCases.count - 1 // exclude .complete
        let current = (OnboardingStep.allCases.firstIndex(of: viewModel.currentStep) ?? 0) + 1

        return HStack(spacing: Space.xxs) {
            ForEach(1...total, id: \.self) { index in
                Capsule()
                    .fill(index <= current ? Palette.brand : Palette.line)
                    .frame(width: 24, height: 4)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Step \(current.formatted()) of \(total.formatted())"))
    }
}
