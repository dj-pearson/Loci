import UIKit
import UserNotifications

/// US-195: SwiftUI has no `App` hook for the APNs device-token callbacks, so the
/// app needs a `UIApplicationDelegate` bridged in with `@UIApplicationDelegateAdaptor`.
/// Without one, `didRegisterForRemoteNotificationsWithDeviceToken` is never
/// delivered and the server never learns where to send.
final class AppDelegate: NSObject, UIApplicationDelegate {

    /// Runs on every launch, including those iOS makes in the background when the user
    /// enters a region. The region monitor has to be listening before this returns control.
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        AppServices.shared.start()
        return true
    }

    func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        PushRegistrationService.shared.handleRegistration(deviceToken: deviceToken)
    }

    func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: Error
    ) {
        // Deliberately non-fatal: proximity notifications are scheduled locally
        // and keep working without a push token.
        PushRegistrationService.shared.handleRegistrationFailure(error)
    }

    /// A silent push means something changed on the server.
    func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any]
    ) async -> UIBackgroundFetchResult {
        await PushRegistrationService.shared.syncPendingToken()
        return await AppServices.shared.syncManager.syncInBackground() ? .newData : .noData
    }
}
