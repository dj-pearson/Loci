import Foundation
import SwiftData
import XCTest

@testable import Lociate

/// A Keychain in memory. Individual calls can be made to fail, and it can be "locked".
final class FakeKeychain: KeychainBackend, @unchecked Sendable {
    struct Item: Equatable {
        var data: Data
        var accessibility: KeychainAccessibility
    }

    var items: [KeychainItemID: Item] = [:]
    var addStatus: Int32?
    var updateStatus: Int32?
    var isLocked = false
    private(set) var deleteCount = 0

    func add(_ id: KeychainItemID, data: Data, accessibility: KeychainAccessibility) -> Int32 {
        if let addStatus { return addStatus }
        guard items[id] == nil else { return KeychainStatus.duplicateItem }
        items[id] = Item(data: data, accessibility: accessibility)
        return KeychainStatus.success
    }

    func update(_ id: KeychainItemID, data: Data?, accessibility: KeychainAccessibility) -> Int32 {
        if let updateStatus { return updateStatus }
        let matches = items.keys.filter { self.matches($0, query: id) }
        guard !matches.isEmpty else { return KeychainStatus.itemNotFound }
        if isLocked { return KeychainStatus.interactionNotAllowed }
        for key in matches {
            items[key]?.accessibility = accessibility
            if let data { items[key]?.data = data }
        }
        return KeychainStatus.success
    }

    func read(_ id: KeychainItemID) -> (status: Int32, data: Data?) {
        guard let match = items.first(where: { matches($0.key, query: id) }) else {
            return (KeychainStatus.itemNotFound, nil)
        }
        if isLocked && match.value.accessibility == .whenUnlocked {
            return (KeychainStatus.interactionNotAllowed, nil)
        }
        return (KeychainStatus.success, match.value.data)
    }

    func delete(_ id: KeychainItemID) -> Int32 {
        deleteCount += 1
        return items.removeValue(forKey: id) == nil ? KeychainStatus.itemNotFound : KeychainStatus.success
    }

    private func matches(_ item: KeychainItemID, query: KeychainItemID) -> Bool {
        (query.service == nil || query.service == item.service)
            && (query.account == nil || query.account == item.account)
    }
}

struct TestFailure: Error {}

enum TestSupport {
    static func makeContainer() throws -> ModelContainer {
        try ModelContainer(
            for: ModelContainerConfiguration.schema,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
    }

    /// A UserDefaults of its own, so tests do not see each other or the app.
    static func makeDefaults() throws -> UserDefaults {
        try XCTUnwrap(UserDefaults(suiteName: "tests-\(UUID().uuidString)"))
    }

    static func makeDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Lets pending main-actor work run until `condition` holds, for at most 5 seconds.
    @MainActor
    static func wait(
        for condition: @MainActor () -> Bool,
        _ message: String = "Condition was never met",
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail(message, file: file, line: line)
    }
}
