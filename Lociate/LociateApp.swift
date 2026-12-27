import SwiftData
import SwiftUI

@main
struct LociateApp: App {
    /// Either the notes opened, or the recovery screen is shown.
    private enum StoreState {
        case ready(ModelContainer)
        case failed
    }

    @State private var store: StoreState

    // US-195: required for the APNs device-token callbacks — SwiftUI exposes no
    // equivalent hook, so without this adaptor no push token is ever received.
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    @State private var navigationRouter = NavigationRouter()
    // Owned by AppServices, because alerts need them on launches that show no screen.
    @State private var notificationService = AppServices.shared.notificationService
    @State private var locationService = AppServices.shared.locationService
    @State private var biometricService = Self.makeLock()
    @State private var privacyShield = PrivacyShield()
    @State private var networkMonitor = AppServices.shared.networkMonitor
    @State private var authService = AppServices.shared.authService
    @State private var subscriptionService = AppServices.shared.subscriptionService
    @State private var householdViewModel = AppServices.shared.householdViewModel
    @State private var syncManager = AppServices.shared.syncManager

    @Environment(\.scenePhase) private var scenePhase

    init() {
        // US-177: Only the minimum required to stand up the main actor + first
        // frame belongs here. Anything that can wait is deferred to `.task` on
        // ContentView so launch-to-interactive is not blocked by SDK network I/O.

        // US-199: first, so a store that will not open is reported, and so is a crash
        // in the deferred launch work. Cheap: no network I/O on this path.
        CrashReportingService.configure()
        BuildSecretsValidator.validate()

        AppAppearance.apply()

        _store = State(initialValue: Self.openStore())
    }

    private static func makeLock() -> BiometricLockService {
        #if DEBUG
        if DemoMode.screen == .locked { return DemoMode.makeLock() }
        #endif
        return BiometricLockService()
    }

    private static func openStore() -> StoreState {
        do {
            #if DEBUG
            if DemoMode.isActive {
                return .ready(try DemoMode.makeContainer())
            }
            #endif
            let container = try ModelContainerConfiguration.production()
            // Not left to a view: iOS launches the app without one to deliver an alert.
            AppServices.shared.attach(container)
            return .ready(container)
        } catch {
            CrashReportingService.capture(error, context: ["operation": "open_store"])
            return .failed
        }
    }

    var body: some Scene {
        WindowGroup {
            Group {
                switch store {
                case .ready(let container):
                    mainView(container: container)
                case .failed:
                    StoreRecoveryView(
                        onRetry: { store = Self.openStore() },
                        onStartOver: {
                            try ModelContainerConfiguration.setStoreAside()
                            // The new store is empty, so sync has to fetch everything again.
                            SyncStateStore().reset()
                            store = Self.openStore()
                        }
                    )
                }
            }
            .tint(Palette.brand)
            .onAppear(perform: updateShield)
            .onChange(of: biometricService.isLocked, updateShield)
            .onChange(of: scenePhase) { _, newPhase in
                scenePhaseDidChange(to: newPhase)
                privacyShield.update(phase: newPhase, lock: biometricService)
            }
        }
    }

    /// Covers both screens, because the recovery screen can hand out recordings.
    private func updateShield() {
        privacyShield.update(phase: scenePhase, lock: biometricService)
    }

    private func mainView(container: ModelContainer) -> some View {
        rootView
            .environment(navigationRouter)
            .environment(notificationService)
            .environment(locationService)
            .environment(biometricService)
            .environment(networkMonitor)
            .environment(authService)
            .environment(subscriptionService)
            .environment(householdViewModel)
            .environment(syncManager)
            .onOpenURL { url in
                guard AccountLink.isCallback(url) else {
                    navigationRouter.handleURL(url)
                    return
                }
                Task {
                    navigationRouter.openAccountLink(await authService.handleAccountLink(url))
                }
            }
            .modelContainer(container)
    }

    @ViewBuilder
    private var rootView: some View {
        #if DEBUG
        if let screen = DemoMode.screen {
            DemoRootView(screen: screen)
        } else {
            ContentView()
        }
        #else
        ContentView()
        #endif
    }

    private func scenePhaseDidChange(to newPhase: ScenePhase) {
        switch newPhase {
        case .active:
            biometricService.lockIfNeeded()
            // The phone is unlocked now, so items from older versions can move.
            KeychainService.migrateBackgroundItemsIfNeeded()
            subscriptionService.syncIdentity()
            Task {
                // First, because it signs out after too long away.
                await authService.handleForeground()
                syncManager.syncOnForeground()
            }
            Task {
                await notificationService.checkAuthorizationStatus()
                // US-195: register once permission exists, and flush any
                // token that could not be persisted earlier (offline, or
                // obtained before the user signed in).
                PushRegistrationService.shared
                    .registerIfAuthorized(isAuthorized: notificationService.isAuthorized)
                await PushRegistrationService.shared.syncPendingToken()
            }
        case .background:
            biometricService.recordBackgroundTransition()
            // US-178: Purge plaintext decrypted audio left in /tmp. Copies still in use
            // (playback, a draft's transcription, sharing) are released by their holders.
            AudioEncryptionService.cleanupUnleasedTempFiles()
            syncManager.appDidEnterBackground()
        default:
            break
        }
    }
}

