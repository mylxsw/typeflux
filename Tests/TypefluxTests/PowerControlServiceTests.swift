import AppKit
import Foundation
import Testing
@testable import Typeflux

@Suite("Keep Awake service", .serialized, .exclusiveUIState)
@MainActor
struct KeepAwakeServiceTests {
    private func service(_ clock: PowerControlClock, assertions: FakePowerAssertions = FakePowerAssertions(),
                         battery: FakeBattery = FakeBattery(),
                         preferences: PowerControlPreferences = PowerControlPreferences()) -> KeepAwakeService {
        KeepAwakeService(assertions: assertions, battery: battery, now: { clock.date }, preferences: { preferences },
                         schedulesTimers: false)
    }

    @Test func `starting holds one assertion and stopping lets it go`() throws {
        let clock = PowerControlClock(), assertions = FakePowerAssertions()
        let keepAwake = service(clock, assertions: assertions)
        try keepAwake.start(mode: .display, duration: 1800)
        #expect(keepAwake.isActive)
        #expect(keepAwake.session == KeepAwakeSession(mode: .display, startedAt: clock.date,
                                                      endsAt: clock.date.addingTimeInterval(1800)))
        #expect(assertions.held.values.sorted { $0.rawValue < $1.rawValue } == [.display])
        #expect(assertions.reasons.first?.contains("Typeflux") == true)
        keepAwake.stop()
        #expect(!keepAwake.isActive)
        #expect(assertions.held.isEmpty)
        #expect(keepAwake.lastEnd == .manual)
        // Stopping twice changes nothing.
        keepAwake.stop(.expired)
        #expect(keepAwake.lastEnd == .manual)
    }

    @Test func `restarting replaces the assertion without a gap`() throws {
        let clock = PowerControlClock(), assertions = FakePowerAssertions()
        let keepAwake = service(clock, assertions: assertions)
        try keepAwake.start(mode: .display, duration: nil)
        try keepAwake.start(mode: .system, duration: 600)
        #expect(assertions.acquired == [.display, .system])
        #expect(Array(assertions.held.values) == [.system])
        #expect(keepAwake.session?.endsAt == clock.date.addingTimeInterval(600))
    }

    @Test func `a refused assertion leaves Keep Awake off`() {
        let clock = PowerControlClock(), assertions = FakePowerAssertions()
        assertions.refuses = true
        let keepAwake = service(clock, assertions: assertions)
        #expect(throws: KeepAwakeError.assertionFailed) { try keepAwake.start(mode: .display, duration: nil) }
        #expect(!keepAwake.isActive)
    }

    @Test func `a refused mode change keeps the running session`() throws {
        let clock = PowerControlClock(), assertions = FakePowerAssertions()
        let keepAwake = service(clock, assertions: assertions)
        try keepAwake.start(mode: .display, duration: nil)
        assertions.refuses = true
        #expect(throws: KeepAwakeError.assertionFailed) { try keepAwake.setMode(.system) }
        #expect(keepAwake.session?.mode == .display)
        #expect(Array(assertions.held.values) == [.display])
    }

    @Test func `extending pushes a timed end back and caps it at a day`() throws {
        let clock = PowerControlClock()
        let keepAwake = service(clock)
        try keepAwake.start(mode: .display, duration: 600)
        clock.advance(300)
        keepAwake.extend(by: 1800)
        #expect(keepAwake.session?.endsAt == clock.date.addingTimeInterval(300 + 1800))
        #expect(keepAwake.session?.startedAt == clock.date)
        keepAwake.extend(by: 48 * 3600)
        #expect(keepAwake.session?.endsAt == clock.date.addingTimeInterval(PowerControlDuration.maximum))
        // An already passed end extends from now.
        keepAwake.setDuration(60)
        clock.advance(120)
        keepAwake.extend(by: 600)
        #expect(keepAwake.session?.endsAt == clock.date.addingTimeInterval(600))
    }

    @Test func `extending an open session and changing nothing are no-ops`() throws {
        let clock = PowerControlClock()
        let keepAwake = service(clock)
        keepAwake.extend(by: 600)
        keepAwake.setDuration(600)
        try keepAwake.setMode(.system)
        #expect(keepAwake.session == nil)
        try keepAwake.start(mode: .display, duration: nil)
        keepAwake.extend(by: 600)
        #expect(keepAwake.session?.endsAt == nil)
        try keepAwake.setMode(.display)
        #expect(keepAwake.session?.mode == .display)
    }

    @Test func `set duration and mode keep the session running`() throws {
        let clock = PowerControlClock(), assertions = FakePowerAssertions()
        let keepAwake = service(clock, assertions: assertions)
        try keepAwake.start(mode: .display, duration: 600)
        keepAwake.setDuration(nil)
        #expect(keepAwake.session?.endsAt == nil)
        keepAwake.setDuration(3600)
        #expect(keepAwake.session?.endsAt == clock.date.addingTimeInterval(3600))
        try keepAwake.setMode(.system)
        #expect(keepAwake.session?.mode == .system)
        #expect(Array(assertions.held.values) == [.system])
    }

    @Test func `the session ends when its time comes`() throws {
        let clock = PowerControlClock(), assertions = FakePowerAssertions()
        let keepAwake = service(clock, assertions: assertions)
        try keepAwake.start(mode: .display, duration: 60)
        clock.advance(59)
        keepAwake.checkExpiry()
        #expect(keepAwake.isActive)
        clock.advance(1)
        keepAwake.checkExpiry()
        #expect(!keepAwake.isActive)
        #expect(keepAwake.lastEnd == .expired)
        #expect(assertions.held.isEmpty)
    }

    @Test func `a low battery ends it unless it was low from the start or the user opted out`() throws {
        let clock = PowerControlClock()
        let battery = FakeBattery(.init(onBattery: true, percent: 50))
        let keepAwake = service(clock, battery: battery)
        try keepAwake.start(mode: .display, duration: nil)
        keepAwake.checkBattery()
        #expect(keepAwake.isActive)
        battery.status = .init(onBattery: false, percent: 10)
        keepAwake.checkBattery()
        #expect(keepAwake.isActive, "Plugged in, a low charge does not matter")
        battery.status = .init(onBattery: true, percent: 20)
        keepAwake.checkBattery()
        #expect(!keepAwake.isActive)
        #expect(keepAwake.lastEnd == .lowBattery)

        // Started on a low battery: the user asked anyway, so only a recovery and a new drop end it.
        try keepAwake.start(mode: .display, duration: nil)
        keepAwake.checkBattery()
        #expect(keepAwake.isActive)
        battery.status = .init(onBattery: false, percent: 30)
        keepAwake.checkBattery()
        battery.status = .init(onBattery: true, percent: 15)
        keepAwake.checkBattery()
        #expect(!keepAwake.isActive)

        var preferences = PowerControlPreferences()
        preferences.keepAwakeStopsOnLowBattery = false
        let optedOut = service(clock, battery: FakeBattery(.init(onBattery: true, percent: 90)), preferences: preferences)
        try optedOut.start(mode: .display, duration: nil)
        optedOut.checkBattery()
        #expect(optedOut.isActive)

        // A desktop without a battery never stops for it.
        let desktop = service(clock, battery: FakeBattery(nil))
        try desktop.start(mode: .display, duration: nil)
        desktop.checkBattery()
        #expect(desktop.isActive)
    }

    @Test func `the session reports what is left`() {
        let start = Date(timeIntervalSince1970: 0)
        let session = KeepAwakeSession(mode: .display, startedAt: start, endsAt: start.addingTimeInterval(100))
        #expect(session.remaining(at: start.addingTimeInterval(25)) == 75)
        #expect(session.remaining(at: start.addingTimeInterval(200)) == 0)
        #expect(session.fractionRemaining(at: start.addingTimeInterval(25)) == 0.75)
        #expect(session.fractionRemaining(at: start.addingTimeInterval(200)) == 0)
        #expect(KeepAwakeSession(mode: .display, startedAt: start, endsAt: nil).fractionRemaining(at: start) == nil)
        #expect(KeepAwakeSession(mode: .display, startedAt: start, endsAt: start).fractionRemaining(at: start) == 0)
    }

    @Test func `scheduled timers end the session on their own`() async throws {
        let assertions = FakePowerAssertions()
        let keepAwake = KeepAwakeService(assertions: assertions, battery: FakeBattery(), preferences: { PowerControlPreferences() })
        try keepAwake.start(mode: .display, duration: 0.05)
        for _ in 0 ..< 100 where keepAwake.isActive {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(!keepAwake.isActive)
        #expect(keepAwake.lastEnd == .expired)
        #expect(assertions.held.isEmpty)
    }

    @Test func `the real assertion is visible to the power manager and released`() throws {
        // A system-only assertion is harmless on a test machine and proves the IOKit call works.
        let assertions = IOKitPowerAssertions()
        let id = try #require(assertions.acquire(.system, reason: "Typeflux tests"))
        assertions.release(id)
        _ = IOKitBatteryReader().read()
    }
}

