import Foundation

enum OnboardingStep: Int, CaseIterable {
    case welcome
    case locationPermission
    case notificationPermission
    case microphonePermission
    case firstLocus
    case complete
}

@MainActor
@Observable
final class OnboardingViewModel {
    var currentStep: OnboardingStep = .welcome

    /// Stored, not computed from UserDefaults: `@Observable` only tracks stored
    /// properties, and ContentView has to notice when this flips.
    var hasCompletedOnboarding: Bool {
        didSet { defaults.set(hasCompletedOnboarding, forKey: Self.onboardingCompletedKey) }
    }

    private static let onboardingCompletedKey = "loci_has_completed_onboarding"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        hasCompletedOnboarding = defaults.bool(forKey: Self.onboardingCompletedKey)
    }

    private var allSteps: [OnboardingStep] {
        OnboardingStep.allCases
    }

    func advance() {
        guard let currentIndex = allSteps.firstIndex(of: currentStep),
              currentIndex + 1 < allSteps.count else {
            completeOnboarding()
            return
        }
        currentStep = allSteps[currentIndex + 1]
    }

    func skip() {
        guard currentStep != .welcome && currentStep != .firstLocus else {
            advance()
            return
        }
        advance()
    }

    func completeOnboarding() {
        currentStep = .complete
        hasCompletedOnboarding = true
    }
}
