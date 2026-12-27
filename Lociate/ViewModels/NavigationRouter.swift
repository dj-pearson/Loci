import Foundation
import SwiftUI

enum AppTab: Hashable {
    case map
    case list
    case settings
}

/// A screen that can be pushed onto any tab's navigation stack.
enum AppRoute: Hashable {
    case note(UUID)
    case archivedNotes
}

/// A sheet the app opens over whatever tab is showing.
enum RootSheet: Hashable, Identifiable {
    /// The plans, with what the user tried to do that needs one, if anything.
    case paywall(BlockedFeature?)
    case accountLink(AccountLinkOutcome)
    /// Join Family, with the code from an invite link filled in.
    case joinHousehold(code: String)

    var id: Self { self }
}

/// Knows which tab and which screens are showing, and takes links from outside the app
/// (notifications, widgets, web links) to the right one.
///
/// A link waits while there is no screen for it yet, and while an open sheet holds
/// something the user has not saved. Other sheets are closed for it.
@MainActor
@Observable
final class NavigationRouter {
    // MARK: - What Is Showing

    var selectedTab: AppTab = .map
    var mapPath: [AppRoute] = []
    var listPath: [AppRoute] = []
    var settingsPath: [AppRoute] = []
    var rootSheet: RootSheet?

    /// Where to record a note. The map opens the recorder and clears this.
    enum RecordRequest: Hashable {
        case here
        /// At the place of an existing note.
        case atNote(UUID)
    }

    private(set) var recordRequest: RecordRequest?

    // MARK: - Links From Outside

    private enum Destination {
        case note(UUID)
        case record(RecordRequest)
        case sheet(RootSheet)
    }

    /// Where to go once that is possible. Empty again as soon as it has been used, so
    /// going back never reopens it.
    private var pending: Destination?
    /// False until the main screen has appeared: during launch and onboarding.
    private var isReady = false

    @ObservationIgnored private var notificationObservers: [Any] = []

    // MARK: - Initialization

    init() {
        observeNotifications()
    }