@Suite("Keyboard lock service", .serialized, .exclusiveUIState)
@MainActor
struct KeyboardLockServiceTests {
    private func service(_ clock: PowerControlClock, blocker: FakeKeyboardBlocker,
                         preferences: PowerControlPreferences = PowerControlPreferences()) -> KeyboardLockService {
        KeyboardLockService(blocker: blocker, now: { clock.date }, preferences: { preferences }, schedulesTimers: false)
    }

    @Test func `locking without Accessibility access fails and blocks nothing`() {
        let clock = PowerControlClock(), blocker = FakeKeyboardBlocker()
        blocker.isTrusted = false
        let lock = service(clock, blocker: blocker)
        #expect(!lock.hasPermission)
        #expect(throws: KeyboardLockError.permission) { try lock.lock(duration: nil) }
        #expect(!lock.isLocked)
        #expect(blocker.started == 0)

        blocker.isTrusted = true
        blocker.refusesStart = true
        #expect(throws: KeyboardLockError.permission) { try lock.lock(duration: nil) }
        #expect(!lock.isLocked)
    }

    @Test func `locking swallows keys and unlocking restores them`() throws {
        let clock = PowerControlClock(), blocker = FakeKeyboardBlocker()
        let lock = service(clock, blocker: blocker)
        try lock.lock(duration: 600)
        #expect(lock.isLocked)
        #expect(blocker.isRunning)
        #expect(lock.session?.endsAt == clock.date.addingTimeInterval(600))
        lock.receive(.keyDown(code: 0, isRepeat: false))
        lock.receive(.keyDown(code: 0, isRepeat: true))
        lock.receive(.keyUp(code: 0))
        lock.receive(.modifiers)
        lock.receive(.systemKey)
        #expect(lock.session?.blockedKeys == 2)
        #expect(lock.session?.lastBlockedAt == clock.date)
        lock.unlock()
        #expect(!lock.isLocked)
        #expect(!blocker.isRunning)
        #expect(lock.lastEnd == .manual)
        // Events after unlocking are ignored.
        lock.receive(.keyDown(code: 1, isRepeat: false))
        #expect(lock.session == nil)
    }

