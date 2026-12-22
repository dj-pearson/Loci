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
    @State private var biometricService = BiometricLockService()
    @State private var networkMonitor = NetworkMonitor()
    // US-176: AuthService is required by SignInView / ReAuthView. Previously it
    // was never injected, which meant the (stubbed) Sign In link would have
    // crashed at runtime.
    @State private var authService = AuthService()
    @State private var subscriptionService = SubscriptionService()

    @Environment(\.scenePhase) private var scenePhase

    init() {
        // US-177: Only the minimum required to stand up the main actor + first
        // frame belongs here. Anything that can wait is deferred to `.task` on
        // ContentView so launch-to-interactive is not blocked by SDK network I/O.

        // US-199: first, so a store that will not open is reported, and so is a crash
        // in the deferred launch work. Cheap: no network I/O on this path.
        CrashReportingService.configure()
        BuildSecretsValidator.validate()

        _store = State(initialValue: Self.openStore())
    }

    private static func openStore() -> StoreState {
        do {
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
            ZStack {
                switch store {
                case .ready(let container):
                    mainView(container: container)
                case .failed:
                    StoreRecoveryView(
                        onRetry: { store = Self.openStore() },
                        onStartOver: {
                            try ModelContainerConfiguration.setStoreAside()
                            store = Self.openStore()
                        }
                    )
                }

                // Over both, because the recovery screen can hand out recordings.
                if biometricService.isLocked {
                    BiometricLockView(biometricService: biometricService)
                        .transition(.opacity)
                }

                // US-175: Cover sensitive content (maps, transcripts, location names)
                // whenever the app is not .active so the iOS app switcher snapshot
                // and brief .inactive states (Control Center, Notification Center) do
                // not leak user data.
                if scenePhase != .active {
                    PrivacyScreenOverlay()
                        .transition(.opacity)
                        .ignoresSafeArea()
                }
            }
            .animation(.easeInOut(duration: 0.15), value: biometricService.isLocked)
            .animation(.easeInOut(duration: 0.15), value: scenePhase)
            .onChange(of: scenePhase) { _, newPhase in
                scenePhaseDidChange(to: newPhase)
            }
            .onChange(of: authService.accountState, initial: true) { _, account in
                accountDidChange(to: account)
            }
        }
    }

    private func mainView(container: ModelContainer) -> some View {
        ContentView()
            .environment(navigationRouter)
            .environment(notificationService)
            .environment(locationService)
            .environment(biometricService)
            .environment(networkMonitor)
            .environment(authService)
            .environment(subscriptionService)
            .onOpenURL { url in
                navigationRouter.handleURL(url)
            }
            .onAppear {
                // The audit log first: the profile sync can log to it.
                SecurityAuditLogger.shared.attach(modelContext: container.mainContext)
                authService.attach(modelContext: container.mainContext)
            }
            .modelContainer(container)
    }

    /// Purchases, analytics and crash reports all follow the signed-in account.
    private func accountDidChange(to account: AuthService.AccountState) {
        subscriptionService.setAccount(account)
        switch account {
        case .unknown:
            break
        case .signedOut:
            AnalyticsService.shared.clearUser()
        case .signedIn(let authId):
            AnalyticsService.shared.setUser(id: authId.uuidString)
        }
    }

    private func scenePhaseDidChange(to newPhase: ScenePhase) {
        switch newPhase {
        case .active:
            biometricService.lockIfNeeded()
            // The phone is unlocked now, so items from older versions can move.
            KeychainService.migrateBackgroundItemsIfNeeded()
            subscriptionService.syncIdentity()
            Task { await authService.handleForeground() }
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
            // US-178: Purge any plaintext decrypted audio left in /tmp.
            AudioEncryptionService.cleanupTempFiles()
        default:
            break
        }
    }
}

