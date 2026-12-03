import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Typeflux

/// Draws Keep Awake and Lock Keyboard in the real launcher, the lock's HUD and the toast. With
/// `TYPEFLUX_POWER_SNAPSHOTS=<dir>` the PNGs, and the timings in `metrics.txt`, are written there.
@Suite("Power control visuals", .serialized, .exclusiveUIState)
@MainActor
struct PowerControlVisualTests {
    static let directory = ProcessInfo.processInfo.environment["TYPEFLUX_POWER_SNAPSHOTS"]

    private func snapshot(_ view: NSView, name: String) throws {
        view.layoutSubtreeIfNeeded()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        #expect(bitmap.pixelsWide > 0)
        guard let directory = Self.directory else { return }
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        try #require(bitmap.representation(using: .png, properties: [:]))
            .write(to: URL(fileURLWithPath: directory).appendingPathComponent(name + ".png"))
    }

    private func record(_ line: String) throws {
        guard let directory = Self.directory else { return }
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let url = URL(fileURLWithPath: directory).appendingPathComponent("metrics.txt")
        let handle = try? FileHandle(forWritingTo: url)
        if let handle {
            handle.seekToEndOfFile()
            handle.write(Data((line + "\n").utf8))
            try handle.close()
        } else {
            try Data((line + "\n").utf8).write(to: url)
        }
    }