    @Test func `holding Escape for three seconds unlocks`() throws {
        let clock = PowerControlClock(), blocker = FakeKeyboardBlocker()
        let lock = service(clock, blocker: blocker)
        try lock.lock(duration: nil)
        lock.receive(.keyDown(code: KeyboardLockService.escapeKeyCode, isRepeat: false))
        clock.advance(1.5)
        #expect(lock.escapeProgress(at: clock.date) == 0.5)
        lock.tick()
        #expect(lock.isLocked)
        // Releasing early starts over.
        lock.receive(.keyUp(code: KeyboardLockService.escapeKeyCode))
        #expect(lock.escapeProgress(at: clock.date) == 0)
        lock.receive(.keyDown(code: KeyboardLockService.escapeKeyCode, isRepeat: false))
        clock.advance(2)
        // Key repeat does not restart the hold.
        lock.receive(.keyDown(code: KeyboardLockService.escapeKeyCode, isRepeat: true))
        clock.advance(1)
        lock.tick()
        #expect(!lock.isLocked)
        #expect(lock.lastEnd == .escapeHeld)
    }

    @Test func `Escape does not unlock when the user turned that off`() throws {
        let clock = PowerControlClock(), blocker = FakeKeyboardBlocker()
        var preferences = PowerControlPreferences()
        preferences.keyboardLockEscapeUnlocks = false
        let lock = service(clock, blocker: blocker, preferences: preferences)
        try lock.lock(duration: nil)
        lock.receive(.keyDown(code: KeyboardLockService.escapeKeyCode, isRepeat: false))
        clock.advance(10)
        lock.tick()
        #expect(lock.isLocked)
        #expect(lock.escapeProgress(at: clock.date) == 0)
    }

