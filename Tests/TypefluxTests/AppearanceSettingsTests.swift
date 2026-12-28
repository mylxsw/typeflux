import AppKit
import SwiftUI
import Testing
@testable import Typeflux

@Suite(.serialized, .exclusiveUIState)
@MainActor
struct AppearanceSettingsTests {
    private typealias UI = SettingsBehaviorTestSupport

    private func withModel(_ check: (SettingsStore, StudioViewModel) async throws -> Void) async throws {
        try await UI.withFixture { settings in
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let model = StudioViewModel(settingsStore: settings, historyStore: SQLiteHistoryStore(baseDir: root),
                                        initialSection: .settings,
                                        modelLibrary: AskModelLibrary(
                                            defaults: settings.defaults,
                                            automaticallyLoadsCatalog: false
                                        ))
            try await check(settings, model)
        }
    }

    @Test func `legacy defaults load without a migration`() async throws {
        try await withModel { settings, _ in
            settings.defaults.set("simple", forKey: "ask.launcher.windowMode")
            settings.defaults.set("dark", forKey: "ui.appearance")
            settings.defaults.set("classic", forKey: "ui.overlayStyle")
            settings.defaults.set(0.36, forKey: "ui.liquidGlassIntensity")
            settings.defaults.set("ja", forKey: "ui.language")
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let model = StudioViewModel(settingsStore: settings, historyStore: SQLiteHistoryStore(baseDir: root),
                                        initialSection: .settings,
                                        modelLibrary: AskModelLibrary(
                                            defaults: settings.defaults,
                                            automaticallyLoadsCatalog: false
                                        ))
            #expect(model.launcherWindowMode == .simple)
            #expect(model.appearanceMode == .dark)
            #expect(model.interfaceStyle == .classic)
            #expect(model.liquidGlassIntensity == 0.36)
            #expect(model.appLanguage == .japanese)
        }
    }
}
