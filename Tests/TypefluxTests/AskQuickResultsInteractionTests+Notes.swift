import AppKit
import Foundation
import Testing
@testable import Typeflux

extension AskQuickResultsInteractionTests {
    static let oKey: UInt16 = 31

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0 ..< 1000 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
        #expect(condition(), "timed out")
    }
}
