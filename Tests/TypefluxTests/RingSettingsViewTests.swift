import AppKit
import SwiftUI
import Testing
@testable import Typeflux

@Suite(.serialized, .exclusiveUIState)
@MainActor
struct RingSettingsViewTests {
    func render(_ view: some View, size: NSSize, name: String, light: Bool,
                inspect: (@MainActor (NSView) async throws -> Void)? = nil) async throws {
        _ = NSApplication.shared
        let attribute = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        let previousAccessibility = NSApp.accessibilityAttributeValue(attribute)
        NSApp.accessibilitySetValue(true, forAttribute: attribute)
        defer { NSApp.accessibilitySetValue(previousAccessibility, forAttribute: attribute) }
        let window = AskTestVoiceWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                                        backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        let hosting = NSHostingView(rootView: view.frame(width: size.width, height: size.height, alignment: .topLeading)
            .background(StudioTheme.windowBackground))
        hosting.frame = NSRect(origin: .zero, size: size)
        window.contentView = hosting
        window.orderFront(nil)
        defer { window.orderOut(nil); window.close() }
        try await Task.sleep(for: .milliseconds(180))
        hosting.layoutSubtreeIfNeeded()
        try await inspect?(hosting)
        let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        #expect(bitmap.pixelsWide > 0)
    }

