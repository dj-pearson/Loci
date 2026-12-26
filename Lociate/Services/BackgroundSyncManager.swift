import BackgroundTasks
import Foundation
import SwiftData
import UIKit

/// Decides when to sync and what, and runs one pass at a time.
///
/// A pass starts after a change on this phone, on returning to the app, on getting a
/// connection back, on signing in or changing plan, on a push, from the Settings button
/// and now and then in the background.
@MainActor
@Observable
final class BackgroundSyncManager {
    nonisolated static let taskIdentifier = "app.lociate.ios.sync"

    // MARK: - State for Settings

    private(set) var isSyncing = false
    private(set) var lastSyncDate: Date?
    private(set) var problem: SyncProblem?

    /// Which of the user's notes sync at the moment.
    var scope: SyncScope {
        SyncScope(isSignedIn: signedInAccount != nil, tier: tier(), isInHousehold: household.hasHousehold)
    }

    // MARK: - Dependencies

    private let account: () -> AuthService.AccountState
    private let tier: () -> SubscriptionTier
    private let household: HouseholdViewModel
    private let profile: ProfileService
    private let remote: (any SyncRemote)?
    private let defaults: UserDefaults
    private let audioCacheManager: AudioCacheManager
    private let documentsDirectory: URL
    private let localChangeDelay: Duration

    /// Restores or validates the session. Called before a background pass, and when the
    /// server says the session is over.
    @ObservationIgnored var restoreSession: () async -> Void = {}

    /// Called when the server refuses what the plan allows. Returns whether it is worth
    /// another try.
    @ObservationIgnored var confirmPlan: () async -> Bool = { false }

    /// Exists once the notes are open.
    @ObservationIgnored private var services: Services?

    private struct Services {
        let container: ModelContainer
        let notes: SyncService
        let audio: AudioSyncService
    }

    // MARK: - Private State

    private enum Keys {
        static let lastSync = "loci_last_sync_timestamp"
        static let problem = "loci_last_sync_problem"
    }

    private static let backgroundInterval: TimeInterval = 15 * 60
    /// Switching apps back and forth is not a reason to sync each time.
    private static let foregroundInterval: TimeInterval = 60

    @ObservationIgnored private var passTask: Task<Bool, Never>?
    @ObservationIgnored private var localChangeTask: Task<Void, Never>?
    @ObservationIgnored private var changeObserver: (any NSObjectProtocol)?
    /// Something changed during a pass, too late for it to be sure to have included it.
    @ObservationIgnored private var needsAnotherPass = false
    /// The profile and household have not been loaded since launch or sign-in.
    @ObservationIgnored private var needsAccountRefresh = false
    @ObservationIgnored private var isRefreshingHousehold = false
    @ObservationIgnored private var lastPassStart: Date?

    init(
        account: @escaping () -> AuthService.AccountState,
        tier: @escaping () -> SubscriptionTier,
        household: HouseholdViewModel,
        profile: ProfileService? = nil,
        remote: (any SyncRemote)? = nil,
        defaults: UserDefaults = .standard,
        documentsDirectory: URL = .documentsDirectory,
        localChangeDelay: Duration = .seconds(2)
    ) {
        self.account = account
        self.tier = tier
        self.household = household
        self.profile = profile ?? .shared
        self.remote = remote
        self.defaults = defaults
        self.documentsDirectory = documentsDirectory
        self.localChangeDelay = localChangeDelay
        audioCacheManager = AudioCacheManager()
        lastSyncDate = defaults.object(forKey: Keys.lastSync) as? Date
        problem = defaults.string(forKey: Keys.problem).flatMap(SyncProblem.init(rawValue:))
    }

    /// Connects the notes.
    ///
    /// - Parameter container: The one the UI uses. Opening a second one on the same file
    ///   would skip the migration plan and hide each side's changes from the other.
    func attach(_ container: ModelContainer) {
        let store = SyncStore(modelContainer: container)
        let documentsDirectory = documentsDirectory
        services = Services(
            container: container,
            notes: SyncService(store: store, remote: remote, defaults: defaults) { fileName in
                guard let url = LocusRepository.audioURL(for: fileName, in: documentsDirectory) else { return }
                try? FileManager.default.removeItem(at: url)
            },
            audio: AudioSyncService(
                store: store, remote: remote, defaults: defaults, documentsDirectory: documentsDirectory
            )
        )
        observeLocalChanges()
    }

    private var signedInAccount: UUID? {
        if case .signedIn(let authId) = account() { return authId }
        return nil
    }

    // MARK: - Background Task

