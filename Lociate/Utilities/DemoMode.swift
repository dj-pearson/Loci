#if DEBUG
import AVFoundation
import CoreLocation
import Foundation
import RevenueCat
import SwiftData
import SwiftUI

/// Opens the app on one screen, with sample data and without touching the user's store.
///
/// For the screenshots CI takes: `simctl launch <device> app.lociate.ios -demo list`. The
/// screens are the real ones. See `.github/scripts/ios-screenshots.sh`, and LociateUITests
/// for the App Store's. Not in release builds.
///
/// Other launch arguments the screenshots use: `-loci_has_completed_onboarding YES` skips
/// onboarding, `-loci_last_known_tier family` (or `premium`, `free`) sets the plan, which
/// RevenueCat leaves alone in demo mode, and `-demo-dark YES` is dark mode.
@MainActor
enum DemoMode {
    enum Screen: String {
        case map, emptyMap, list, emptyList, detail, sharedDetail, archive, settings
        case otherAccountDetail
        case paywall, record, recording, review, placePin, edit
        case account, household, createHousehold, joinHousehold, alertSettings, securityLog
        case signIn, signUp, checkEmail, onboarding, onboardingLocation, onboardingEnd, locked, recovery
    }

    static let screen = UserDefaults.standard.string(forKey: "demo").flatMap(Screen.init(rawValue:))

    static var isActive: Bool { screen != nil }

    /// `-demo-dark YES` shows the screen in dark mode whatever the device uses. For the
    /// store screenshots LociateUITests takes.
    static let isDark = UserDefaults.standard.bool(forKey: "demo-dark")

    /// Tells the script that the screen shows what it should. The script removes the file.
    static func markReady(_ screen: Screen) {
        try? Data(screen.rawValue.utf8).write(to: URL.temporaryDirectory.appendingPathComponent("demo-ready"))
    }

    /// Locked, and nobody ever identifies themselves.
    static func makeLock() -> BiometricLockService {
        let lock = BiometricLockService(defaults: UserDefaults(suiteName: "demo") ?? .standard, checkOwner: { _ in false })
        lock.isBiometricLockEnabled = true
        lock.lockIfNeeded()
        return lock
    }

    // MARK: - Data

    static func makeContainer() throws -> ModelContainer {
        let container = try ModelContainerConfiguration.preview()
        let context = container.mainContext
        context.insert(user)
        context.insert(household)
        members.forEach(context.insert)
        if screen != .emptyMap, screen != .emptyList {
            if screen == .otherAccountDetail {
                notes[0].ownerUserId = UUID()
            }
            notes.forEach(context.insert)
            context.insert(archivedNote)
        }
        for hours in [2.0, 26, 90] {
            let entry = AuditLogEntry(eventType: hours == 26 ? .signInFailure : .signInSuccess, emailHash: "demo")
            entry.timestamp = Date().addingTimeInterval(-hours * 3600)
            context.insert(entry)
        }
        try context.save()
        attach(container)
        try writeRecording(to: URL.documentsDirectory.appendingPathComponent(recordingName))
        return container
    }

    static let authId = UUID()
    static let user = UserProfile(authId: authId, displayName: "Ana Miller", subscriptionTier: .family)
    static let household = Household(
        name: "Mill Lane 4",
        ownerId: user.id,
        inviteCode: "K7QM2X",
        inviteExpiresAt: Date().addingTimeInterval(47 * 3600)
    )
    static let members = [
        HouseholdMember(householdId: household.id, userId: user.id, displayName: "Ana Miller", role: .owner),
        HouseholdMember(householdId: household.id, userId: UUID(), displayName: "Ben Miller"),
        HouseholdMember(householdId: household.id, userId: UUID(), displayName: "Grandma Ruth"),
    ]

    private static let recordingName = "demo-recording.m4a"