struct ContentView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(NavigationRouter.self) private var navigationRouter
    @Environment(LocationService.self) private var locationService
    @Environment(NotificationService.self) private var notificationService
    @Environment(BiometricLockService.self) private var biometricService
    // Needed by the deferred launch task, which calls start() once RevenueCat is
    // configured. LociateApp owns the instance and injects it above.
    @Environment(SubscriptionService.self) private var subscriptionService
    @Environment(HouseholdViewModel.self) private var householdViewModel

    @State private var mapViewModel: HomeMapViewModel?
    @State private var settingsViewModel = SettingsViewModel()
    @State private var audioCacheManager = AudioCacheManager()
    @State private var onboardingViewModel = OnboardingViewModel()

    var body: some View {
        Group {
            if !onboardingViewModel.hasCompletedOnboarding {
                OnboardingFlowView(
                    viewModel: onboardingViewModel,
                    locationService: locationService,
                    notificationService: notificationService
                )
            } else {
                VStack(spacing: 0) {
                    // US-148: Show integrity warning banner if device is compromised
                    IntegrityWarningBanner(issues: IntegrityCheckService.shared.detectedIssues)

                    mainAppView
                }
            }
        }
        // US-177: Deferred launch work — runs after the first frame so
        // RevenueCat, Analytics, and integrity checks never block startup.
        .task(priority: .utility) {
            #if DEBUG
            // Sample screens keep the plan they were launched with (-loci_last_known_tier)
            // and DemoMode's prices. RevenueCat would replace the plan, and they send no
            // analytics.
            if DemoMode.isActive { return }
            #endif
            // Must follow configure() — SubscriptionService.init deliberately does not
            // touch Purchases.shared, because that traps before configuration.
            if RevenueCatConfiguration.configure() {
                subscriptionService.start()
            } else {
                subscriptionService.markStoreUnavailable()
            }
            AnalyticsService.shared.configure()
            AnalyticsService.shared.trackAppLaunch()
            IntegrityCheckService.shared.performChecks()

            Task.detached(priority: .background) {
                // Left behind if the app was closed while sharing an export.
                DataExportService().deleteExports()
                AudioEncryptionService.migrateUnencryptedFiles { fileName in
                    RecordingDraftStore().all.contains { $0.fileName == fileName }
                }
            }
        }
    }

    private var mainAppView: some View {
        @Bindable var router = navigationRouter

        return TabView(selection: $router.selectedTab) {
            // Map Tab
            NavigationStack(path: $router.mapPath) {
                Group {
                    if let vm = mapViewModel {
                        HomeMapView(
                            viewModel: vm,
                            navigationRouter: navigationRouter
                        )
                    }
                }
                .toolbar(.hidden, for: .navigationBar)
                .appRoutes()
            }
            .tabItem {
                Label(String(localized: "Map"), systemImage: "map.fill")
            }
            .tag(AppTab.map)
            .accessibilityLabel(String(localized: "Map"))
            .accessibilityHint(String(localized: "View voice notes on a map"))

            // List Tab
            NavigationStack(path: $router.listPath) {
                if let vm = mapViewModel {
                    LocusListView(
                        viewModel: vm,
                        locationService: locationService,
                        navigationRouter: navigationRouter
                    )
                    .navigationTitle(String(localized: "Notes"))
                    .appRoutes()
                }
            }
            .tabItem {
                Label(String(localized: "List"), systemImage: "list.bullet")
            }
            .tag(AppTab.list)
            .accessibilityLabel(String(localized: "List"))
            .accessibilityHint(String(localized: "Browse voice notes in a list"))

            // Settings Tab
            NavigationStack(path: $router.settingsPath) {
                SettingsView(
                    viewModel: settingsViewModel,
                    householdViewModel: householdViewModel,
                    biometricService: biometricService
                )
                .appRoutes()
            }
            .tabItem {
                Label(String(localized: "Settings"), systemImage: "gearshape.fill")
            }
            .tag(AppTab.settings)
            .accessibilityLabel(String(localized: "Settings"))
            .accessibilityHint(String(localized: "App preferences and account"))
        }
        .sheet(item: $router.rootSheet) { sheet in
            switch sheet {
            case .paywall(let feature):
                PaywallView(subscriptionService: subscriptionService, blockedFeature: feature)
            case .accountLink(let outcome):
                AccountLinkView(outcome: outcome)
            case .joinHousehold(let code):
                if IntegrityCheckService.shared.shouldBlockSensitiveOperations {
                    // US-184: the same refusal Settings shows on a compromised device.
                    Notice(
                        systemImage: "exclamationmark.shield.fill",
                        text: String(localized: "Family sharing disabled on this device.")
                    )
                    .padding(Space.md)
                    .presentationDetents([.medium])
                } else {
                    JoinHouseholdView(viewModel: householdViewModel, code: code)
                }
            }
        }
        .onAppear {
            if mapViewModel == nil {
                mapViewModel = HomeMapViewModel(locationService: locationService)
            }
            navigationRouter.mainScreenDidAppear()
            audioCacheManager.cleanupIfNeeded(modelContext: modelContext)
        }
    }
}

private extension View {
    /// The screens every tab can push. Goes on the root of its navigation stack.
    func appRoutes() -> some View {
        navigationDestination(for: AppRoute.self) { route in
            switch route {
            case .note(let id):
                LocusDeepLinkView(locusId: id)
                    .id(id)
            case .archivedNotes:
                ArchivedNotesView()
            }
        }
    }
}
