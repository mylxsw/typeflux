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

}
