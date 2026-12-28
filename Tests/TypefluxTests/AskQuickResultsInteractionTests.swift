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

    @Test func coldAppScanPreparesIconsBeforeTheLauncherWindowExists() async throws {
        let fixture = try AskTestFixture()
        defer { fixture.model.resetSession() }
        let apps = AskTestAppIndex([])
        fixture.model.appIndex = apps
        fixture.model.refreshQuickApps()
        let app = AskAppEntry(name: "Finder", url: URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"),
                              bundleID: "com.apple.finder", names: [])
        let icon = MediaNativeIcon(kind: .file, value: app.url.path)
        apps.entries = [app]
        #expect(fixture.model.launcherIconCache.cached(icon) == nil)
        NotificationCenter.default.post(name: AskAppIndex.didChange, object: apps)
        for _ in 0..<100 where fixture.model.launcherIconCache.cached(icon) == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(fixture.model.launcherIconCache.cached(icon) != nil)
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