    static let notes: [Locus] = [
        note("Level 3, row F, next to the lift. The ticket is in the glove box.", "Harbour Street Car Park", .parking, 1, 0.0012, -0.0021),
        note("Ask for the table by the window. The dumplings are better than the noodles.", "Golden Lane 14", .food, 5, -0.0018, 0.0014),
        sharedNote,
        note("They restock the bakery shelf at four.", "Corner Market", .shopping, 52, 0.0031, 0.0019),
        note("Quietest between two and four, and the reading room has sockets.", "City Library", .tip, 160, -0.0009, -0.0032),
        note("Loose paving stone by the second lamp post. Mind the pram wheels.", "Station Approach", .warning, 200, -0.0036, -0.0008),
        note("The heron stands under the footbridge before eight.", "Canal Path", .outdoor, 420, 0.0042, -0.0012),
        note("Physio is on the first floor. Bring the referral.", "Park View Clinic", .health, 700, 0.0008, 0.0037),
        note("Use the north entrance, there is never a queue.", "Central Station", .travel, 900, -0.0044, 0.0028),
    ]

    static let sharedNote: Locus = {
        let locus = note("The spare key is behind the third pot, the blue one.", "Mill Lane", .home, 30, 0.0021, 0.0006)
        locus.isShared = true
        locus.householdId = household.id
        locus.createdByName = "Ben Miller"
        locus.ownerUserId = UUID()
        locus.isFromHousehold = true
        return locus
    }()

    static let archivedNote: Locus = {
        let locus = note("Closed for repairs until spring.", "Swimming Pool", .health, 2000, 0.0051, 0.0033)
        locus.isArchived = true
        return locus
    }()

    /// Where the simulator is told it is.
    static let here = CLLocationCoordinate2D(latitude: 51.5072, longitude: -0.1276)

    private static func note(
        _ text: String, _ place: String, _ category: LocusCategory, _ hoursAgo: Double, _ north: Double, _ east: Double
    ) -> Locus {
        let date = Date().addingTimeInterval(-hoursAgo * 3600)
        return Locus(
            latitude: here.latitude + north,
            longitude: here.longitude + east * 1.6,
            locationName: place,
            audioFileURL: recordingName,
            transcription: text,
            category: category,
            createdAt: date,
            updatedAt: date
        )
    }

    /// Four seconds of noise that swells like speech, so the player has something to draw.
    private static func writeRecording(to url: URL) throws {
        try? FileManager.default.removeItem(at: url)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 176_400),
              let samples = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = buffer.frameCapacity
        for index in 0..<Int(buffer.frameLength) {
            let time = Double(index) / 44_100
            let loudness = abs(sin(time * 5.1) * sin(time * 1.7 + 0.4))
            samples[index] = Float(loudness * sin(time * 2 * .pi * 220) * 0.7)
        }
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1,
        ])
        try file.write(from: buffer)
    }

    // MARK: - Services

    private static func attach(_ container: ModelContainer) {
        auth.attach(modelContext: container.mainContext)
        householdViewModel.attach(container.mainContext)
    }

    /// Knows the sample user, so the screens can tell who owns the household.
    static let householdViewModel: HouseholdViewModel = {
        let suite = "demo"
        UserDefaults.standard.removePersistentDomain(forName: suite)
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        let known = ["authId": authId, "userId": user.id]
        defaults.set(try? JSONEncoder().encode(known), forKey: "loci_current_user")
        let viewModel = HouseholdViewModel(profile: ProfileService(defaults: defaults))
        viewModel.signedInAccount = { authId }
        return viewModel
    }()

    static let auth = AuthService(backend: DemoAuthBackend(isSignedIn: screen != .signIn && screen != .signUp))

    /// Knows what the sample user's plan covers. It has no notes to sync, so it asks no server.
    static let syncManager = BackgroundSyncManager(
        account: { auth.accountState }, tier: { user.subscriptionTier }, household: householdViewModel
    )

    /// Example prices. The app itself only ever shows the ones the App Store sends.
    static let plans: [SubscriptionService.Plan] = [
        plan(RevenueCatConfiguration.OfferingID.premiumMonthly, "3.99", .init(value: 1, unit: .month)),
        plan(RevenueCatConfiguration.OfferingID.premiumYearly, "29.99", .init(value: 1, unit: .year)),
        plan(RevenueCatConfiguration.OfferingID.familyMonthly, "5.99", .init(value: 1, unit: .month)),
        plan(RevenueCatConfiguration.OfferingID.familyYearly, "44.99", .init(value: 1, unit: .year)),
    ]

    private static func plan(_ id: String, _ priceText: String, _ period: PlanOffer.Period) -> SubscriptionService.Plan {
        let price = Decimal(string: priceText) ?? 0
        let product = TestStoreProduct(
            localizedTitle: id,
            price: price,
            localizedPriceString: "$\(priceText)",
            productIdentifier: id,
            productType: .autoRenewableSubscription,
            localizedDescription: id
        )
        return SubscriptionService.Plan(
            package: Package(identifier: id, packageType: .custom, storeProduct: product.toStoreProduct(), offeringIdentifier: "demo"),
            offer: PlanOffer(id: id, price: price, priceText: "$\(priceText)", period: period, freeTrial: nil)
        )
    }

    fileprivate static func makeRecorder(in context: ModelContext) -> RecordViewModel {
        RecordViewModel(
            modelContext: context,
            subscriptionService: AppServices.shared.subscriptionService,
            locationService: AppServices.shared.locationService,
            audioService: DemoRecorder(),
            transcriptionService: DemoTranscriber(),
            encryptRecording: { _ in }
        )
    }
}

