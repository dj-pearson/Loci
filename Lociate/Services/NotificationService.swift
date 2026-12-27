import Foundation
import UserNotifications

/// Where alerts are handed to iOS. A protocol so tests can see what was scheduled.
@MainActor
protocol AlertCenter: AnyObject {
    func add(_ request: UNNotificationRequest)
    func removePending(identifiers: [String])
    func removeDelivered()
    /// Waiting and delivered ones.
    func removeAll()
}

@MainActor
private final class SystemAlertCenter: AlertCenter {
    private let center = UNUserNotificationCenter.current()

    func add(_ request: UNNotificationRequest) {
        center.add(request) { @Sendable error in
            guard let error else { return }
            CrashReportingService.capture(error, context: ["operation": "schedule_alert"])
        }
    }

    func removePending(identifiers: [String]) {
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    func removeDelivered() {
        center.removeAllDeliveredNotifications()
    }

    func removeAll() {
        center.removeAllPendingNotificationRequests()
        center.removeAllDeliveredNotifications()
    }
}

/// The delegate methods below stay on the main actor. UIKit requires their completion on
/// the main thread, and a nonisolated async version would finish on a background one.
@MainActor
@Observable
final class NotificationService: NSObject, UNUserNotificationCenterDelegate {
    // MARK: - Properties

    private(set) var isAuthorized = false
    private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined

    private let notificationCenter: UNUserNotificationCenter
    private let alertCenter: any AlertCenter
    private let settings: AlertSettings
    private let history: AlertHistory
    private let now: () -> Date

    /// Looks up a note that can still alert. Nil once it is archived or deleted.
    @ObservationIgnored var alertProvider: ((UUID) -> LocusAlert?)?

    /// Runs the Archive action. Awaited, because iOS may suspend the app as soon as the
    /// response has been handled.
    @ObservationIgnored var onArchive: ((UUID) async -> Void)?

    /// Called when a push shows or is tapped. It is about something on the server that
    /// this phone may not have yet.
    @ObservationIgnored var onRemotePush: () -> Void = {}

    private static let deferredRequestIdentifier = "geofence-after-quiet-hours"
    static let arrivalSummaryRequestIdentifier = "geofence-arrival-summary"
    /// Every proximity alert, so Notification Center stacks them instead of listing each.
    static let proximityThreadIdentifier = "lociate-proximity"
    /// How many notes a summary quotes. Its title gives the full count.
    static let summaryQuoteLimit = 3

    // MARK: - Notification Categories & Actions

    static let viewLocusActionIdentifier = "VIEW_LOCUS"
    static let addNoteActionIdentifier = "ADD_NOTE"
    static let archiveActionIdentifier = "ARCHIVE"
    static let locusCategoryIdentifier = "LOCUS_PROXIMITY"
    /// The same without Archive, for notes other people share.
    static let sharedLocusCategoryIdentifier = "SHARED_LOCUS_PROXIMITY"

    // MARK: - Initialization

    init(
        alertCenter: (any AlertCenter)? = nil,
        defaults: UserDefaults = .standard,
        now: @escaping () -> Date = { Date() }
    ) {
        notificationCenter = UNUserNotificationCenter.current()
        self.alertCenter = alertCenter ?? SystemAlertCenter()
        settings = AlertSettings(defaults: defaults)
        history = AlertHistory(defaults: defaults)
        self.now = now
        super.init()
        notificationCenter.delegate = self
        configureCategories()

        Task {
            await checkAuthorizationStatus()
        }
    }

    // MARK: - Permission Management

    /// Requests notification permissions for alerts, sounds, and badges.
    /// Returns `true` if the user granted permission.
    @discardableResult
    func requestPermission() async -> Bool {
        do {
            let granted = try await notificationCenter.requestAuthorization(
                options: [.alert, .sound, .badge]
            )
            await checkAuthorizationStatus()
            return granted
        } catch {
            await checkAuthorizationStatus()
            return false
        }
    }

    /// Checks the current notification authorization status and updates published properties.
    func checkAuthorizationStatus() async {
        let settings = await notificationCenter.notificationSettings()
        authorizationStatus = settings.authorizationStatus
        isAuthorized = settings.authorizationStatus == .authorized
    }