    /// The page's footer is the card's last line: no band of empty card below it.
    private func footerSitsAtBottom(_ view: NSView, light: Bool, command: AskSystemCommand?) throws {
        guard command != nil else { return }
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsHigh) / view.bounds.height
        let inset = Int(40 * scale)
        func luminance(_ x: Int, _ y: Int) -> CGFloat {
            guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return 0 }
            return (color.redComponent + color.greenComponent + color.blueComponent) / 3
        }
        // Rows are counted from the top; walk up from the bottom to the first one holding text.
        var lastText: Int?
        for y in stride(from: bitmap.pixelsHigh - 1, through: bitmap.pixelsHigh / 2, by: -1) {
            let values = stride(from: inset, to: bitmap.pixelsWide - inset, by: 2).map { luminance($0, y) }
            if (values.max() ?? 0) - (values.min() ?? 0) > 0.3 {
                lastText = y
                break
            }
        }
        let gap = CGFloat(bitmap.pixelsHigh - 1 - (try #require(lastText))) / scale
        #expect(gap < 24, "The footer ends \(gap) pt above the card's bottom (light: \(light))")
    }

    @MainActor
    struct Services {
        let assertions = FakePowerAssertions()
        let blocker = FakeKeyboardBlocker()
        let keepAwake: KeepAwakeService
        let keyboardLock: KeyboardLockService

        init() {
            let assertions = assertions, blocker = blocker
            keepAwake = KeepAwakeService(assertions: assertions, battery: FakeBattery(),
                                         preferences: { PowerControlPreferences() }, schedulesTimers: false)
            keyboardLock = KeyboardLockService(blocker: blocker, preferences: { PowerControlPreferences() },
                                               schedulesTimers: false)
        }
    }

    /// Shows the launcher after `text` and returns how long the first layout took, in milliseconds.
    @discardableResult
    private func launcher(_ name: String, text: String, enter command: AskSystemCommand? = nil, light: Bool = false,
                          prepare: (Services, AskConversationModel) throws -> Void = { _, _ in }) async throws -> Double {
        let previousStore = KeychainTokenStore.useInMemoryStoreForTesting
        KeychainTokenStore.useInMemoryStoreForTesting = true
        _ = AuthState.shared
        KeychainTokenStore.useInMemoryStoreForTesting = previousStore
        let fixture = try AskTestFixture()
        let model = fixture.model
        let services = Services()
        defer {
            model.resetSession()
            services.keyboardLock.unlock()
            services.keepAwake.stop()
        }
        model.keepAwake = services.keepAwake
        model.keyboardLock = services.keyboardLock
        let sleep = SystemSleepSettingsStore(runner: FakePMSetRunner(PowerControlFixtures.pmset))
        sleep.refresh()
        await sleep.settle()
        model.systemSleepSettings = sleep
        model.showPowerControlToast = { _ in }
        try prepare(services, model)
        model.launcherDraft.text = text
        if let command {
            #expect(model.enterLauncherKeywordFromText(pluginID: command.id))
        }
        var size = NSSize(width: AskMetrics.launcherWidth, height: 620)
        let window = AskTestVoiceWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                                        backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        var reported: CGFloat?
        func root(height: CGFloat) -> some View {
            AskLauncherView(model: model, onDismiss: {}, onHeightChange: { reported = $0 })
                // Bitmap capture cannot reproduce the window server's translucent backdrop.
                .environment(\.askGlassMaterialOverride, .opaque)
                .frame(width: size.width, height: height, alignment: .top)
        }
        let started = Date()
        let hosting = NSHostingView(rootView: root(height: size.height))
        hosting.frame = NSRect(origin: .zero, size: size)
        window.contentView = hosting
        window.orderFront(nil)
        hosting.layoutSubtreeIfNeeded()
        let firstLayout = Date().timeIntervalSince(started) * 1000
        defer { window.orderOut(nil); window.close() }
        try await Task.sleep(for: .milliseconds(400))
        // Like the launcher window, take the height the launcher asks for, so the card ends where it would on screen.
        let height = try #require(reported)
        size.height = height
        hosting.rootView = root(height: height)
        hosting.frame = NSRect(origin: .zero, size: size)
        window.setContentSize(size)
        hosting.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        try snapshot(hosting, name: name)
        try footerSitsAtBottom(hosting, light: light, command: command)
        if let command { #expect(model.powerControlCommand == command) }
        return firstLayout
    }

    @Test func `keep awake pages`() async throws {
        try await withSystemMonitorLanguageAsync {
            var layouts: [Double] = []
            layouts.append(try await launcher("keepawake-off", text: "keepawake", enter: .keepAwake))
            layouts.append(try await launcher("keepawake-off-light", text: "keepawake", enter: .keepAwake, light: true))
            layouts.append(try await launcher("keepawake-typed", text: "awake 45m", enter: .keepAwake))
            layouts.append(try await launcher("keepawake-invalid", text: "awake soon", enter: .keepAwake))
            layouts.append(try await launcher("keepawake-on-timed", text: "keepawake", enter: .keepAwake) { services, _ in
                try services.keepAwake.start(mode: .display, duration: 42 * 60 + 18)
            })
            layouts.append(try await launcher("keepawake-on-forever-light", text: "keepawake", enter: .keepAwake,
                                              light: true) { services, _ in
                    try services.keepAwake.start(mode: .system, duration: nil)
                })
            layouts.append(try await launcher("keepawake-search-badge", text: "awake") { services, _ in
                try services.keepAwake.start(mode: .display, duration: 42 * 60 + 18)
            })
            try record("launcher first layout (ms): " + layouts.map { String(format: "%.1f", $0) }.joined(separator: ", "))
        }
        try await withSystemMonitorLanguageAsync(.simplifiedChinese) {
            try await launcher("keepawake-zh-off", text: "不熄屏", enter: .keepAwake)
            try await launcher("keepawake-zh-on", text: "不熄屏", enter: .keepAwake) { services, _ in
                try services.keepAwake.start(mode: .display, duration: 3600)
            }
        }
    }

    @Test func `lock keyboard pages`() async throws {
        try await withSystemMonitorLanguageAsync {
            try await launcher("lockkeyboard-off", text: "lockkeyboard", enter: .lockKeyboard)
            try await launcher("lockkeyboard-typed-light", text: "lockkeyboard 5m", enter: .lockKeyboard, light: true)
            try await launcher("lockkeyboard-needs-access", text: "lockkeyboard", enter: .lockKeyboard) { services, _ in
                services.blocker.isTrusted = false
            }
            try await launcher("lockkeyboard-locked", text: "lockkeyboard", enter: .lockKeyboard) { services, _ in
                try services.keyboardLock.lock(duration: 600)
            }
        }
        try await withSystemMonitorLanguageAsync(.simplifiedChinese) {
            try await launcher("lockkeyboard-zh-off", text: "键盘锁定", enter: .lockKeyboard)
        }
    }

    @Test func `the page fills the launcher so its footer sits at the bottom`() throws {
        try withSystemMonitorLanguage {
            let services = Services()
            let sleep = SystemSleepSettingsStore(runner: FakePMSetRunner(PowerControlFixtures.pmset))
            for (viewport, expected) in [(CGFloat(620), CGFloat(620)), (300, PowerControlLauncherView.height)] {
                let page = PowerControlLauncherView(command: .keepAwake, query: "", model: PowerControlLauncherModel(),
                                                    keepAwake: services.keepAwake,
                                                    keyboardLock: services.keyboardLock, sleepSettings: sleep,
                                                    viewportHeight: viewport, onPerform: { _ in })
                let hosting = NSHostingView(rootView: page.frame(width: AskMetrics.launcherWidth))
                #expect(hosting.fittingSize.height == expected)
            }
        }
    }

    @Test func `lock HUD and toast`() async throws {
        try await withSystemMonitorLanguageAsync {
            let services = Services()
            defer { services.keyboardLock.unlock() }
            try services.keyboardLock.lock(duration: 600)
            for _ in 0 ..< 7 { services.keyboardLock.receive(.keyDown(code: 0, isRepeat: false)) }
            for (name, light) in [("hud-dark", false), ("hud-light", true)] {
                let hosting = NSHostingView(rootView: KeyboardLockHUDView(service: services.keyboardLock, onUnlock: {}))
                hosting.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
                hosting.frame = NSRect(origin: .zero, size: hosting.fittingSize)
                #expect(hosting.fittingSize.width > 200 && hosting.fittingSize.height > 40)
                try snapshot(hosting, name: name)
            }
            let toasts: [(String, PowerControlToast.Content)] = [
                ("toast-on", .init(symbol: "cup.and.saucer.fill", title: L("power.keepAwake.toast.on"),
                                   subtitle: L("power.keepAwake.untilOff"))),
                ("toast-off", .init(symbol: "moon.zzz.fill", title: L("power.keepAwake.toast.off"),
                                    subtitle: L("power.keepAwake.toast.offDetail")))
            ]
            for (name, content) in toasts {
                let hosting = NSHostingView(rootView: PowerControlToastView(content: content))
                hosting.appearance = NSAppearance(named: .darkAqua)
                hosting.frame = NSRect(origin: .zero, size: hosting.fittingSize)
                try snapshot(hosting, name: name)
            }
        }
    }

    @Test func `the toast shows one at a time and fades away`() async throws {
        try await withSystemMonitorLanguageAsync {
            func toasts() -> [NSWindow] {
                NSApp.windows.filter { $0.identifier == PowerControlToast.identifier && $0.isVisible }
            }
            PowerControlToast.show(.init(symbol: "cup.and.saucer.fill", title: L("power.keepAwake.toast.on"),
                                         subtitle: L("power.keepAwake.untilOff")))
            PowerControlToast.show(.init(symbol: "moon.zzz.fill", title: L("power.keepAwake.toast.off"),
                                         subtitle: L("power.keepAwake.toast.offDetail")))
            #expect(toasts().count == 1)
            let toast = try #require(toasts().first)
            #expect(toast.ignoresMouseEvents && !toast.canBecomeKey)
            for _ in 0 ..< 100 where !toasts().isEmpty {
                try await Task.sleep(for: .milliseconds(50))
            }
            #expect(toasts().isEmpty, "The toast goes away by itself")
        }
    }

    @Test func `keyword settings show each command's choices`() throws {
        try withSystemMonitorLanguage {
            for command in [AskSystemCommand.keepAwake, .lockKeyboard] {
                let hosting = NSHostingView(rootView: PowerControlKeywordSettingsView(command: command)
                    .frame(width: 420).padding(16).background(Color(nsColor: .windowBackgroundColor)))
                hosting.appearance = NSAppearance(named: .darkAqua)
                hosting.frame = NSRect(origin: .zero, size: hosting.fittingSize)
                #expect(hosting.fittingSize.height > 60)
                try snapshot(hosting, name: "settings-\(command.rawValue)")
            }
        }
    }

    @Test func `rows and keys stay fast`() throws {
        let state = PowerControlState(keepAwake: nil, keyboardLock: nil, keyboardPermission: true,
                                      preferences: PowerControlPreferences(), now: Date())
        let iterations = 2000
        let started = Date()
        for index in 0 ..< iterations {
            _ = PowerControlLauncherModel.keepAwakeRows(query: index.isMultiple(of: 2) ? "45m" : "", state: state)
        }
        let perRows = Date().timeIntervalSince(started) / Double(iterations) * 1_000_000
        let parseStarted = Date()
        for _ in 0 ..< iterations { _ = PowerControlDuration.parse("1h30m", now: Date()) }
        let perParse = Date().timeIntervalSince(parseStarted) / Double(iterations) * 1_000_000
        let model = PowerControlLauncherModel()
        let rows = PowerControlLauncherModel.keepAwakeRows(query: "", state: state)
        let keyStarted = Date()
        for _ in 0 ..< iterations { _ = model.handle(.down, rows: rows) }
        let perKey = Date().timeIntervalSince(keyStarted) / Double(iterations) * 1_000_000
        try record(String(format: "rows: %.1f µs, parse: %.1f µs, key: %.2f µs", perRows, perParse, perKey))
        // A frame is 16 ms; the page's own work must be a small part of one.
        #expect(perRows < 2000 && perParse < 500 && perKey < 100)
    }
}