    @Test func `the lock ends with its time or when macOS interrupts it`() throws {
        let clock = PowerControlClock(), blocker = FakeKeyboardBlocker()
        let lock = service(clock, blocker: blocker)
        try lock.lock(duration: 60)
        clock.advance(60)
        lock.tick()
        #expect(!lock.isLocked)
        #expect(lock.lastEnd == .expired)

        try lock.lock(duration: nil)
        blocker.onInterrupted?()
        #expect(!lock.isLocked)
        #expect(lock.lastEnd == .interrupted)
        // Ticking with nothing locked does nothing.
        lock.tick()
    }

    @Test func `locking again starts a fresh session`() throws {
        let clock = PowerControlClock(), blocker = FakeKeyboardBlocker()
        let lock = service(clock, blocker: blocker)
        try lock.lock(duration: 60)
        blocker.onEvent?(.keyDown(code: 2, isRepeat: false))
        #expect(lock.session?.blockedKeys == 1)
        try lock.lock(duration: nil)
        #expect(lock.session?.blockedKeys == 0)
        #expect(lock.session?.endsAt == nil)
        #expect(blocker.started == 2)
        lock.unlock()
    }

    @Test func `sleep and the screen locking release the keyboard`() async throws {
        let blocker = FakeKeyboardBlocker()
        let lock = KeyboardLockService(blocker: blocker, preferences: { PowerControlPreferences() })
        try lock.lock(duration: nil)
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        for _ in 0 ..< 50 where lock.isLocked {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!lock.isLocked)
        #expect(lock.lastEnd == .system)
    }

    /// The real event tap. With Accessibility access it must swallow a key posted to the system;
    /// without it, it must refuse to start rather than lock nothing.
    @Test func `releases reach apps so no key stays down after the lock`() {
        typealias Blocker = CGKeyboardEventBlocker
        // ⌘2 started the lock: letting go of ⌘ must reach the app, or ⌘ stays down there.
        #expect(Blocker.letsThrough(.flagsChanged, flags: [], held: .maskCommand))
        #expect(Blocker.letsThrough(.flagsChanged, flags: .maskCommand, held: [.maskCommand, .maskShift]))
        #expect(Blocker.letsThrough(.flagsChanged, flags: .maskNonCoalesced, held: .maskControl))
        // Pressing a modifier, or trading one for another, is swallowed.
        #expect(!Blocker.letsThrough(.flagsChanged, flags: .maskCommand, held: []))
        #expect(!Blocker.letsThrough(.flagsChanged, flags: .maskShift, held: .maskCommand))
        #expect(!Blocker.letsThrough(.flagsChanged, flags: .maskCommand, held: .maskCommand))
        // Caps Lock toggles, so turning it off is a press too.
        #expect(!Blocker.letsThrough(.flagsChanged, flags: [], held: []))
        #expect(!Blocker.modifierMask.contains(.maskAlphaShift))
        #expect(Blocker.letsThrough(.keyUp, flags: [], held: []))
        #expect(!Blocker.letsThrough(.keyDown, flags: [], held: []))
        #expect(!Blocker.letsThrough(.keyDown, flags: [], held: .maskCommand))
    }

    @Test func `the event tap swallows keys only with access`() async throws {
        let blocker = CGKeyboardEventBlocker()
        defer { blocker.stop() }
        var events: [KeyboardLockEvent] = []
        let started = blocker.start(onEvent: { events.append($0) }, onInterrupted: {})
        guard blocker.isTrusted else {
            #expect(!started)
            return
        }
        #expect(started)
        // F13: harmless if it ever got through.
        let source = CGEventSource(stateID: .hidSystemState)
        CGEvent(keyboardEventSource: source, virtualKey: 105, keyDown: true)?.post(tap: .cghidEventTap)
        CGEvent(keyboardEventSource: source, virtualKey: 105, keyDown: false)?.post(tap: .cghidEventTap)
        for _ in 0 ..< 100 where events.count < 2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(events.contains(.keyDown(code: 105, isRepeat: false)))
        #expect(events.contains(.keyUp(code: 105)))
        blocker.stop()
        events = []
        CGEvent(keyboardEventSource: source, virtualKey: 105, keyDown: true)?.post(tap: .cghidEventTap)
        CGEvent(keyboardEventSource: source, virtualKey: 105, keyDown: false)?.post(tap: .cghidEventTap)
        try await Task.sleep(for: .milliseconds(200))
        #expect(events.isEmpty, "A stopped tap sees nothing")
    }

