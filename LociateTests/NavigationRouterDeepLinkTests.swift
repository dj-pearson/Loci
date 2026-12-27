import XCTest

@testable import Lociate

/// US-203: the widget emitted `loci://detail/...` URLs and NavigationRouter parsed
/// them, but no URL scheme was registered in Info.plist — so every widget tap and
/// paywall link was a silent no-op. These pin the scheme, host, and path contract
/// that Info.plist, the widget, the AASA file, and the Android validator all share.
final class NavigationRouterDeepLinkTests: XCTestCase {

    private let locusId = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!

    @MainActor
    private func route(_ string: String) -> NavigationRouter {
        let router = NavigationRouter()
        router.mainScreenDidAppear()
        router.handleURL(URL(string: string)!)
        return router
    }

    // MARK: - Custom scheme

    @MainActor
    func testCanonicalSchemeOpensLocus() {
        XCTAssertEqual(route("lociate://locus/\(locusId.uuidString)").mapPath, [.note(locusId)])
    }

    @MainActor
    func testLegacySchemeAndHostStillResolve() {
        // URLs are already baked into installed widgets and delivered notification
        // payloads, so dropping these would break links in the field.
        XCTAssertEqual(route("loci://detail/\(locusId.uuidString)").mapPath, [.note(locusId)])
        XCTAssertEqual(route("loci://locus/\(locusId.uuidString)").mapPath, [.note(locusId)])
    }

    @MainActor
    func testPaywallHostOpensThePlans() {
        XCTAssertEqual(route("lociate://paywall").rootSheet, .paywall(nil))
        XCTAssertEqual(route("loci://paywall").rootSheet, .paywall(nil))
        XCTAssertEqual(route("lociate://paywall/widget").rootSheet, .paywall(.widget))
    }

    // MARK: - Invites

    @MainActor
    func testInviteLinkOpensJoinFamilyWithTheCode() {
        XCTAssertEqual(route("lociate://invite/ab12cd").rootSheet, .joinHousehold(code: "AB12CD"))
        XCTAssertEqual(route("https://lociate.app/invite/AB12CD").rootSheet, .joinHousehold(code: "AB12CD"))
    }

    @MainActor
    func testSomethingThatIsNoInviteCodeIsIgnored() {
        for url in [
            "lociate://invite",
            "lociate://invite/ABC",
            "lociate://invite/ABCDEFG",
            "lociate://invite/AB%20CD",
            "lociate://invite/%C3%84BCDEF",
            "https://lociate.app/invite",
        ] {
            XCTAssertNil(route(url).rootSheet, "\(url) should not open Join Family")
        }
    }

    // MARK: - Universal links

    @MainActor
    func testUniversalLinkPathsMatchTheAssociationFile() {
        // These two prefixes are exactly what the AASA file declares. A path
        // accepted here but absent there would never reach the app.
        for path in ["locus", "open"] {
            XCTAssertEqual(
                route("https://lociate.app/\(path)/\(locusId.uuidString)").mapPath,
                [.note(locusId)],
                "https /\(path)/ should resolve"
            )
        }
    }

    // MARK: - Rejections

    @MainActor
    func testUnknownSchemeIsIgnored() {
        let router = route("evil://locus/\(locusId.uuidString)")
        XCTAssertTrue(router.mapPath.isEmpty)
        XCTAssertNil(router.rootSheet)
    }

    @MainActor
    func testUnknownHostIsIgnored() {
        XCTAssertTrue(route("lociate://admin/\(locusId.uuidString)").mapPath.isEmpty)
    }

    @MainActor
    func testUndeclaredUniversalLinkPathIsIgnored() {
        XCTAssertTrue(route("https://lociate.app/admin/\(locusId.uuidString)").mapPath.isEmpty)
    }

    @MainActor
    func testMalformedIdentifierIsIgnored() {
        for url in [
            "lociate://locus/not-a-uuid",
            "lociate://locus/../../etc/passwd",
            "https://lociate.app/locus/not-a-uuid",
        ] {
            XCTAssertTrue(route(url).mapPath.isEmpty, "\(url) should not resolve")
        }
    }

