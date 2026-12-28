import AppKit
import Foundation
import Testing
@testable import Typeflux

@Suite("Power control launcher and toast", .serialized, .exclusiveUIState)
@MainActor
struct PowerControlVisualTests {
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

    private func checkKeyword(_ text: String, enters command: AskSystemCommand,
                              prepare: (Services) throws -> Void = { _ in }) async throws {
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
        try prepare(services)
        model.launcherDraft.text = text
        #expect(model.enterLauncherKeywordFromText(pluginID: command.id))
        #expect(model.powerControlCommand == command)
    }

    @Test func `keep awake keywords enter the selected command`() async throws {
        try await withSystemMonitorLanguageAsync {
            try await checkKeyword("keepawake", enters: .keepAwake)
            try await checkKeyword("awake 45m", enters: .keepAwake)
            try await checkKeyword("awake soon", enters: .keepAwake)
            try await checkKeyword("keepawake", enters: .keepAwake) {
                try $0.keepAwake.start(mode: .display, duration: 42 * 60 + 18)
            }
            try await checkKeyword("keepawake", enters: .keepAwake) {
                try $0.keepAwake.start(mode: .system, duration: nil)
            }
        }
        try await withSystemMonitorLanguageAsync(.simplifiedChinese) {
            try await checkKeyword("不熄屏", enters: .keepAwake)
            try await checkKeyword("不熄屏", enters: .keepAwake) {
                try $0.keepAwake.start(mode: .display, duration: 3600)
            }
        }
    }

    @Test func `lock keyboard keywords enter the selected command`() async throws {
        try await withSystemMonitorLanguageAsync {
            try await checkKeyword("lockkeyboard", enters: .lockKeyboard)
            try await checkKeyword("lockkeyboard 5m", enters: .lockKeyboard)
            try await checkKeyword("lockkeyboard", enters: .lockKeyboard) {
                $0.blocker.isTrusted = false
            }
            try await checkKeyword("lockkeyboard", enters: .lockKeyboard) {
                try $0.keyboardLock.lock(duration: 600)
            }
        }
        try await withSystemMonitorLanguageAsync(.simplifiedChinese) {
            try await checkKeyword("键盘锁定", enters: .lockKeyboard)
        }
    }

    @Test func `the toast shows one at a time and fades away`() async throws {
        try await withSystemMonitorLanguageAsync {
            @MainActor func toasts() -> [NSWindow] {
                NSApp.windows.filter { $0.identifier == PowerControlToast.identifier && $0.isVisible }
            }
            PowerControlToast.show(.init(symbol: "cup.and.saucer.fill", title: L("power.keepAwake.toast.on"),
                                         subtitle: L("power.keepAwake.untilOff")))
            PowerControlToast.show(.init(symbol: "moon.zzz.fill", title: L("power.keepAwake.toast.off"),
                                         subtitle: L("power.keepAwake.toast.offDetail")))
            #expect(toasts().count == 1)
            let toast = try #require(toasts().first)
            defer { toast.orderOut(nil) }
            #expect(toast.ignoresMouseEvents && !toast.canBecomeKey)
            for _ in 0 ..< 100 where !toasts().isEmpty {
                try await Task.sleep(for: .milliseconds(50))
            }
            #expect(toasts().isEmpty, "The toast goes away by itself")
        }
    }

    @Test func `rows and keys stay fast`() {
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
        // A frame is 16 ms; the page's own work must be a small part of one.
        #expect(perRows < 2000 && perParse < 500 && perKey < 100)
    }
}
