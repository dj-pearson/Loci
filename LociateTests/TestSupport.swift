import Foundation
import SwiftData
import XCTest

@testable import Lociate

extension TestSupport {
    static func makeContainer() throws -> ModelContainer {
        try ModelContainer(
            for: ModelContainerConfiguration.schema,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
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
