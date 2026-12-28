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

    @Test func rootModifierHandsTheStyleToItsContent() async throws {
        let (settings, _) = store()
        settings.interfaceStyle = .classic
        let observer = InterfaceStyleObserver(settings: settings)
        var seen: [InterfaceStyle] = []
        let hosting = NSHostingView(rootView: StyleProbe { seen.append($0) }.interfaceStyle(following: observer))
        hosting.frame = CGRect(x: 0, y: 0, width: 20, height: 20)
        hosting.layoutSubtreeIfNeeded()
        #expect(seen.last == .classic)
        for style in InterfaceStyle.allCases {
            settings.interfaceStyle = style
            for _ in 0 ..< 50 where seen.last != style {
                hosting.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(seen.last == style)
        }
    }

    @Test func floatingCardsTakeTheStyleOfTheirAnchor() throws {
        let holder = AskHoverAnchor.Holder()
        let hosting = NSHostingView(rootView: AskHoverAnchor(holder: holder).environment(\.interfaceStyle, .classic))
        hosting.frame = CGRect(x: 0, y: 0, width: 20, height: 20)
        hosting.layoutSubtreeIfNeeded()
        let anchor = try #require(holder.view)
        #expect(AskHoverAnchor.style(of: anchor) == .classic)
        hosting.rootView = AskHoverAnchor(holder: holder).environment(\.interfaceStyle, .liquidGlass)
        hosting.layoutSubtreeIfNeeded()
        #expect(AskHoverAnchor.style(of: anchor) == .liquidGlass)
        // A view that is not an anchor keeps the default look.
        #expect(AskHoverAnchor.style(of: NSView()) == .liquidGlass)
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

    @Test func settingsNameTheGlobalStyleInEveryLanguage() throws {
        let expected = ["zh-Hans": ("界面风格", "经典"), "zh-Hant": ("介面風格", "經典"),
                        "en": ("Interface style", "Classic"), "ja": ("インターフェーススタイル", "クラシック"),
                        "ko": ("인터페이스 스타일", "클래식")]
        for (language, (title, classic)) in expected {
            let table = try strings(language)
            #expect(table["settings.interfaceStyle.title"] == title, "\(language)")
            #expect(table["interfaceStyle.classic"] == classic, "\(language)")
            #expect(table["interfaceStyle.frosted"]?.isEmpty == false, "\(language)")
            #expect(table["interfaceStyle.liquidGlass"] == "Liquid Glass", "\(language)")
            #expect(table["settings.interfaceStyle.subtitle"]?.isEmpty == false, "\(language)")
            #expect(!table.keys.contains { $0.contains("overlayStyle") }, "\(language) keeps a stale key")
            // The old name never shows, not even as a "formerly" note.
            for old in ["胶囊样式", "膠囊樣式", "Capsule style", "カプセルスタイル", "캡슐 스타일", "原"] {
                #expect(table["settings.interfaceStyle.title"]?.contains(old) == false, "\(language): \(old)")
            }
        }
    }
}

private struct StyleProbe: View {
    var report: (InterfaceStyle) -> Void
    @Environment(\.interfaceStyle) private var style

    var body: some View {
        Color.clear.onAppear { report(style) }.onChange(of: style) { report($0) }
    }
}
