import SwiftUI
import UIKit

/// Hides the app's contents while it is locked, and while it is not in front.
///
/// It is a window of its own because sheets and alerts are drawn above everything in the
/// app's window. Whatever was open stays as it was underneath, unsaved text included.
@MainActor
@Observable
final class PrivacyShield {
    fileprivate private(set) var phase = ScenePhase.inactive

    @ObservationIgnored private var window: UIWindow?
    /// Gets the keyboard and VoiceOver back afterwards.
    @ObservationIgnored private weak var previousKeyWindow: UIWindow?

    /// Shows or hides the shield. Call when the phase or the lock changes.
    func update(phase: ScenePhase, lock: BiometricLockService) {
        self.phase = phase
        guard phase != .active || lock.isLocked else {
            hide()
            return
        }
        show(lock: lock)

        // The keyboard has a window above this one, and can show what was typed.
        if lock.isLocked || phase == .background {
            coveredWindows.forEach { $0.endEditing(true) }
        }
        if lock.isLocked {
            takeFocus()
        }
    }

    private func show(lock: BiometricLockService) {
        if window == nil {
            guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
            let newWindow = UIWindow(windowScene: scene)
            newWindow.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.alert.rawValue + 1)
            // The app's environment does not reach another window.
            let controller = UIHostingController(rootView: PrivacyShieldView(shield: self, biometricService: lock))
            controller.view.accessibilityViewIsModal = true
            newWindow.rootViewController = controller
            window = newWindow
        }
        window?.isHidden = false
        coveredWindows.forEach { $0.accessibilityElementsHidden = true }
    }

    private func takeFocus() {
        guard let window, !window.isKeyWindow else { return }
        previousKeyWindow = window.windowScene?.keyWindow
        window.makeKey()
        UIAccessibility.post(notification: .screenChanged, argument: window)
    }

    private func hide() {
        guard let window else { return }
        coveredWindows.forEach { $0.accessibilityElementsHidden = false }
        window.isHidden = true
        self.window = nil
        if let previousKeyWindow {
            previousKeyWindow.makeKey()
            UIAccessibility.post(notification: .screenChanged, argument: nil)
        }
        previousKeyWindow = nil
    }

    private var coveredWindows: [UIWindow] {
        window?.windowScene?.windows.filter { $0 !== window } ?? []
    }
}

private struct PrivacyShieldView: View {
    let shield: PrivacyShield
    let biometricService: BiometricLockService

    var body: some View {
        // The lock screen gives nothing away, so it needs no cover. Swapping it for one
        // while Face ID is asking would start it over.
        if biometricService.isLocked {
            BiometricLockView(biometricService: biometricService, phase: shield.phase)
        } else {
            PrivacyCover()
        }
    }
}

/// US-175: What the app switcher shows.
private struct PrivacyCover: View {
    var body: some View {
        VStack(spacing: Theme.Spacing.md) {
            Image(systemName: "mappin.and.ellipse")
                .font(.largeTitle.weight(.semibold))
                .foregroundStyle(Theme.primary)
            Text(verbatim: "Lociate")
                .font(.title3.weight(.semibold))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
        .accessibilityHidden(true)
    }
}