    /// Must be called before the app finishes launching.
    func registerBackgroundTask() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.taskIdentifier, using: .main) { [weak self] task in
            MainActor.assumeIsolated {
                guard let self else {
                    task.setTaskCompleted(success: false)
                    return
                }
                self.handleBackgroundRefresh(task)
            }
        }
    }

    private func scheduleBackgroundSync() {
        guard scope.syncsNotes else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.taskIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: Self.backgroundInterval)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch BGTaskScheduler.Error.unavailable {
            // Background refresh is off for this app, or this is a simulator.
        } catch {
            CrashReportingService.capture(error, context: ["operation": "schedule_background_sync"])
        }
    }

    private func handleBackgroundRefresh(_ task: BGTask) {
        let work = Task {
            let isFinished = await syncInBackground()
            scheduleBackgroundSync()
            task.setTaskCompleted(success: isFinished)
        }
        task.expirationHandler = { [weak self] in
            work.cancel()
            Task { @MainActor in self?.passTask?.cancel() }
        }
    }

    /// For the background task and silent pushes, which can launch the app.
    func syncInBackground() async -> Bool {
        if account() == .unknown {
            await restoreSession()
        }
        return await performFullSync()
    }

    // MARK: - Triggers

    /// Signing in or out, and the session coming back at launch.
    func accountDidChange() {
        needsAccountRefresh = signedInAccount != nil
        guard signedInAccount != nil else {
            passTask?.cancel()
            setProblem(nil)
            return
        }
        Task { await refreshAccountAndSync() }
    }

    func syncOnForeground() {
        let isRecent = lastPassStart.map { Date().timeIntervalSince($0) < Self.foregroundInterval } ?? false
        guard needsAccountRefresh || !isRecent || problem != nil else { return }
        Task { await refreshAccountAndSync() }
    }

    func connectionDidReturn() {
        requestSync()
    }

    /// A push arrived, or the user asked.
    func requestSync() {
        Task { await refreshAccountAndSync() }
    }

    func tierDidChange() {
        // Bought or lapsed: what counted as too much a moment ago may be fine now.
        setProblem(nil)
        needsAnotherPass = passTask != nil
        Task { await performFullSync() }
    }

    func householdDidChange() {
        needsAnotherPass = passTask != nil
        Task { await performFullSync() }
    }

    /// The app is leaving the screen, perhaps seconds after a note was saved.
    func appDidEnterBackground() {
        scheduleBackgroundSync()
        if localChangeTask != nil {
            localChangeTask?.cancel()
            localChangeTask = nil
            Task { await performFullSync() }
        }
    }

    private func observeLocalChanges() {
        guard changeObserver == nil else { return }
        changeObserver = NotificationCenter.default.addObserver(
            forName: .lociDidChange, object: nil, queue: .main
        ) { [weak self] notification in
            let isFromSync = notification.isFromSync
            MainActor.assumeIsolated {
                if isFromSync {
                    self?.refreshScreens()
                } else {
                    self?.localNotesDidChange()
                }
            }
        }
    }

    /// Notes the screens hold keep their old values until something fetches them again.
    private func refreshScreens() {
        _ = try? services?.container.mainContext.fetch(FetchDescriptor<Locus>())
    }

    private func localNotesDidChange() {
        if passTask != nil {
            needsAnotherPass = true
            return
        }
        // Saving a note posts more than once, for instance when its place name arrives.
        localChangeTask?.cancel()
        localChangeTask = Task { [localChangeDelay] in
            try? await Task.sleep(for: localChangeDelay)
            guard !Task.isCancelled else { return }
            localChangeTask = nil
            await performFullSync()
        }
    }

    // MARK: - Account

    /// A pass loads these too, but free accounts outside a household have no passes, and
    /// this is how a new phone learns that the user is in one.
    private func refreshAccountAndSync() async {
        if let authId = signedInAccount, needsAccountRefresh || profile.hasPendingChanges(for: authId) {
            do {
                let userId = try await profile.refresh(authId: authId).id
                needsAccountRefresh = false
                if scope == .deletions {
                    _ = try await refreshHousehold(userId: userId)
                }
            } catch {
                // Still needed. The next foreground or connection tries again.
                await handle(error)
            }
        }
        await performFullSync()
    }

    private func refreshHousehold(userId: UUID) async throws -> [UUID] {
        isRefreshingHousehold = true
        defer { isRefreshingHousehold = false }
        return try await household.refresh(userId: userId)
    }

    /// Removes notes received from other people once the user is no longer in their household.
    func applyMembership(userId: UUID, householdIds: [UUID]) async throws {
        if !isRefreshingHousehold {
            // The user just left. A pass that is half way could bring notes back.
            passTask?.cancel()
            _ = await passTask?.value
        }
        try await services?.notes.applyMembership(userId: userId, householdIds: householdIds)
    }

    // MARK: - Full Sync

    /// Uploads, then downloads. If a pass is running, waits for that one instead.
    ///
    /// Makes no request when signed out, nor for a free account outside a household unless
    /// a note the server still has was deleted.
    ///
    /// - Returns: Whether a pass ran to the end.
    @discardableResult
    func performFullSync() async -> Bool {
        while let passTask {
            let isFinished = await passTask.value
            // One that was stopped, say by signing out, did not do what was asked here.
            guard passTask.isCancelled else { return isFinished }
            guard !Task.isCancelled else { return false }
        }
        let task = Task { await runPasses() }
        passTask = task
        return await task.value
    }

    private func runPasses() async -> Bool {
        defer { passTask = nil }
        guard let services, let authId = signedInAccount, scope != .none else { return false }
        if scope == .deletions {
            let userId = profile.knownUserId(for: authId)
            guard await services.notes.hasPendingUploads(userId: userId, scope: .deletions) else { return false }
        }

        isSyncing = true
        let assertion = beginBackgroundAssertion()
        defer {
            isSyncing = false
            endBackgroundAssertion(assertion)
        }

        lastPassStart = Date()
        do {
            var remainingPasses = 3
            var hasConfirmedPlan = false
            repeat {
                remainingPasses -= 1
                needsAnotherPass = false
                try await runPass(services, authId: authId)
                if services.notes.problem == .planPending, !hasConfirmedPlan {
                    hasConfirmedPlan = true
                    if await confirmPlan() {
                        needsAnotherPass = true
                    }
                }
                // A refused household means this pass worked with an old list of them.
            } while (needsAnotherPass || services.notes.isMembershipStale) && remainingPasses > 0
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return false }
            await handle(error)
            return false
        }

        let now = Date()
        lastSyncDate = now
        defaults.set(now, forKey: Keys.lastSync)
        setProblem(services.notes.problem ?? services.audio.problem)
        return true
    }

    private func runPass(_ services: Services, authId: UUID) async throws {
        let notes = services.notes
        let audio = services.audio
        notes.beginPass()
        audio.beginPass()

        let userId = try await profile.userId(for: authId)
        let householdIds = try await refreshHousehold(userId: userId)
        // Read only now, because the household decides what a free account syncs.
        let scope = scope

        // The recording first when the note is already there, so that both go in one go.
        try await audio.uploadPendingAudio(userId: userId, scope: scope)
        try await notes.uploadPendingLoci(userId: userId, scope: scope)
        try await notes.downloadRemoteLoci(userId: userId, scope: scope, householdIds: householdIds)

        // Notes that were new above can have their recording now. It adds the storage path
        // to the note, which then has to go up as well.
        try await audio.uploadPendingAudio(userId: userId, scope: scope)
        try await notes.uploadPendingLoci(userId: userId, scope: scope)
        try await notes.announceShares(userId: userId)

        if scope != .deletions {
            try await audio.downloadMissingAudio(userId: userId)
        }
        audioCacheManager.cleanupIfNeeded(modelContext: services.container.mainContext)
    }

    // MARK: - Recordings on demand

    /// Whether a recording that is only on the server can be asked for.
    var canDownloadRecordings: Bool { signedInAccount != nil }

    /// Fetches the recording of a note the user wants to hear.
    ///
    /// - Returns: The file, or nil if there is nothing to fetch.
    func downloadRecording(ofNoteWithID id: UUID) async throws -> URL? {
        guard let services, let authId = signedInAccount else { return nil }
        let userId = try await profile.userId(for: authId)
        return try await services.audio.downloadAudio(ofNoteWithID: id, userId: userId)
    }

    /// Fetches every recording that is not on this phone, archived notes included, so an
    /// export can be complete. Whatever cannot be fetched stays missing.
    func downloadAllRecordings() async {
        guard let services, let authId = signedInAccount else { return }
        do {
            let userId = try await profile.userId(for: authId)
            try await services.audio.downloadMissingAudio(userId: userId, includingArchived: true)
        } catch {
            // The export names the notes whose recording it could not include.
        }
    }

    // MARK: - Problems

    private func handle(_ error: any Error) async {
        let newProblem = SyncProblem(error)
        setProblem(newProblem)
        if newProblem == .server {
            CrashReportingService.capture(error, context: ["operation": "sync"])
        }
        if newProblem == .sessionEnded {
            // Signs out if the session really is over, and refreshes it if not.
            await restoreSession()
        }
    }

    private func setProblem(_ newProblem: SyncProblem?) {
        problem = newProblem
        defaults.set(newProblem?.rawValue, forKey: Keys.problem)
    }

    // MARK: - Account deletion

    /// Stops syncing and forgets how it went. `LocalDataWiper` clears what sync remembers
    /// about the notes, because some of that can belong to another account.
    func forgetEverything() async {
        localChangeTask?.cancel()
        localChangeTask = nil
        needsAccountRefresh = false
        passTask?.cancel()
        _ = await passTask?.value
        defaults.removeObject(forKey: Keys.lastSync)
        lastSyncDate = nil
        setProblem(nil)
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.taskIdentifier)
    }

    // MARK: - Finishing after the app leaves the screen

    private func beginBackgroundAssertion() -> UIBackgroundTaskIdentifier {
        UIApplication.shared.beginBackgroundTask(withName: "Sync") { [weak self] in
            MainActor.assumeIsolated {
                self?.passTask?.cancel()
            }
        }
    }

    private func endBackgroundAssertion(_ identifier: UIBackgroundTaskIdentifier) {
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
    }
}
