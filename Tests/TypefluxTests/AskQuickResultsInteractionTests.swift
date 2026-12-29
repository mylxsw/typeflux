import TypefluxMediaProtocol
import AppKit
import Testing
@testable import Typeflux

@Suite(.serialized, .exclusiveUIState)
@MainActor
struct AskQuickResultsInteractionTests {
    static let returnKey: UInt16 = 36, tab: UInt16 = 48, escape: UInt16 = 53, down: UInt16 = 125, up: UInt16 = 126

    func withPasteboard(_ body: (NSPasteboard) async throws -> Void) async throws {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("ask.quick.interaction.\(UUID().uuidString)"))
        let previous = AskQuickResults.pasteboard
        let previousLanguage = AppLocalization.shared.language
        AskQuickResults.pasteboard = pasteboard
        AppLocalization.shared.setLanguage(.english)
        defer {
            AskQuickResults.pasteboard = previous
            AppLocalization.shared.setLanguage(previousLanguage)
            pasteboard.releaseGlobally()
        }
        try await body(pasteboard)
    }

    @Test func refreshingAppsFollowsTheSetting() throws {
        let fixture = try AskTestFixture()
        defer { fixture.model.resetSession() }
        let apps = AskTestAppIndex([])
        fixture.model.appIndex = apps
        fixture.model.refreshQuickApps()
        #expect(apps.refreshes == 1)
        fixture.model.modelLibrary.settings.askQuickAppSearchEnabled = false
        fixture.model.refreshQuickApps()
        #expect(apps.refreshes == 1)
    }
}