// MARK: - Screens

/// The screen asked for, opened the way the app opens it.
struct DemoRootView: View {
    let screen: DemoMode.Screen

    @Environment(\.modelContext) private var modelContext
    @Environment(NavigationRouter.self) private var router
    @Environment(LocationService.self) private var locationService
    @Environment(NotificationService.self) private var notificationService
    @State private var recorder: RecordViewModel?
    @State private var onboarding = OnboardingViewModel()
    @State private var settings = SettingsViewModel()
    @State private var isEditing = true

    var body: some View {
        // A stack, because a group without content never runs its task.
        ZStack { content }
            .environment(DemoMode.auth)
            .environment(DemoMode.householdViewModel)
            .environment(DemoMode.syncManager)
            .preferredColorScheme(DemoMode.isDark ? .dark : nil)
            .task {
                await open()
                DemoMode.markReady(screen)
            }
    }

    @ViewBuilder
    private var content: some View {
        switch screen {
        case .map, .emptyMap, .list, .emptyList, .detail, .sharedDetail, .otherAccountDetail,
             .archive, .settings, .paywall:
            ContentView()
        case .record, .recording, .review:
            if let recorder {
                RecordingView(
                    viewModel: recorder,
                    geocodingService: ReverseGeocodingService(),
                    household: DemoMode.household,
                    author: DemoMode.user
                )
            }
        case .placePin:
            PinPlacementView(start: DemoMode.here) { _ in }
        case .edit:
            EditLocusScreen(locus: DemoMode.notes[0], modelContext: modelContext)
        case .account:
            NavigationStack { AccountView() }
        case .household:
            NavigationStack { HouseholdMembersView(viewModel: DemoMode.householdViewModel) }
        case .createHousehold:
            CreateHouseholdView(viewModel: DemoMode.householdViewModel)
        case .joinHousehold:
            JoinHouseholdView(viewModel: DemoMode.householdViewModel)
        case .alertSettings:
            NavigationStack { NotificationPreferencesView(viewModel: settings) }
        case .securityLog:
            NavigationStack { SecurityAuditLogView() }
        case .signIn:
            SignInView()
        case .signUp:
            SignUpView()
        case .checkEmail:
            CheckYourEmailView(email: "ana@example.com", purpose: .confirmEmail) {}
        case .onboarding, .onboardingLocation, .onboardingEnd:
            OnboardingFlowView(
                viewModel: onboarding,
                locationService: locationService,
                notificationService: notificationService
            )
        case .locked:
            // The lock has to cover an open sheet as well.
            ContentView()
                .sheet(isPresented: $isEditing) {
                    EditLocusScreen(locus: DemoMode.notes[0], modelContext: modelContext)
                }
        case .recovery:
            StoreRecoveryView(onRetry: {}, onStartOver: {})
        }
    }