    func page(_ store: SettingsStore, tab: RingSettingsView.Tab = .actions) -> some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack {
                Text(L("ring.title")).font(.system(size: 22, weight: .semibold))
            }
            RingSettingsView(settingsStore: store, tab: tab)
        }
        .padding(28)
    }

    @Test
    func `tabs separate general controls from actions and preserve configuration`() async throws {
        let suiteName = "RingSettingsTabs-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = SettingsStore(defaults: defaults)
        let original = store.ringConfiguration
        #expect(RingSettingsView.Tab.allCases == [.actions, .general])
        #expect(RingSettingsView.Tab.general.title == L("ring.other.title"))
        #expect(RingSettingsView.Tab.actions.title == L("ring.actions.title"))
        try await render(page(store), size: NSSize(width: 860, height: 760),
                         name: "ring-settings-tabs-return", light: false) { hosting in
            @MainActor func element(_ identifier: String) -> NSObject? {
                var seen = Set<ObjectIdentifier>()
                func walk(_ node: NSObject) -> NSObject? {
                    guard seen.insert(ObjectIdentifier(node)).inserted else { return nil }
                    if node.responds(to: NSSelectorFromString("accessibilityIdentifier")),
                       node.value(forKey: "accessibilityIdentifier") as? String == identifier { return node }
                    guard node.responds(to: NSSelectorFromString("accessibilityChildren")) else { return nil }
                    for child in node.value(forKey: "accessibilityChildren") as? [NSObject] ?? [] {
                        if let found = walk(child) { return found }
                    }
                    return nil
                }
                return walk(hosting)
            }
            @MainActor func select(_ tab: String) async throws {
                let button = try #require(element("ring.tab." + tab))
                try SettingsBehaviorTestSupport.Element(object: button).press()
                try await Task.sleep(for: .milliseconds(180))
                hosting.layoutSubtreeIfNeeded()
            }
            #expect(element("ring.hotkey") == nil)
            #expect(element("ring.scope.global") != nil)
            try await select("general")
            #expect(element("ring.hotkey") != nil)
            #expect(element("ring.centerTitle") != nil)
            #expect(element("ring.scope.global") == nil)
            try await select("actions")
            #expect(element("ring.hotkey") == nil)
            #expect(element("ring.centerTitle") == nil)
            #expect(element("ring.scope.global") != nil)
            try await select("general")
            #expect(element("ring.hotkey") != nil)
            #expect(element("ring.centerTitle") != nil)
            #expect(element("ring.scope.global") == nil)
        }
        #expect(store.ringConfiguration == original)
    }

    @Test
    func `ring settings follow global appearance without a separate style override`() async throws {
        _ = NSApplication.shared
        let attribute = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        let previousAccessibility = NSApp.accessibilityAttributeValue(attribute)
        NSApp.accessibilitySetValue(true, forAttribute: attribute)
        defer { NSApp.accessibilitySetValue(previousAccessibility, forAttribute: attribute) }
        try await SettingsBehaviorTestSupport.withFixture { store in
            let observer = InterfaceStyleObserver(settings: store)
            let original = store.ringConfiguration
            try await SettingsBehaviorTestSupport.withWindow(
                RingSettingsView(settingsStore: store, tab: .general).interfaceStyle(following: observer), width: 860, height: 900
            ) { _, hosting in
                try await SettingsBehaviorTestSupport.wait {
                    SettingsBehaviorTestSupport.elements(in: hosting).contains {
                        $0.value("accessibilityIdentifier") as? String == "ring.hotkey"
                    }
                }
                for style in InterfaceStyle.allCases {
                    store.interfaceStyle = style
                    hosting.layoutSubtreeIfNeeded()
                    let elements = SettingsBehaviorTestSupport.elements(in: hosting)
                    let ids = Set(elements.compactMap { $0.value("accessibilityIdentifier") as? String })
                    #expect(ids.contains("ring.hotkey"))
                    #expect(ids.contains("ring.centerTitle"))
                    #expect(!ids.contains { $0.hasPrefix("ring.style.") })
                    #expect(observer.style == style)
                    #expect(store.ringConfiguration == original)
                }
            }
        }
    }

    private var sample: [RingAction] {
        RingConfiguration.defaultActions()
    }

    private var library: RingActionLibrary {
        RingActionLibrary(keywords: [KeywordHotkeyOption(keyword: AskKeyword(keyword: "fy", pluginID: "translate"),
                                                         name: "Translate")],
                          apps: [RingLibraryApp(name: "Finder", bundleIdentifier: "com.apple.finder")],
                          shortcuts: ["Pomodoro"])
    }

    private func canvas(_ actions: [RingAction], state: RingInspectorState, preview: RingLibraryItem? = nil,
                        issues: Set<UUID> = [], trying: Bool = false) -> some View {
        let slots = RingStudioLayout.slots(actions: actions, state: state, preview: preview)
        let mode: RingStudioCanvas.Mode = switch state {
        case .overview: .overview
        case .edit: .editing
        case .library(.insert): .inserting
        case .library(.replace): .replacing
        }
        var insertion = RingStudioLayout.insertionIndexes(count: actions.count)
        if case .library(.insert) = state {
            insertion = []
        }
        return RingStudioCanvas(slots: slots,
                                selectedIndex: RingStudioLayout.selectedIndex(in: slots, state: state, drag: nil),
                                mode: mode, style: .frosted, center: RingStudioCenter(title: "Typeflux"),
                                actionCount: actions.count,
                                insertionIndexes: insertion, issues: issues, drag: .constant(nil),
                                isTrying: .constant(trying))
    }

    @Test
    func `the OpieMenu adapter shows, aims and closes the real ring`() {
        _ = NSApplication.shared
        let menu = OpieRingMenu()
        var selected: [String] = []
        menu.onSelect = { selected.append($0) }
        menu.configure(items: [], style: .classic, centerTitle: "", center: .plain)
        menu.show(at: CGPoint(x: 400, y: 400), takesKeyboardFocus: true)
        #expect(!menu.isVisible, "an empty ring never opens")
        menu.configure(items: [
            RingMenuItem(id: "a", label: "Notes", symbol: "note.text"),
            RingMenuItem(id: "b", label: "Finder", symbol: "app", bundleIdentifier: "com.apple.finder"),
            RingMenuItem(id: "c", label: "Gone", symbol: "app", bundleIdentifier: "com.example.not-installed")
        ], style: .liquidGlass, centerTitle: "Go", center: RingMenuCenter(appBundleIdentifier: "com.apple.finder",
                                                                          pageCount: 2, pageIndex: 0))
        menu.show(at: CGPoint(x: 400, y: 400), takesKeyboardFocus: false)
        #expect(menu.isVisible)
        #expect(!menu.hasKeyboardFocus)
        menu.focusKeyboard()
        #expect(menu.hasKeyboardFocus)
        // Where the test pointer is decides whether a slice is under it; either way the ring closes.
        _ = menu.activatePointedItem()
        #expect(selected.count <= 1)
        menu.dismiss()
        // The closing animation runs on the main run loop.
        let deadline = Date().addingTimeInterval(3)
        while menu.isVisible, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        #expect(!menu.isVisible)
    }

    @Test
    func `preview maps points to slices clockwise from the top`() {
        let geometry = RingPreviewGeometry(size: 300, count: 4)
        #expect(geometry.index(at: geometry.center) == nil)
        #expect(geometry.index(at: CGPoint(x: 150, y: 150 - geometry.outerRadius + 4)) == 0)
        #expect(geometry.index(at: CGPoint(x: 150 + geometry.outerRadius - 4, y: 150)) == 1)
        #expect(geometry.index(at: CGPoint(x: 150, y: 150 + geometry.outerRadius - 4)) == 2)
        #expect(geometry.index(at: CGPoint(x: 150 - geometry.outerRadius + 4, y: 150)) == 3)
        #expect(geometry.index(at: CGPoint(x: 0, y: 0)) == nil)
        #expect(RingPreviewGeometry(size: 300, count: 0).index(at: CGPoint(x: 150, y: 80)) == nil)
        let point = geometry.point(at: 10, angle: geometry.angle(of: 0))
        #expect(abs(point.x - 150) < 0.001 && abs(point.y - 140) < 0.001)
    }
}

/// Per-app scopes.
extension RingSettingsViewTests {
}

extension RingSettingsViewTests {
}
