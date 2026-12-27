import CoreLocation
import Foundation
import SwiftData

/// Services that must exist for as long as the process does, with or without a screen.
@MainActor
final class AppServices {
    static let shared = AppServices()

    let locationService: LocationService
    let notificationService: NotificationService
    let authService: AuthService
    let subscriptionService: SubscriptionService
    let networkMonitor: NetworkMonitor
    let householdViewModel: HouseholdViewModel
    let syncManager: BackgroundSyncManager
    private let proximity: ProximityCoordinator
    private let deletedAccounts = DeletedAccountStore()
    private var container: ModelContainer?

    private init() {
        let locationService = LocationService()
        let notificationService = NotificationService()
        self.locationService = locationService
        self.notificationService = notificationService
        proximity = ProximityCoordinator(
            geofences: GeofenceManager(monitor: SystemRegionMonitor()),
            notifications: notificationService,
            placeProvider: { locationService.currentLocation.map(GeofencePlan.Place.init(location:)) }
        )

        let authService = AuthService()
        let subscriptionService = SubscriptionService()
        let householdViewModel = HouseholdViewModel()
        self.authService = authService
        self.subscriptionService = subscriptionService
        self.householdViewModel = householdViewModel
        networkMonitor = NetworkMonitor()
        syncManager = BackgroundSyncManager(
            account: { authService.accountState },
            tier: { subscriptionService.currentTier },
            household: householdViewModel
        )
        connect()
    }

    /// Who tells whom about what. The services themselves do not know each other.
    private func connect() {
        syncManager.restoreSession = { [authService] in await authService.restoreSession() }
        let confirmPlan = { [subscriptionService] in await subscriptionService.confirmRefusedPlan() }
        syncManager.confirmPlan = confirmPlan
        householdViewModel.confirmPlan = confirmPlan
        householdViewModel.signedInAccount = { [authService] in
            if case .signedIn(let authId) = authService.accountState { authId } else { nil }
        }
        ProfileService.shared.signedInAccount = householdViewModel.signedInAccount
        householdViewModel.applyMembership = { [syncManager] userId, householdIds in
            try await syncManager.applyMembership(userId: userId, householdIds: householdIds)
        }
        notificationService.onRemotePush = { [syncManager] in syncManager.requestSync() }
        householdViewModel.householdDidChange = { [syncManager] in syncManager.householdDidChange() }
        networkMonitor.connectionDidReturn = { [syncManager] in syncManager.connectionDidReturn() }
        subscriptionService.tierDidChange = { [syncManager] in syncManager.tierDidChange() }
        authService.accountDidChange = { [weak self] in self?.accountDidChange(to: $0) }
        authService.wipeLocalData = { [weak self] account in await self?.wipeLocalData(of: account) }
    }

    /// Purchases, analytics, crash reports and sync all follow the signed-in account.
    private func accountDidChange(to account: AuthService.AccountState) {
        subscriptionService.setAccount(account)
        switch account {
        case .unknown:
            break
        case .signedOut:
            AnalyticsService.shared.clearUser()
        case .signedIn(let authId):
            // First, or this account would take over what the deleted one left behind.
            finishDeletions()
            AnalyticsService.shared.setUser(id: authId.uuidString)
            ProfileService.shared.claimNotes(for: authId)
        }
        syncManager.accountDidChange()
    }

    /// Called once the notes are open.
    func attach(_ container: ModelContainer) {
        let context = container.mainContext
        self.container = container
        // The audit log first: the profile sync can log to it.
        SecurityAuditLogger.shared.attach(modelContext: context)
        // Before anything shows, claims or syncs what should be gone.
        finishDeletions()
        ProfileService.shared.attach(context)
        authService.attach(modelContext: context)
        householdViewModel.attach(context)
        syncManager.attach(container)
        proximity.attach(container)
    }

    /// Called from the app delegate when launching, in the foreground or not.
    func start() {
        syncManager.registerBackgroundTask()
        proximity.start()
    }

    // MARK: - Account deletion

    /// Removes everything of the user's from this phone, once their account is gone.
    private func wipeLocalData(of account: DeletedAccount) async {
        await syncManager.forgetEverything()
        removeData(of: account, isRetry: false)
        await proximity.forgetDeletedNotes()
        AnalyticsService.shared.clearUser()
    }

    /// Finishes removals that failed, or that the app was closed in the middle of. There is
    /// no other way back to them: the account can no longer sign in and ask again.
    private func finishDeletions() {
        let accounts = deletedAccounts.all
        guard !accounts.isEmpty else { return }
        for account in accounts {
            removeData(of: account, isRetry: true)
        }
        Task { await proximity.forgetDeletedNotes() }
    }

    private func removeData(of account: DeletedAccount, isRetry: Bool) {
        // At launch the session is stored but not restored yet.
        let current = authService.signedInAccountId ?? authService.storedAccountId
        let isSomeoneElseSignedIn = current != nil && current != account.authId
        if !isSomeoneElseSignedIn {
            ProfileService.shared.forgetEverything(authId: account.authId)
            householdViewModel.forgetHousehold()
            subscriptionService.forgetTier()
        }
        guard let container else { return }
        let isComplete = LocalDataWiper(container: container).wipe(
            account, isRetry: isRetry, isSomeoneElseSignedIn: isSomeoneElseSignedIn
        )
        if isComplete {
            deletedAccounts.remove(authId: account.authId)
        }
    }
}

extension GeofencePlan.Place {
    init(location: CLLocation) {
        self.init(
            latitude: location.coordinate.latitude,
            longitude: location.coordinate.longitude,
            accuracy: location.horizontalAccuracy,
            date: location.timestamp
        )
    }
}
