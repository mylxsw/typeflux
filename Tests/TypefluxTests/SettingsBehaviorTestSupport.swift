import AppKit
import SwiftUI
import Testing
@testable import Typeflux

@MainActor
enum SettingsBehaviorTestSupport {
    private typealias Press = @convention(c) (AnyObject, Selector) -> Bool

    struct Element {
        let object: NSObject

        func value(_ key: String) -> Any? {
            object.responds(to: NSSelectorFromString(key)) ? object.value(forKey: key) : nil
        }

        var label: String {
            value("accessibilityLabel") as? String ?? ""
        }

        var text: String {
            value("accessibilityValue") as? String ?? label
        }

        var role: String {
            value("accessibilityRole") as? String ?? ""
        }

        var frame: NSRect {
            (value("accessibilityFrame") as? NSValue)?.rectValue ?? .zero
        }

        func press() throws {
            if let button = object as? NSButton {
                button.performClick(nil)
                return
            }
            if let cell = object as? NSButtonCell {
                cell.performClick(nil)
                return
            }
            let selector = NSSelectorFromString("accessibilityPerformPress")
            _ = try #require(object.responds(to: selector), "The rendered control must expose a press action")
            let press = unsafeBitCast(object.method(for: selector), to: Press.self)
            #expect(press(object, selector))
        }
    }

    static func elements(in root: Any) -> [Element] {
        var seen = Set<ObjectIdentifier>()
        func walk(_ node: Any) -> [Element] {
            guard let object = node as? NSObject, seen.insert(ObjectIdentifier(object)).inserted else { return [] }
            let element = Element(object: object)
            return [element] + (element.value("accessibilityChildren") as? [Any] ?? []).flatMap(walk)
        }
        return walk(root)
    }

    static func button(_ title: String, in root: Any) throws -> Element {
        try #require(elements(in: root).first { $0.role == NSAccessibility.Role.button.rawValue && $0.label == title },
                     "Missing rendered button: \(title)")
    }

    static func contains(_ text: String, in root: Any) -> Bool {
        elements(in: root).contains { $0.text == text || $0.label == text }
    }

    static func wait(_ description: String = "the expected UI state", _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                Issue.record("Timed out waiting for \(description)")
                throw ReadinessTimeout()
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    static func withFixture(_ check: (SettingsStore) async throws -> Void) async throws {
        _ = NSApplication.shared
        let attribute = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        let previousAccessibility = NSApp.accessibilityAttributeValue(attribute)
        NSApp.accessibilitySetValue(true, forAttribute: attribute)
        let previousLanguage = AppLocalization.shared.language
        let previousMemoryStore = KeychainTokenStore.useInMemoryStoreForTesting
        let previousKeys = KeychainTokenStore.inMemoryLock.withLock { KeychainTokenStore.inMemoryValues }
        KeychainTokenStore.useInMemoryStoreForTesting = true
        // Prevent the root Settings view from fetching the real account in this test process.
        let previousLogin = AuthState.shared.isLoggedIn
        AuthState.shared.isLoggedIn = false
        let suite = "SettingsBehavior-\(UUID().uuidString)"
        let fixtureDefaults = UserDefaults(suiteName: suite)
        defer {
            fixtureDefaults?.removePersistentDomain(forName: suite)
            KeychainTokenStore.inMemoryLock.withLock { KeychainTokenStore.inMemoryValues = previousKeys }
            KeychainTokenStore.useInMemoryStoreForTesting = previousMemoryStore
            AuthState.shared.isLoggedIn = previousLogin
            AppLocalization.shared.setLanguage(previousLanguage)
            NSApp.accessibilitySetValue(previousAccessibility ?? false, forAttribute: attribute)
        }
        let defaults = try #require(fixtureDefaults)
        let settings = SettingsStore(defaults: defaults)
        settings.appLanguage = .english
        AppLocalization.shared.setLanguage(.english)
        try await check(settings)
    }

    static func withWindow(_ content: some View, width: CGFloat = 980, height: CGFloat = 780,
                           nativeWindow: Bool = false,
                           check: (NSWindow, NSView) async throws -> Void) async throws {
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: width, height: height),
                              styleMask: nativeWindow ? [.titled, .closable, .fullSizeContentView] : [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host: NSView
        if nativeWindow {
            let hosting = NSHostingView(rootView: content.frame(width: width, height: height).ignoresSafeArea())
            hosting.sizingOptions = []
            host = hosting
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isOpaque = false
            window.backgroundColor = .clear
            window.center()
        } else {
            host = NSHostingView(rootView: content.frame(width: width, height: height))
        }
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer {
            if let sheet = window.attachedSheet {
                window.endSheet(sheet); sheet.close()
            }
            window.contentView = nil
            window.orderOut(nil)
            window.close()
            #expect(!window.isVisible)
            #expect(window.contentView == nil)
        }
        try await wait { !elements(in: host).isEmpty && host.bounds.width > 0 }
        host.layoutSubtreeIfNeeded()
        try await check(window, host)
    }

    private struct ReadinessTimeout: Error {}
}

@MainActor
extension SettingsBehaviorTestSupport {
    static func verifyMenuOpens(in host: NSView, identifier: String) async throws {
        func buttons(_ view: NSView) -> [NSPopUpButton] {
            (view as? NSPopUpButton).map { [$0] } ?? view.subviews.flatMap(buttons)
        }
        try await wait { buttons(host).contains {
            $0.accessibilityIdentifier() == identifier && $0.isEnabled && $0.numberOfItems > 0
        } }
        let button = try #require(buttons(host).first { $0.accessibilityIdentifier() == identifier })
        button.scrollToVisible(button.bounds)
        host.layoutSubtreeIfNeeded()
        // Page activation can replace the catalog after the incoming control is first mounted.
        try await Task.sleep(for: .milliseconds(250))
        try await wait { button.isEnabled && button.numberOfItems > 0 }
        let menu = try #require(button.menu)
        menu.delegate?.menuNeedsUpdate?(menu)
        let previous = Set(NSApp.windows.filter(\.isVisible).map(\.windowNumber))
        var menuError: Error?
        var opened = false
        let timer = Timer(timeInterval: 0.5, repeats: false) { _ in
            MainActor.assumeIsolated {
                do {
                    try requireVisibleMenu(in: host, excluding: previous)
                    opened = true
                } catch { menuError = error }
                menu.cancelTracking()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(timer, forMode: .eventTracking)
        defer { timer.invalidate() }
        // Open explicitly: a synthetic button click can finish tracking before the timer fires.
        menu.popUp(positioning: button.selectedItem, at: NSPoint(x: 0, y: button.bounds.maxY), in: button)
        if let menuError { throw menuError }
        try #require(opened, "The native menu did not open: \(identifier)")
    }

    static func requireVisibleMenu(in host: NSView, excluding previous: Set<Int>) throws {
        let window = try #require(host.window)
        let menus = NSApp.windows.filter {
            $0 !== window && $0.isVisible && !previous.contains($0.windowNumber)
                && $0.level.rawValue > NSWindow.Level.normal.rawValue
        }
        try #require(!menus.isEmpty, "A native popup window must be visible")
    }
}
