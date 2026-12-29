import AppKit
import Combine
import SwiftUI
import Testing
@testable import Typeflux

@Suite("Interface style", .serialized, .exclusiveUIState)
@MainActor
struct InterfaceStyleTests {
    private func store() -> (SettingsStore, UserDefaults) {
        let suite = "interface-style-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return (SettingsStore(defaults: defaults), defaults)
    }

    // MARK: - Materials

    @Test func classicIsOpaqueOnEverySystem() {
        for supports in [true, false] {
            for reduce in [true, false] {
                #expect(AskGlassMaterial.resolve(reduceTransparency: reduce, style: .classic,
                                                 supportsLiquidGlass: supports) == .opaque)
            }
        }
        #expect(AskGlassMaterial.resolve(reduceTransparency: false, style: .liquidGlass,
                                         supportsLiquidGlass: true) == .liquidGlass)
    }

    @Test func bothTranslucentStylesUseGlass() {
        #expect(InterfaceStyle.frosted.usesGlass)
        #expect(InterfaceStyle.liquidGlass.usesGlass)
        #expect(!InterfaceStyle.classic.usesGlass)
    }

    // MARK: - Geometry

    // MARK: - Following settings

    @Test func observerStartsFromTheStoredStyle() {
        let (settings, defaults) = store()
        defaults.set(InterfaceStyle.classic.rawValue, forKey: "ui.overlayStyle")
        #expect(InterfaceStyleObserver(settings: settings).style == .classic)
    }

    @Test func observerFollowsChangesFromAnyStore() {
        let (settings, defaults) = store()
        let center = NotificationCenter()
        let observer = InterfaceStyleObserver(settings: settings, center: center)
        #expect(observer.style == .liquidGlass)
        // Another store over the same defaults writes the change, as Settings does.
        defaults.set(InterfaceStyle.classic.rawValue, forKey: "ui.overlayStyle")
        center.post(name: .interfaceStyleDidChange, object: SettingsStore(defaults: defaults))
        #expect(observer.style == .classic)
        defaults.set(InterfaceStyle.liquidGlass.rawValue, forKey: "ui.overlayStyle")
        center.post(name: .interfaceStyleDidChange, object: nil)
        #expect(observer.style == .liquidGlass)
    }

    @Test func observerPublishesOnlyRealChanges() {
        let (settings, _) = store()
        let observer = InterfaceStyleObserver(settings: settings)
        var changes = 0
        let subscription = observer.objectWillChange.sink { changes += 1 }
        observer.refresh()
        #expect(changes == 0)
        settings.interfaceStyle = .classic
        #expect(observer.style == .classic)
        #expect(changes == 1)
        subscription.cancel()
    }

    @Test func releasedObserverStopsListening() {
        let (settings, _) = store()
        let center = NotificationCenter()
        var observer: InterfaceStyleObserver? = InterfaceStyleObserver(settings: settings, center: center)
        weak var released = observer
        observer = nil
        #expect(released == nil)
        // Nothing is left to receive this; it must not crash.
        center.post(name: .interfaceStyleDidChange, object: nil)
    }

    @Test func storedKeyIsUnchangedSoEarlierChoicesCarryOver() {
        let (settings, defaults) = store()
        settings.interfaceStyle = .classic
        #expect(defaults.string(forKey: "ui.overlayStyle") == "classic")
        #expect(InterfaceStyle(rawValue: "liquidGlass") == .liquidGlass)
    }

    // MARK: - Side panels

    // MARK: - Settings copy

    private func strings(_ language: String) throws -> [String: String] {
        let candidates = [language, language.lowercased()]
        let path = try #require(candidates.lazy.compactMap {
            Bundle.module.path(forResource: $0, ofType: "lproj")
        }.first)
        let url = URL(fileURLWithPath: path).appendingPathComponent("Localizable.strings")
        return try #require(NSDictionary(contentsOf: url) as? [String: String])
    }
}