    deinit {
        for observer in notificationObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    // MARK: - Opening Things

    /// Call when the main screen appears. Opens whatever the app was launched for.
    func mainScreenDidAppear() {
        isReady = true
        deliverPending()
    }

    /// Shows a note from a link outside the app. A string that is no note id is ignored.
    func openNote(idString: String) {
        guard let id = UUID(uuidString: idString) else { return }
        open(.note(id))
    }

    /// Opens the recorder on the map.
    func openRecorder(_ request: RecordRequest) {
        open(.record(request))
    }

    /// Shows the plans. Pass what the user tried to do, so the screen can explain itself.
    func openPaywall(for feature: BlockedFeature? = nil) {
        open(.sheet(.paywall(feature)))
    }

    /// Opens Join Family with the code from an invite link. Anything that cannot be an
    /// invite code is ignored, so a link cannot put arbitrary text in front of the user.
    func openInvite(code: String) {
        let code = code.uppercased()
        guard code.count == AppConstants.inviteCodeLength,
              code.unicodeScalars.allSatisfy({ $0.isASCII && CharacterSet.alphanumerics.contains($0) })
        else { return }
        open(.sheet(.joinHousehold(code: code)))
    }

    /// Shows what came of a link from an account email.
    func openAccountLink(_ outcome: AccountLinkOutcome) {
        open(.sheet(.accountLink(outcome)))
    }

    func finishRecordRequest() {
        recordRequest = nil
    }

    private func open(_ destination: Destination) {
        pending = destination
        deliverPending()
    }

    private func deliverPending() {
        guard isReady, let destination = pending else { return }
        guard openSheets.isEmpty else {
            if !openSheets.contains(where: \.hasUnsavedWork) {
                // Closing the first closes the ones on top of it.
                sheetToClose = openSheets.first?.id
            }
            return
        }
        pending = nil

        switch destination {
        case .note(let id):
            selectedTab = .map
            if mapPath.last != .note(id) {
                mapPath.append(.note(id))
            }
        case .record(let request):
            selectedTab = .map
            mapPath = []
            recordRequest = request
        case .sheet(let sheet):
            rootSheet = sheet
        }
    }

    // MARK: - Open Sheets

    private struct OpenSheet {
        let id: UUID
        var hasUnsavedWork: Bool
    }

    /// In the order they were opened.
    private var openSheets: [OpenSheet] = []
    /// The sheet that has to close for a link. It closes itself, see `makesWayForLinks`.
    private(set) var sheetToClose: UUID?

    func sheetDidOpen(_ id: UUID, hasUnsavedWork: Bool) {
        guard !openSheets.contains(where: { $0.id == id }) else { return }
        openSheets.append(OpenSheet(id: id, hasUnsavedWork: hasUnsavedWork))
    }

    func sheetDidChange(_ id: UUID, hasUnsavedWork: Bool) {
        guard let index = openSheets.firstIndex(where: { $0.id == id }) else { return }
        openSheets[index].hasUnsavedWork = hasUnsavedWork
        deliverPending()
    }

    func sheetDidClose(_ id: UUID) {
        openSheets.removeAll { $0.id == id }
        if sheetToClose == id {
            sheetToClose = nil
        }
        deliverPending()
    }

    // MARK: - Notifications

    private func observeNotifications() {
        notificationObservers = [
            observe(.notificationTappedViewLocus) { $0.openNote(idString: $1) },
            observe(.notificationTappedAddNote) { router, idString in
                guard let id = UUID(uuidString: idString) else { return }
                router.openRecorder(.atNote(id))
            },
        ]
    }

    private func observe(
        _ name: Notification.Name,
        _ handle: @escaping @MainActor (NavigationRouter, String) -> Void
    ) -> Any {
        NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
            guard let idString = notification.userInfo?["locusId"] as? String else { return }
            MainActor.assumeIsolated {
                guard let self else { return }
                handle(self, idString)
            }
        }
    }

    // MARK: - URLs

    /// Handles deep links from widgets, notifications, and universal links (US-203).
    ///
    /// Canonical forms; `lociate` matches the product name and the Android scheme:
    /// - `lociate://locus/{locusId}` shows a note
    /// - `lociate://paywall` opens the paywall, and `lociate://paywall/{feature}` says why
    /// - `lociate://invite/{code}` and `https://<marketing host>/invite/{code}` open Join
    ///   Family with the code filled in. The https form reaches the app only once the
    ///   AASA file declares `/invite/*`.
    /// - `https://<marketing host>/locus/{locusId}` and `/open/{locusId}` are
    ///   universal links, whose paths are declared in the AASA file
    ///
    /// Legacy forms still accepted, because URLs are already baked into installed
    /// widgets and delivered notification payloads: the `loci` scheme, and the
    /// `detail` host.
    ///
    /// `lociate://auth-callback` never gets here: `AuthService` takes it first.
    func handleURL(_ url: URL) {
        switch url.scheme {
        case "lociate", "loci":
            handleCustomSchemeURL(url)
        case "https":
            handleUniversalLink(url)
        default:
            break
        }
    }

    private func handleCustomSchemeURL(_ url: URL) {
        switch url.host {
        case "locus", "detail":
            openNote(idString: url.lastPathComponent)
        case "paywall":
            openPaywall(for: BlockedFeature(rawValue: url.lastPathComponent))
        case "invite":
            openInvite(code: url.lastPathComponent)
        default:
            break
        }
    }

    private func handleUniversalLink(_ url: URL) {
        // Paths mirror `web/public/.well-known/apple-app-site-association`; a path
        // accepted here but absent there would never reach the app, and vice versa.
        let components = url.pathComponents.filter { $0 != "/" }
        guard components.count >= 2 else { return }

        switch components[0] {
        case "locus", "open":
            openNote(idString: components[1])
        case "invite":
            openInvite(code: components[1])
        default:
            break
        }
    }
}