    private func open() async {
        switch screen {
        case .list, .emptyList:
            router.selectedTab = .list
        case .settings:
            router.selectedTab = .settings
        case .archive:
            router.selectedTab = .settings
            router.settingsPath = [.archivedNotes]
        case .detail, .otherAccountDetail:
            router.openNote(idString: DemoMode.notes[0].id.uuidString)
        case .sharedDetail:
            router.openNote(idString: DemoMode.sharedNote.id.uuidString)
        case .paywall:
            router.openPaywall(for: .lociLimit)
        case .onboardingLocation:
            onboarding.currentStep = .locationPermission
        case .onboardingEnd:
            onboarding.currentStep = .firstLocus
        case .record, .recording, .review:
            await openRecorder()
        default:
            break
        }
    }

    private func openRecorder() async {
        let recorder = DemoMode.makeRecorder(in: modelContext)
        self.recorder = recorder
        guard screen != .record else { return }
        try? await Task.sleep(for: .seconds(1))
        await recorder.startRecording()
        // The script fails if it never gets the sign that the screen is ready.
        guard recorder.isRecording else { return await neverReady() }
        guard screen == .review else { return }
        try? await Task.sleep(for: .seconds(1))
        await recorder.stopRecording()
        guard recorder.finishedRecording != nil else { return await neverReady() }
    }

    private func neverReady() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(60))
        }
    }
}

// MARK: - Stand-ins

@MainActor
@Observable
private final class DemoRecorder: AudioRecording {
    @ObservationIgnored var onInterruption: (() -> Void)?

    /// Swells like speech.
    var currentAmplitude: Float {
        let time = Date().timeIntervalSinceReferenceDate
        return Float(0.25 + 0.6 * abs(sin(time * 5.1) * sin(time * 1.7)))
    }

    func requestMicrophonePermission() async -> Bool { true }
    func startRecording() throws -> URL {
        let url = URL.temporaryDirectory.appendingPathComponent("demo-take.m4a")
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.copyItem(
            at: URL.documentsDirectory.appendingPathComponent("demo-recording.m4a"),
            to: url
        )
        return url
    }
    func stopRecording() {}
    func endSession() {}
    func deleteRecording(at url: URL) {}
}

@MainActor
private final class DemoTranscriber: LiveTranscribing {
    private static let text = "The spare key is behind the third pot, the blue one."
    private(set) var transcription = ""
    let isAvailable = true

    func requestTranscriptionPermission() async -> Bool { true }
    func startLiveTranscription(audioEngine: AVAudioEngine) throws { transcription = Self.text }
    func finishLiveTranscription() async -> LiveTranscript { LiveTranscript(text: Self.text, isComplete: true) }
    func cancelLiveTranscription() {}
    func transcribeFile(url: URL) async throws -> String { Self.text }
}

@MainActor
private final class DemoAuthBackend: AuthBackend {
    private struct NotInDemo: Error {}

    let cachedIdentity: AuthIdentity?
    let isSessionStoreLocked = false

    init(isSignedIn: Bool) {
        cachedIdentity = isSignedIn
            ? AuthIdentity(id: DemoMode.authId, email: "ana@example.com", displayName: "Ana Miller")
            : nil
    }

    var events: AsyncStream<(event: AuthBackendEvent, identity: AuthIdentity?)> {
        AsyncStream { $0.yield((.initialSession, cachedIdentity)) }
    }

    private func identity() throws -> AuthIdentity {
        guard let cachedIdentity else { throw NotInDemo() }
        return cachedIdentity
    }

    func validateSession() async throws -> AuthIdentity { try identity() }
    func signIn(email: String, password: String) async throws -> AuthIdentity { try identity() }
    func signInWithApple(idToken: String, nonce: String) async throws -> AuthIdentity { try identity() }
    func signUp(email: String, password: String, displayName: String) async throws -> AuthIdentity? { nil }
    func resendConfirmation(email: String) async throws {}
    func sendPasswordReset(email: String) async throws {}
    func signIn(withLink url: URL) async throws -> AuthIdentity { try identity() }
    func setPassword(_ password: String) async throws {}
    func signOut(onlyThisDevice: Bool) async throws {}
    func deleteAccount(appleAuthorizationCode: String?) async throws {}
}
#endif
