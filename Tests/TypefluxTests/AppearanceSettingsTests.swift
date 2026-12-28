import AppKit
import SwiftUI
import Testing
@testable import Typeflux

@Suite(.serialized, .exclusiveUIState)
@MainActor
struct AppearanceSettingsTests {
    private typealias UI = SettingsBehaviorTestSupport

    private func readyButton(_ label: String, in host: NSView) async throws -> SettingsBehaviorTestSupport.Element {
        try await UI.wait {
            host.layoutSubtreeIfNeeded()
            return UI.elements(in: host).contains { $0.role == NSAccessibility.Role.button.rawValue && $0.label == label }
        }
        return try UI.button(label, in: host)
    }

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

    @Test func `settings navigation separates appearance from general and launcher`() async throws {
        try await withModel { settings, model in
            for width in [720.0, 1100.0, 1280.0] {
                try await UI.withWindow(StudioView(viewModel: model), width: width, height: 1000) { _, host in
                    try await UI.wait { UI.contains(L("settings.launchAtLogin.title"), in: host) }
                    #expect(!UI.contains(L("settings.interfaceStyle.title"), in: host))
                    let general = try UI.button(AppSettingsPane.general.title, in: host)
                    let appearance = try UI.button(AppSettingsPane.appearance.title, in: host)
                    #expect(abs(general.frame.midY - appearance.frame.midY) < 1)
                    #expect(appearance.frame.minX > general.frame.maxX)
                    let launchLabel = try #require(UI.elements(in: host).first {
                        $0.text == L("settings.launchAtLogin.title")
                    })
                    #expect(launchLabel.frame.minX - general.frame.minX < SettingsPaneMetrics.listWidth)
                    try UI.snapshot(host, name: "settings-tabs-general-\(Int(width))")
                    try appearance.press()
                    try await UI.wait { UI.contains(L("settings.interfaceStyle.title"), in: host) }
                    #expect(!UI.contains(L("settings.launchAtLogin.title"), in: host))
                    #expect(UI.contains(L("ask.settings.windowMode.title"), in: host))
                    try UI.snapshot(host, name: "settings-tabs-appearance-\(Int(width))")
                    try UI.button(AppSettingsPane.general.title, in: host).press()
                    try await UI.wait { UI.contains(L("settings.launchAtLogin.title"), in: host) }
                }
            }
            try await UI.withWindow(LauncherSettingsView(settings: settings)) { _, host in
                #expect(!UI.contains(L("ask.settings.windowMode.title"), in: host))
                #expect(UI.contains(L("ask.settings.quick.calculator.title"), in: host))
            }
        }
    }

    @Test func `rendered choices persist and restore the hidden glass value`() async throws {
        try await withModel { settings, model in
            model.setLiquidGlassIntensity(0.82)
            try await UI.withWindow(AppearanceSettingsView(viewModel: model), width: 574, height: 2000) { _, host in
                #expect(!UI.contains(L("settings.appIcon.note"), in: host))
                let texts = UI.elements(in: host).filter { $0.role == NSAccessibility.Role.staticText.rawValue }
                let iconTitle = try #require(texts.first { $0.text == L("settings.appIcon.title") })
                let languageTitle = try #require(texts.first { $0.text == L("settings.language.title") })
                #expect(iconTitle.frame.maxY < languageTitle.frame.minY)
                for style in AppIconStyle.allCases {
                    #expect(AppIconController.image(for: style) != nil)
                    #expect(!texts.contains { $0.text == style.displayName })
                    let button = try await readyButton(style.displayName, in: host)
                    #expect(button.frame.width <= 90)
                    #expect(button.frame.height <= 90)
                    try button.press()
                    #expect(settings.appIconStyle == style)
                    #expect(model.appIconStyle == style)
                }
                for appearance in AppearanceMode.allCases {
                    try await readyButton(appearance.displayName, in: host).press()
                    #expect(settings.appearanceMode == appearance)
                    #expect(model.appearanceMode == appearance)
                }
                for style in InterfaceStyle.allCases {
                    try await readyButton(style.displayName, in: host).press()
                    try await UI.wait { hasSlider(host) == style.usesGlass }
                    #expect(settings.interfaceStyle == style)
                    #expect(model.liquidGlassIntensity == 0.82)
                }
                for mode in AskLauncherWindowMode.allCases {
                    try await readyButton(mode.title, in: host).press()
                    #expect(settings.askLauncherWindowMode == mode)
                    #expect(model.launcherWindowMode == mode)
                }
                model.setAppLanguage(.simplifiedChinese)
                try await UI.wait { UI.contains("界面语言", in: host) }
                #expect(settings.appLanguage == .simplifiedChinese)
                #expect(!UI.contains(L("settings.appearance.subtitle"), in: host))
                #expect(!UI.contains(L("settings.glassIntensity.subtitle"), in: host))
            }
            let restored = SettingsStore(defaults: settings.defaults)
            #expect(restored.liquidGlassIntensity == 0.82)
            #expect(restored.askLauncherWindowMode == model.launcherWindowMode)
            #expect(restored.appLanguage == model.appLanguage)
            #expect(restored.appearanceMode == model.appearanceMode)
            #expect(restored.appIconStyle == model.appIconStyle)
        }
    }

    @Test func `violet infinity can be selected and restored from appearance settings`() async throws {
        let previousIcon = NSApplication.shared.applicationIconImage
        defer { NSApp.applicationIconImage = previousIcon }
        try await withModel { settings, model in
            model.setAppLanguage(.simplifiedChinese)
            try await UI.withWindow(AppearanceSettingsView(viewModel: model), width: 574, height: 1100) { _, host in
                try UI.button("紫芯无限", in: host).press()
                #expect(settings.appIconStyle == .violetInfinity)
                #expect(model.appIconStyle == .violetInfinity)
                #expect(SettingsStore(defaults: settings.defaults).appIconStyle == .violetInfinity)
                #expect(AppIconController.apply(.violetInfinity))
                #expect(NSApp.applicationIconImage != nil)
                try UI.snapshot(host, name: "appearance-violet-infinity")
                try UI.button(AppIconStyle.glassFrosted.displayName, in: host).press()
                #expect(settings.appIconStyle == .glassFrosted)
            }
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

    @Test func `accessibility restrictions disable glass adjustment and explain why`() async throws {
        try await withModel { _, model in
            for restricted in [false, true] {
                let view = LiquidGlassIntensityControl(
                    value: Binding(get: { model.liquidGlassIntensity }, set: model.setLiquidGlassIntensity),
                    accessibilityOverride: restricted
                )
                try await UI.withWindow(view, width: 574, height: 1000) { _, host in
                    let slider = try #require(UI.elements(in: host).first {
                        $0.value("accessibilityIdentifier") as? String == "settings.liquidGlassIntensity.slider"
                    })
                    #expect(slider.value("isAccessibilityEnabled") as? Bool == !restricted)
                    #expect(UI.contains(L("settings.glassIntensity.accessibility"), in: host) == restricted)
                }
            }
        }
    }

    private func hasSlider(_ host: NSView) -> Bool {
        UI.elements(in: host).contains {
            $0.value("accessibilityIdentifier") as? String == "settings.liquidGlassIntensity.slider"
        }
    }
}
