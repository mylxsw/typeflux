import AppKit
import SwiftUI
import Testing
@testable import Typeflux

@Suite("Ask launcher position settings", .exclusiveUIState)
@MainActor
struct AskLauncherPositionSettingsTests {
    @MainActor
    private final class InputSourceProbe: AskLauncherInputSourceListing {
        var calls = 0

        func availableSources() -> [AskLauncherInputSource] {
            calls += 1
            return []
        }
    }

    private func store() throws -> SettingsStore {
        SettingsStore(defaults: try #require(UserDefaults(suiteName: "AskLauncherPosition-\(UUID().uuidString)")))
    }

    @Test func opensCentredWithNothingRememberedByDefault() throws {
        let settings = try store()
        #expect(settings.askLauncherPosition == .center)
        #expect(settings.askLauncherAnchors.isEmpty)
    }

    @Test func remembersPositionsPerDisplay() throws {
        let settings = try store()
        settings.askLauncherPosition = .lastPosition
        settings.askLauncherAnchors["built-in"] = .init(left: 40, fromTop: 120)
        settings.askLauncherAnchors["external"] = .init(left: 900, fromTop: 30)
        let reloaded = SettingsStore(defaults: settings.defaults)
        #expect(reloaded.askLauncherPosition == .lastPosition)
        #expect(reloaded.askLauncherAnchors["built-in"] == .init(left: 40, fromTop: 120))
        #expect(reloaded.askLauncherAnchors["external"] == .init(left: 900, fromTop: 30))

        reloaded.askLauncherAnchors["external"] = nil
        #expect(Array(reloaded.askLauncherAnchors.keys) == ["built-in"])
        reloaded.askLauncherAnchors = [:]
        #expect(reloaded.defaults.object(forKey: "ask.launcher.anchors") == nil)
    }

    @Test func choosingCentreForgetsRememberedPositions() throws {
        let settings = try store()
        settings.askLauncherPosition = .lastPosition
        settings.askLauncherAnchors["built-in"] = .init(left: 40, fromTop: 120)
        settings.askLauncherPosition = .center
        #expect(settings.askLauncherAnchors.isEmpty)
    }

    @Test func unreadableValuesFallBackToTheDefaults() throws {
        let settings = try store()
        settings.defaults.set("sideways", forKey: "ask.launcher.position")
        settings.defaults.set(Data("not json".utf8), forKey: "ask.launcher.anchors")
        #expect(settings.askLauncherPosition == .center)
        #expect(settings.askLauncherAnchors.isEmpty)
    }

    @Test func launcherGeneralPaneChangesThePosition() throws {
        let settings = try store()
        let view = LauncherSettingsView(settings: settings)

        view.setLauncherPosition(.lastPosition)
        #expect(settings.askLauncherPosition == .lastPosition)
        // The launcher is moved while the page is open; choosing centre forgets it.
        settings.askLauncherAnchors["built-in"] = .init(left: 10, fromTop: 10)
        view.setLauncherPosition(.center)
        #expect(settings.askLauncherPosition == .center)
        #expect(settings.askLauncherAnchors.isEmpty)
    }

    @Test func otherLauncherPanesDoNotEnumerateInputSources() async throws {
        try await SettingsBehaviorTestSupport.withFixture { settings in
            let probe = InputSourceProbe()
            try await SettingsBehaviorTestSupport.withWindow(
                LauncherSettingsView(settings: settings, pane: .keywords, inputSources: probe),
                width: 900, height: 700
            ) { window, _ in
                try await SettingsBehaviorTestSupport.wait {
                    SettingsBehaviorTestSupport.contains(LauncherSettingsPane.keywords.title, in: window)
                }
                #expect(probe.calls == 0)
            }
            try await SettingsBehaviorTestSupport.withWindow(
                LauncherSettingsView(settings: settings, pane: .basics, inputSources: probe),
                width: 900, height: 700
            ) { window, _ in
                try await SettingsBehaviorTestSupport.wait {
                    SettingsBehaviorTestSupport.contains(L("launcher.inputSource.title"), in: window)
                }
                #expect(probe.calls == 1)
            }
        }
    }

}

private final class LauncherPositionHistoryStore: HistoryStore {
    func save(record _: HistoryRecord) {}
    func list() -> [HistoryRecord] { [] }
    func list(limit _: Int, offset _: Int, searchQuery _: String?) -> [HistoryRecord] { [] }
    func record(id _: UUID) -> HistoryRecord? { nil }
    func delete(id _: UUID) {}
    func purge(olderThanDays _: Int) {}
    func clear() {}
    func exportMarkdown() throws -> URL { URL(fileURLWithPath: "/tmp/typeflux-launcher-position-history.md") }
}
