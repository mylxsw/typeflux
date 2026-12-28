import AppKit
import Combine
import SwiftUI
import Testing
@testable import Typeflux

@Suite("Liquid Glass intensity", .serialized, .exclusiveUIState)
@MainActor
struct LiquidGlassIntensityTests {
    @Test func `stored intensity is bounded and survives style changes`() throws {
        let defaults = try #require(UserDefaults(suiteName: "glass-intensity-" + UUID().uuidString))
        let settings = SettingsStore(defaults: defaults)
        #expect(settings.liquidGlassIntensity == 0.9)
        #expect(LiquidGlassIntensity().value == 0.9)
        settings.liquidGlassIntensity = 0.8
        settings.interfaceStyle = .classic
        #expect(SettingsStore(defaults: defaults).liquidGlassIntensity == 0.8)
        settings.interfaceStyle = .liquidGlass
        #expect(settings.liquidGlassIntensity == 0.8)
        for (input, expected) in [
            (Double(-1), 0.0),
            (2.0, 1.0),
            (.nan, LiquidGlassIntensity.defaultValue),
            (.infinity, LiquidGlassIntensity.defaultValue)
        ] {
            settings.liquidGlassIntensity = input
            #expect(settings.liquidGlassIntensity == expected)
        }
        defaults.set("invalid", forKey: "ui.liquidGlassIntensity")
        #expect(settings.liquidGlassIntensity == LiquidGlassIntensity.defaultValue)
        defaults.set(-4.0, forKey: "ui.liquidGlassIntensity")
        #expect(settings.liquidGlassIntensity == 0)
    }

    @Test func `settings persist the slider value`() throws {
        let defaults = try #require(UserDefaults(suiteName: "glass-settings-" + UUID().uuidString))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let settings = SettingsStore(defaults: defaults)
        let model = StudioViewModel(settingsStore: settings, historyStore: SQLiteHistoryStore(baseDir: root),
                                    initialSection: .settings,
                                    modelLibrary: AskModelLibrary(defaults: defaults, automaticallyLoadsCatalog: false))
        #expect(model.liquidGlassIntensity == LiquidGlassIntensity.defaultValue)
        model.setLiquidGlassIntensity(0.2)
        #expect(model.liquidGlassIntensity == 0.2)
        #expect(SettingsStore(defaults: defaults).liquidGlassIntensity == 0.2)
        model.setInterfaceStyle(.classic)
        model.setInterfaceStyle(.liquidGlass)
        #expect(model.liquidGlassIntensity == 0.2)
    }

    @Test func `settings hide the slider in classic and restore its value`() async throws {
        _ = NSApplication.shared
        NSApp.accessibilitySetValue(true, forAttribute: .init(rawValue: "AXEnhancedUserInterface"))
        defer { NSApp.accessibilitySetValue(false, forAttribute: .init(rawValue: "AXEnhancedUserInterface")) }
        let language = AppLocalization.shared.language
        defer { AppLocalization.shared.setLanguage(language) }
        let defaults = try #require(UserDefaults(suiteName: "glass-settings-ui-" + UUID().uuidString))
        let settings = SettingsStore(defaults: defaults)
        settings.appLanguage = .simplifiedChinese
        settings.liquidGlassIntensity = 0.8
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = StudioViewModel(settingsStore: settings, historyStore: SQLiteHistoryStore(baseDir: root),
                                    initialSection: .settings,
                                    modelLibrary: AskModelLibrary(defaults: defaults, automaticallyLoadsCatalog: false))
        let host = NSHostingView(rootView: StudioView(viewModel: model, settingsPane: .appearance))
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 1060, height: 860),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        window.center()
        window.orderFront(nil)
        defer { window.orderOut(nil); window.close() }
        for style in [InterfaceStyle.liquidGlass, .classic, .liquidGlass] {
            model.setInterfaceStyle(style)
            try await Task.sleep(for: .milliseconds(200))
            host.layoutSubtreeIfNeeded()
            let identifiers = accessibilityIdentifiers(host)
            #expect(identifiers.contains("settings.liquidGlassIntensity.slider") == style.usesGlass,
                    "Style \(style); identifiers: \(identifiers)")
            #expect(model.liquidGlassIntensity == 0.8)
        }
    }

    private func accessibilityIdentifiers(_ root: NSObject) -> [String] {
        var seen = Set<ObjectIdentifier>()
        func walk(_ object: NSObject) -> [String] {
            guard seen.insert(ObjectIdentifier(object)).inserted else { return [] }
            let identifier = object.responds(to: NSSelectorFromString("accessibilityIdentifier"))
                ? object.value(forKey: "accessibilityIdentifier") as? String : nil
            let children = object.responds(to: NSSelectorFromString("accessibilityChildren"))
                ? object.value(forKey: "accessibilityChildren") as? [NSObject] ?? [] : []
            return (identifier.map { [$0] } ?? []) + children.flatMap(walk)
        }
        return walk(root)
    }
}