    // MARK: - Category Configuration

    /// Configures notification categories with interactive actions for locus proximity alerts.
    private func configureCategories() {
        let viewAction = UNNotificationAction(
            identifier: Self.viewLocusActionIdentifier,
            title: String(localized: "View"),
            options: .foreground
        )

        let addNoteAction = UNNotificationAction(
            identifier: Self.addNoteActionIdentifier,
            title: String(localized: "Add Note"),
            options: .foreground
        )

        let archiveAction = UNNotificationAction(
            identifier: Self.archiveActionIdentifier,
            title: String(localized: "Archive"),
            options: .destructive
        )

        let locusCategory = UNNotificationCategory(
            identifier: Self.locusCategoryIdentifier,
            actions: [viewAction, addNoteAction, archiveAction],
            intentIdentifiers: [],
            options: []
        )

        let sharedLocusCategory = UNNotificationCategory(
            identifier: Self.sharedLocusCategoryIdentifier,
            actions: [viewAction, addNoteAction],
            intentIdentifiers: [],
            options: []
        )

        notificationCenter.setNotificationCategories([locusCategory, sharedLocusCategory])
    }

    // MARK: - Quiet Hours

    /// Whether quiet hours are in force right now. Says nothing about alerts being off.
    var isQuietHoursActive: Bool {
        settings.quietHours?.contains(now()) ?? false
    }

    // MARK: - Proximity Alerts

    /// Alerts about a note the user has just come back to.
    ///
    /// With alerts turned off it is dropped. During quiet hours it is scheduled for when
    /// they end: iOS delivers it then even if the app is no longer running.
    func scheduleGeofenceNotification(for alert: LocusAlert) {
        let now = now()
        guard settings.isEnabled, !history.alertedRecently(alert.locusId, now: now) else { return }

        if let quietHours = settings.quietHours, quietHours.contains(now),
           let end = quietHours.end(after: now) {
            var ids = history.deferred(now: now)?.locusIds ?? []
            if !ids.contains(alert.locusId) {
                ids.append(alert.locusId)
            }
            scheduleDeferred(ids, at: end, known: [alert])
        } else {
            history.recordAlert(alert.locusId, now: now)
            deliverOnArrival(alert, now: now)
        }
    }

    /// The first note of an arrival alerts at once. Every later one within
    /// `AlertHistory.arrivalWindow` joins a single summary, which iOS delivers when the
    /// window closes even if the app has been suspended by then.
    private func deliverOnArrival(_ alert: LocusAlert, now: Date) {
        guard var arrival = history.currentArrival(now: now) else {
            history.setArrival(.init(startedAt: now, firstId: alert.locusId, laterIds: []))
            alertCenter.add(UNNotificationRequest(
                identifier: "geofence-\(alert.locusId.uuidString)",
                content: content(for: alert),
                trigger: nil
            ))
            return
        }

        if alert.locusId != arrival.firstId, !arrival.laterIds.contains(alert.locusId) {
            arrival.laterIds.append(alert.locusId)
        }
        history.setArrival(arrival)

        let later = arrival.laterIds.compactMap { id in
            id == alert.locusId ? alert : alertProvider?(id)
        }
        guard !later.isEmpty else { return }
        // Adding a request with an identifier already in use replaces the waiting one.
        alertCenter.add(UNNotificationRequest(
            identifier: Self.arrivalSummaryRequestIdentifier,
            content: later.count == 1
                ? content(for: later[0])
                : summaryContent(for: later, title: String(localized: "more_notes_here_count", count: later.count)),
            trigger: UNTimeIntervalNotificationTrigger(
                timeInterval: max(1, arrival.summaryAt.timeIntervalSince(now)),
                repeats: false
            )
        ))
    }

    /// Brings a waiting alert up to date after notes or settings change. A note that was
    /// archived or deleted overnight must not show up in the morning.
    func refreshDeferredAlerts() {
        guard let deferred = history.deferred(now: now()) else { return }
        guard settings.isEnabled else {
            scheduleDeferred([], at: deferred.deliverAt)
            return
        }
        // When quiet hours were just switched off or moved, deliver as soon as they allow.
        let earliest = min(deferred.deliverAt, now().addingTimeInterval(60))
        var deliverAt = earliest
        if let quietHours = settings.quietHours, quietHours.contains(now()) {
            deliverAt = quietHours.end(after: now()) ?? earliest
        }
        scheduleDeferred(deferred.locusIds, at: deliverAt)
    }