/// US-175: Full-screen overlay that masks sensitive UI whenever the scene is not
/// .active. Renders a branded blurred surface with the app mark.
private struct PrivacyScreenOverlay: View {
    var body: some View {
        ZStack {
            Rectangle()
                .fill(.ultraThickMaterial)
            VStack(spacing: 12) {
                Image(systemName: "mappin.and.ellipse")
                    .font(.system(size: 44, weight: .semibold))
                    .foregroundStyle(.tint)
                Text("Lociate")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.primary)
            }
        }
        .accessibilityHidden(true)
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
    @Query(filter: #Predicate<Locus> { !$0.isArchived && $0.deletedAt == nil }) private var loci: [Locus]
    @Query private var householdMembers: [HouseholdMember]

    @State private var selectedTab: AppTab = .map
    @State private var mapViewModel: HomeMapViewModel?
    @State private var settingsViewModel = SettingsViewModel()
    @State private var householdViewModel = HouseholdViewModel()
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
            RevenueCatConfiguration.configure()
            // Must follow configure() — SubscriptionService.init deliberately does not
            // touch Purchases.shared, because that traps before configuration.
            subscriptionService.start()
            AnalyticsService.shared.configure()
            AnalyticsService.shared.trackAppLaunch()
            IntegrityCheckService.shared.performChecks()

            Task.detached(priority: .background) {
                AudioEncryptionService.migrateUnencryptedFiles { fileName in
                    RecordingDraftStore().all.contains { $0.fileName == fileName }
                }
            }
        }
    }

    private var mainAppView: some View {
        @Bindable var router = navigationRouter

        return TabView(selection: $selectedTab) {
            // Map Tab
            NavigationStack {
                ZStack(alignment: .top) {
                    if let vm = mapViewModel {
                        HomeMapView(
                            viewModel: vm,
                            navigationRouter: navigationRouter
                        )
                    }

                    if let vm = mapViewModel {
                        CategoryFilterBar(
                            selectedCategories: Bindable(vm).selectedCategories,
                            lociCounts: lociCountsByCategory,
                            showFamilyLoci: hasHousehold ? Bindable(vm).showFamilyLoci : nil
                        )
                        .background(.ultraThinMaterial)
                    }
                }
                .navigationDestination(item: $router.selectedLocusId) { locusId in
                    LocusDeepLinkView(locusId: locusId)
                }
            }
            .tabItem {
                Label(String(localized: "Map"), systemImage: "map.fill")
            }
            .tag(AppTab.map)
            .accessibilityLabel(String(localized: "Map"))
            .accessibilityHint(String(localized: "View voice notes on a map"))

            // List Tab
            NavigationStack {
                if let vm = mapViewModel {
                    LocusListView(
                        viewModel: vm,
                        locationService: locationService,
                        navigationRouter: navigationRouter
                    )
                    .navigationTitle(String(localized: "Loci"))
                    .navigationDestination(item: $router.selectedLocusId) { locusId in
                        LocusDeepLinkView(locusId: locusId)
                    }
                }
            }
            .tabItem {
                Label(String(localized: "List"), systemImage: "list.bullet")
            }
            .tag(AppTab.list)
            .accessibilityLabel(String(localized: "List"))
            .accessibilityHint(String(localized: "Browse voice notes in a list"))

            // Settings Tab
            NavigationStack {
                SettingsView(
                    viewModel: settingsViewModel,
                    householdViewModel: householdViewModel,
                    biometricService: biometricService
                )
            }
            .tabItem {
                Label(String(localized: "Settings"), systemImage: "gearshape.fill")
            }
            .tag(AppTab.settings)
            .accessibilityLabel(String(localized: "Settings"))
            .accessibilityHint(String(localized: "App preferences and account"))
        }
        .symbolRenderingMode(.hierarchical)
        .onAppear {
            if mapViewModel == nil {
                mapViewModel = HomeMapViewModel(locationService: locationService)
            }
            navigationRouter.consumePendingDeepLink()
            audioCacheManager.cleanupIfNeeded(modelContext: modelContext)
        }
    }

    private var hasHousehold: Bool {
        !householdMembers.isEmpty
    }

    private var lociCountsByCategory: [LocusCategory: Int] {
        var counts: [LocusCategory: Int] = [:]
        for locus in loci {
            counts[locus.category, default: 0] += 1
        }
        return counts
    }
}

enum AppTab: Hashable {
    case map
    case list
    case settings
}