    @Test func `the ticker unlocks a lock whose time ran out`() async throws {
        let blocker = FakeKeyboardBlocker()
        let lock = KeyboardLockService(blocker: blocker, preferences: { PowerControlPreferences() })
        try lock.lock(duration: 0.1)
        for _ in 0 ..< 100 where lock.isLocked {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(!lock.isLocked)
        #expect(lock.lastEnd == .expired)
    }
}

@Suite("Power control preferences and system settings", .serialized, .exclusiveUIState)
@MainActor
struct PowerControlPreferencesTests {
    @Test func `missing values use the defaults and stored ones win`() throws {
        let defaults = try #require(UserDefaults(suiteName: "power-prefs-" + UUID().uuidString))
        #expect(PowerControlPreferences(defaults: defaults) == PowerControlPreferences())
        defaults.set(60, forKey: PowerControlPreferences.keepAwakeDefaultMinutesKey)
        defaults.set(false, forKey: PowerControlPreferences.keepAwakeShowsMenuBarItemKey)
        defaults.set(false, forKey: PowerControlPreferences.keepAwakeShowsCountdownKey)
        defaults.set(false, forKey: PowerControlPreferences.keepAwakeStopsOnLowBatteryKey)
        defaults.set(0, forKey: PowerControlPreferences.keyboardLockDefaultMinutesKey)
        defaults.set(false, forKey: PowerControlPreferences.keyboardLockEscapeUnlocksKey)
        let preferences = PowerControlPreferences(defaults: defaults)
        #expect(preferences.keepAwakeDefaultDuration == 3600)
        #expect(!preferences.keepAwakeShowsMenuBarItem)
        #expect(!preferences.keepAwakeShowsCountdown)
        #expect(!preferences.keepAwakeStopsOnLowBattery)
        #expect(preferences.keyboardLockDefaultDuration == nil)
        #expect(!preferences.keyboardLockEscapeUnlocks)
        // Out of range values fall back.
        defaults.set(-5, forKey: PowerControlPreferences.keepAwakeDefaultMinutesKey)
        defaults.set(99999, forKey: PowerControlPreferences.keyboardLockDefaultMinutesKey)
        let fallback = PowerControlPreferences(defaults: defaults)
        #expect(fallback.keepAwakeDefaultMinutes == 0)
        #expect(fallback.keyboardLockDefaultMinutes == 10)
        #expect(PowerControlPreferences().keyboardLockDefaultDuration == 600)
    }

    @Test func `pmset output gives the idle times`() {
        let settings = SystemSleepSettings.parse(PowerControlFixtures.pmset)
        #expect(settings == SystemSleepSettings(displayMinutes: 10, systemMinutes: 60))
        #expect(SystemSleepSettings.parse("garbage\n sleep x\n") == SystemSleepSettings())
        #expect(SystemSleepSettings.parse(" displaysleep 0\n").displayMinutes == 0)
    }

    @Test func `the store reads pmset once while fresh`() async {
        let clock = PowerControlClock()
        let runner = FakePMSetRunner(PowerControlFixtures.pmset)
        let store = SystemSleepSettingsStore(runner: runner, now: { clock.date })
        store.refresh()
        store.refresh()
        await store.settle()
        #expect(store.settings == SystemSleepSettings(displayMinutes: 10, systemMinutes: 60))
        store.refresh()
        await store.settle()
        #expect(runner.calls == 1)
        clock.advance(SystemSleepSettingsStore.freshness + 1)
        runner.output = " displaysleep 5\n sleep 0\n"
        store.refresh()
        await store.settle()
        #expect(runner.calls == 2)
        #expect(store.settings == SystemSleepSettings(displayMinutes: 5, systemMinutes: 0))
        // A failed read keeps the last good settings.
        clock.advance(SystemSleepSettingsStore.freshness + 1)
        runner.exitCode = 1
        store.refresh()
        await store.settle()
        #expect(store.settings?.displayMinutes == 5)
    }
}