    /// Replaces the one waiting request with one that covers `ids`.
    private func scheduleDeferred(_ ids: [UUID], at date: Date, known: [LocusAlert] = []) {
        let alerts = ids.compactMap { id in
            known.first { $0.locusId == id } ?? alertProvider?(id)
        }
        guard let first = alerts.first else {
            history.setDeferred(nil)
            alertCenter.removePending(identifiers: [Self.deferredRequestIdentifier])
            return
        }

        history.setDeferred(.init(locusIds: alerts.map(\.locusId), deliverAt: date))
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        // Adding a request with an identifier already in use replaces it.
        alertCenter.add(UNNotificationRequest(
            identifier: Self.deferredRequestIdentifier,
            content: alerts.count == 1
                ? content(for: first)
                : summaryContent(for: alerts, title: String(localized: "Notes you passed during quiet hours")),
            trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
        ))
    }

    private func content(for alert: LocusAlert) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = alert.title
        content.subtitle = alert.subtitle
        content.body = alert.body
        content.sound = .default
        content.categoryIdentifier = alert.isReadOnly
            ? Self.sharedLocusCategoryIdentifier
            : Self.locusCategoryIdentifier
        content.userInfo = ["locusId": alert.locusId.uuidString]
        content.threadIdentifier = Self.proximityThreadIdentifier
        return content
    }

    /// Account deletion: alerts quote the notes that were just deleted. One that waits for
    /// quiet hours to end stays if it is about a note that does.
    func forgetDeletedNotes() {
        guard history.deferred(now: now()) != nil else {
            history.setDeferred(nil)
            alertCenter.removeAll()
            return
        }
        alertCenter.removeDelivered()
        // Drops the deleted notes, and the whole alert if none are left.
        refreshDeferredAlerts()
    }

    /// One notice for several notes: after quiet hours, or for the rest of an arrival.
    private func summaryContent(for alerts: [LocusAlert], title: String) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = title
        var places: [String] = []
        for name in alerts.map(\.placeName) where !places.contains(name) {
            places.append(name)
        }
        // Several notes at one place say nothing new by name, so they quote the notes.
        content.body = places.count > 1
            ? places.prefix(Self.summaryQuoteLimit).formatted(.list(type: .and))
            : alerts.prefix(Self.summaryQuoteLimit).map(\.body).joined(separator: "\n")
        content.sound = .default
        content.threadIdentifier = Self.proximityThreadIdentifier
        return content
    }

    // MARK: - UNUserNotificationCenterDelegate

    /// Handle notifications when app is in the foreground — show them as banners.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        if notification.request.trigger is UNPushNotificationTrigger {
            onRemotePush()
        }
        return [.banner, .sound, .badge]
    }

    /// Handle notification tap and action responses.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let userInfo = response.notification.request.content.userInfo
        if response.notification.request.trigger is UNPushNotificationTrigger {
            onRemotePush()
        }

        switch response.actionIdentifier {
        case Self.viewLocusActionIdentifier,
             UNNotificationDefaultActionIdentifier:
            if let locusId = userInfo["locusId"] as? String {
                NotificationCenter.default.post(
                    name: .notificationTappedViewLocus,
                    object: nil,
                    userInfo: ["locusId": locusId]
                )
            }

        case Self.addNoteActionIdentifier:
            if let locusId = userInfo["locusId"] as? String {
                NotificationCenter.default.post(
                    name: .notificationTappedAddNote,
                    object: nil,
                    userInfo: ["locusId": locusId]
                )
            }

        case Self.archiveActionIdentifier:
            if let id = (userInfo["locusId"] as? String).flatMap(UUID.init(uuidString:)) {
                await onArchive?(id)
            }

        default:
            break
        }
    }
}

// MARK: - Notification Names

extension Notification.Name {
    static let notificationTappedViewLocus = Notification.Name("NotificationTappedViewLocus")
    static let notificationTappedAddNote = Notification.Name("NotificationTappedAddNote")
}