    @MainActor
    func testUniversalLinkWithNoIdentifierIsIgnored() {
        XCTAssertTrue(route("https://lociate.app/locus").mapPath.isEmpty)
    }

    // MARK: - Where links lead (US-301)

    /// A note opened from a link used to be bound to two tabs at once, and came back
    /// whenever the main screen appeared again.
    @MainActor
    func testANoteOpensOnceOnTheMap() {
        let router = NavigationRouter()
        router.mainScreenDidAppear()
        router.selectedTab = .settings
        router.settingsPath = [.archivedNotes]

        router.openNote(idString: locusId.uuidString)
        router.openNote(idString: locusId.uuidString)

        XCTAssertEqual(router.selectedTab, .map)
        XCTAssertEqual(router.mapPath, [.note(locusId)], "Opening the note on screen again adds nothing")
        XCTAssertTrue(router.listPath.isEmpty)
        XCTAssertEqual(router.settingsPath, [.archivedNotes], "Other tabs stay where they were")

        router.mapPath = []
        router.mainScreenDidAppear()
        XCTAssertTrue(router.mapPath.isEmpty, "Going back does not reopen the note")
    }

    @MainActor
    func testALinkWaitsForTheMainScreen() {
        let router = NavigationRouter()
        NotificationCenter.default.post(
            name: .notificationTappedViewLocus, object: nil, userInfo: ["locusId": locusId.uuidString]
        )
        XCTAssertTrue(router.mapPath.isEmpty)

        router.mainScreenDidAppear()
        XCTAssertEqual(router.mapPath, [.note(locusId)])
    }

    @MainActor
    func testAddNoteOpensTheRecorderAtTheNote() {
        let router = NavigationRouter()
        router.mainScreenDidAppear()
        router.mapPath = [.note(UUID())]
        NotificationCenter.default.post(
            name: .notificationTappedAddNote, object: nil, userInfo: ["locusId": locusId.uuidString]
        )
        XCTAssertEqual(router.recordRequest, .atNote(locusId))
        XCTAssertTrue(router.mapPath.isEmpty)

        router.finishRecordRequest()
        XCTAssertNil(router.recordRequest)
    }

    @MainActor
    func testAnOpenSheetClosesForALink() {
        let router = NavigationRouter()
        router.mainScreenDidAppear()
        let sheet = UUID()
        router.sheetDidOpen(sheet, hasUnsavedWork: false)

        router.openNote(idString: locusId.uuidString)
        XCTAssertEqual(router.sheetToClose, sheet)
        XCTAssertTrue(router.mapPath.isEmpty, "The sheet has to be gone first")

        router.sheetDidClose(sheet)
        XCTAssertNil(router.sheetToClose)
        XCTAssertEqual(router.mapPath, [.note(locusId)])
    }

    @MainActor
    func testUnsavedWorkIsNotLostToALink() {
        let router = NavigationRouter()
        router.mainScreenDidAppear()
        let sheet = UUID()
        router.sheetDidOpen(sheet, hasUnsavedWork: true)

        router.openNote(idString: locusId.uuidString)
        XCTAssertNil(router.sheetToClose)
        XCTAssertTrue(router.mapPath.isEmpty)

        router.sheetDidChange(sheet, hasUnsavedWork: false)
        XCTAssertEqual(router.sheetToClose, sheet, "Saved, so it can close now")
        router.sheetDidClose(sheet)
        XCTAssertEqual(router.mapPath, [.note(locusId)])
    }

    // MARK: - Info.plist contract

    func testRegisteredURLSchemesCoverEveryEmittedScheme() {
        // The registration is what was missing entirely; without it the parsing
        // above is unreachable at runtime.
        let types = Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]]
        let schemes = Set(
            (types ?? []).flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
        )
        XCTAssertTrue(schemes.contains("lociate"), "canonical scheme must be registered")
        XCTAssertTrue(schemes.contains("loci"), "legacy scheme must stay registered")
    }
}
