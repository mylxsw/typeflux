import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Typeflux

@Suite("Power control durations and pages", .serialized, .exclusiveUIState)
@MainActor
struct PowerControlLauncherModelTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func state(keepAwake: KeepAwakeSession? = nil, lock: KeyboardLockSession? = nil, permission: Bool = true,
                       preferences: PowerControlPreferences = PowerControlPreferences()) -> PowerControlState {
        PowerControlState(keepAwake: keepAwake, keyboardLock: lock, keyboardPermission: permission,
                          preferences: preferences, now: now)
    }

    @Test(arguments: [
        ("45", 2700.0), ("45m", 2700), ("45 min", 2700), ("45分钟", 2700), ("1.5h", 5400), ("2h", 7200),
        ("2 小时", 7200), ("1h30m", 5400), ("1h 30", 5400), ("90分", 5400), ("3시간", 10800), ("24h", 86400),
        ("1 HOUR", 3600)
    ])
    func `durations parse`(text: String, seconds: Double) {
        #expect(PowerControlDuration.parse(text, now: now) == seconds)
    }

    @Test(arguments: ["", "  ", "abc", "0", "30s", "25h", "30m1h", "1h2h", "1h30m15m", "5 apples", "1..5h", "-5",
                      "25:00", "12:5", "1:2:3", "12:60"])
    func `nonsense does not parse`(text: String) {
        #expect(PowerControlDuration.parse(text, now: now) == nil)
    }

    @Test func `a time of day means the next one`() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Shanghai"))
        let morning = try #require(calendar.date(from: DateComponents(year: 2027, month: 1, day: 5, hour: 9, minute: 0)))
        #expect(PowerControlDuration.parse("18:30", now: morning, calendar: calendar) == 9.5 * 3600)
        #expect(PowerControlDuration.parse("18：30", now: morning, calendar: calendar) == 9.5 * 3600)
        #expect(PowerControlDuration.parse("8:30", now: morning, calendar: calendar) == 23.5 * 3600)
        // Right now would be a whole day: allowed only up to the limit.
        #expect(PowerControlDuration.parse("9:00", now: morning, calendar: calendar) == 86400.0)
        #expect(PowerControlDuration.parse("9:00:00", now: morning, calendar: calendar) == nil)
    }

    @Test func `durations read naturally`() {
        withSystemMonitorLanguage(.english) {
            #expect(PowerControlDuration.label(1800) == "30 min")
            #expect(PowerControlDuration.label(3600) == "1 hr")
            #expect(PowerControlDuration.label(5400) == "1 hr 30 min")
            #expect(PowerControlDuration.label(10) == "1 min")
            #expect(PowerControlDuration.remaining(61) == "2 min")
            #expect(PowerControlDuration.remaining(5) == "1 min")
            #expect(!PowerControlDuration.clock(now).isEmpty)
        }
        withSystemMonitorLanguage(.simplifiedChinese) {
            #expect(PowerControlDuration.label(5400) == "1 小时 30 分钟")
        }
        #expect(PowerControlDuration.countdown(2538) == "42:18")
        #expect(PowerControlDuration.countdown(6138) == "1:42:18")
        #expect(PowerControlDuration.countdown(0.2) == "00:01")
        #expect(PowerControlDuration.countdown(-3) == "00:00")
    }

    @Test func `system settings read as a sentence`() {
        withSystemMonitorLanguage(.english) {
            #expect(SystemSleepSettings(displayMinutes: 10, systemMinutes: 60).summary
                == "Your settings: display off after 10 min idle, sleep after 1 hr idle")
            #expect(SystemSleepSettings(displayMinutes: 0, systemMinutes: nil).summary == "Your settings: display off never")
            #expect(SystemSleepSettings().summary == nil)
        }
    }

    @Test func `keep awake offers the default first, then presets and sleep only`() {
        withSystemMonitorLanguage(.english) {
            let rows = PowerControlLauncherModel.keepAwakeRows(query: "", state: state())
            #expect(rows.map(\.id) == ["forever", "for1800", "for3600", "for7200", "systemOnly"])
            #expect(rows[0].action == .keepAwake(.start(.display, nil)))
            #expect(rows[1].title == "Keep Awake for 30 min")
            #expect(rows[4].action == .keepAwake(.start(.system, nil)))

            var preferences = PowerControlPreferences()
            preferences.keepAwakeDefaultMinutes = 60
            let hour = PowerControlLauncherModel.keepAwakeRows(query: "", state: state(preferences: preferences))
            #expect(hour.map(\.id) == ["for3600", "forever", "for1800", "for7200", "systemOnly"])
            #expect(hour.last?.action == .keepAwake(.start(.system, 3600)))

            preferences.keepAwakeDefaultMinutes = 240
            let four = PowerControlLauncherModel.keepAwakeRows(query: "", state: state(preferences: preferences))
            #expect(four.map(\.id) == ["for14400", "forever", "for1800", "for3600", "for7200", "systemOnly"])
        }
    }

    @Test func `a typed duration leads and nonsense explains itself`() {
        withSystemMonitorLanguage(.english) {
            let rows = PowerControlLauncherModel.keepAwakeRows(query: "45m", state: state())
            #expect(rows.first?.id == "custom")
            #expect(rows.first?.action == .keepAwake(.start(.display, 2700)))
            #expect(rows.last?.action == .keepAwake(.start(.system, 2700)))
            let invalid = PowerControlLauncherModel.keepAwakeRows(query: "soon", state: state())
            #expect(invalid.first?.id == "invalid" && invalid.first?.action == nil)
            #expect(invalid.first?.title == "Couldn’t read this duration")
        }
    }

    @Test func `while on, Return turns it off and the rest adjust it`() {
        withSystemMonitorLanguage(.english) {
            let timed = KeepAwakeSession(mode: .display, startedAt: now, endsAt: now.addingTimeInterval(600))
            let rows = PowerControlLauncherModel.keepAwakeRows(query: "", state: state(keepAwake: timed))
            #expect(rows.map(\.id) == ["stop", "extend", "keepOn", "mode"])
            #expect(rows[0].action == .keepAwake(.stop) && rows[0].tone == .stop)
            #expect(rows[1].action == .keepAwake(.extend(1800)))
            #expect(rows[2].action == .keepAwake(.setDuration(nil)))
            #expect(rows[3].action == .keepAwake(.setMode(.system)))

            let open = KeepAwakeSession(mode: .system, startedAt: now, endsAt: nil)
            let openRows = PowerControlLauncherModel.keepAwakeRows(query: "2h", state: state(keepAwake: open))
            #expect(openRows.map(\.id) == ["custom", "stop", "endIn60", "mode"])
            #expect(openRows[0].action == .keepAwake(.setDuration(7200)))
            #expect(openRows[2].action == .keepAwake(.setDuration(3600)))
            #expect(openRows[3].action == .keepAwake(.setMode(.display)))
            let invalid = PowerControlLauncherModel.keepAwakeRows(query: "x", state: state(keepAwake: open))
            #expect(invalid.first?.id == "invalid")
        }
    }

    @Test func `keyboard lock rows follow access, state and settings`() {
        withSystemMonitorLanguage(.english) {
            let rows = PowerControlLauncherModel.keyboardRows(query: "", state: state())
            #expect(rows.map(\.id) == ["lock600", "lock60", "lock1800", "lockForever"])
            #expect(rows[0].action == .lockKeyboard(600))
            #expect(rows[3].action == .lockKeyboard(nil))
            #expect(rows[3].subtitle.contains("Esc"))

            var preferences = PowerControlPreferences()
            preferences.keyboardLockEscapeUnlocks = false
            preferences.keyboardLockDefaultMinutes = 5
            let custom = PowerControlLauncherModel.keyboardRows(query: "2m", state: state(preferences: preferences))
            #expect(custom.map(\.id) == ["custom", "lock300", "lock60", "lock600", "lock1800", "lockForever"])
            #expect(!custom.last!.subtitle.contains("Esc"))
            preferences.keyboardLockDefaultMinutes = 0
            let forever = PowerControlLauncherModel.keyboardRows(query: "x", state: state(preferences: preferences))
            #expect(forever.map(\.id) == ["invalid", "lockForever", "lock60", "lock600", "lock1800"])

            let needsAccess = PowerControlLauncherModel.keyboardRows(query: "", state: state(permission: false))
            #expect(needsAccess.map(\.action) == [.openAccessibilitySettings])
            let locked = PowerControlLauncherModel.keyboardRows(
                query: "", state: state(lock: KeyboardLockSession(startedAt: now)))
            #expect(locked.map(\.action) == [.unlockKeyboard])
            #expect(PowerControlLauncherModel.rows(for: .lockKeyboard, query: "", state: state()) == rows)
            #expect(PowerControlLauncherModel.rows(for: .keepAwake, query: "", state: state()).first?.id == "forever")
        }
    }

    @Test func `keys move, run and pick by number`() {
        withSystemMonitorLanguage(.english) {
            let model = PowerControlLauncherModel()
            let rows = PowerControlLauncherModel.keepAwakeRows(query: "soon", state: state())
            // The note cannot be chosen: the first real row is the default.
            #expect(model.selectedIndex(in: rows) == 1)
            #expect(model.handle(.up, rows: rows) == .handled)
            #expect(model.selectedIndex(in: rows) == 1)
            #expect(model.handle(.down, rows: rows) == .handled)
            #expect(model.handle(.enter, rows: rows) == .perform(.keepAwake(.start(.display, 1800))))
            for _ in 0 ..< 10 { _ = model.handle(.down, rows: rows) }
            #expect(model.selectedID == "systemOnly")
            #expect(model.handle(.number(1), rows: rows) == .perform(.keepAwake(.start(.display, nil))))
            #expect(model.selectedID == "forever")
            #expect(model.handle(.number(9), rows: rows) == .unhandled)
            #expect(model.handle(.number(0), rows: rows) == .unhandled)
            model.queryChanged()
            #expect(model.selectedID == nil)
            model.select(rows[0])
            #expect(model.selectedID == nil, "A note is never chosen")
            model.select(rows[2])
            #expect(model.selectedID == rows[2].id)
            model.reset()
            #expect(model.selectedID == nil)
            // A chosen row that went away falls back to the default.
            model.select(rows[2])
            let other = PowerControlLauncherModel.keyboardRows(query: "", state: state())
            #expect(model.selectedIndex(in: other) == 0)
            let notes = [PowerControlRow(id: "n", title: "", subtitle: "", symbol: "x", action: nil)]
            #expect(model.handle(.down, rows: notes) == .handled)
            #expect(model.handle(.enter, rows: notes) == .handled)
        }
    }

    @Test func `badges name the state`() {
        withSystemMonitorLanguage(.english) {
            let session = KeepAwakeSession(mode: .display, startedAt: now, endsAt: now.addingTimeInterval(2520))
            #expect(PowerControlStatusBadge.status(.keepAwake, keepAwake: session, keyboardLock: nil, at: now)
                == ("On · 42 min left", true))
            #expect(PowerControlStatusBadge.status(.keepAwake, keepAwake: .init(mode: .display, startedAt: now),
                                                   keyboardLock: nil, at: now) == ("On", true))
            #expect(PowerControlStatusBadge.status(.keepAwake, keepAwake: nil, keyboardLock: nil, at: now) == ("Off", false))
            #expect(PowerControlStatusBadge.status(.lockKeyboard, keepAwake: nil,
                                                   keyboardLock: .init(startedAt: now), at: now) == ("On", true))
            #expect(PowerControlStatusBadge.status(.lockKeyboard, keepAwake: nil, keyboardLock: nil, at: now) == ("Off", false))
            #expect(PowerControlStatusBadge.status(.sleep, keepAwake: nil, keyboardLock: nil, at: now) == ("", false))
            #expect(KeepAwakeStatusItemController.status(session, at: now) == "Keep Awake · 42 min left")
            #expect(KeepAwakeStatusItemController.status(.init(mode: .system, startedAt: now), at: now)
                == "Mac Kept Awake · Until turned off")
        }
    }

    @Test func `every string the pages use exists in every language`() throws {
        let keys = try Self.usedKeys()
        #expect(keys.count > 60)
        for language in AppLanguage.allCases {
            withSystemMonitorLanguage(language) {
                for key in keys {
                    #expect(L(key) != key, "\(key) is missing in \(language.rawValue)")
                }
            }
        }
    }

    /// The `power.` keys passed to `L` in the feature's sources.
    static func usedKeys() throws -> Set<String> {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/Typeflux")
        let files = ["PowerControls/PowerControlDuration.swift", "PowerControls/PowerControlLauncherModel.swift",
                     "PowerControls/PowerControlLauncherView.swift", "PowerControls/KeyboardLockHUD.swift",
                     "PowerControls/KeepAwakeStatusItemController.swift", "PowerControls/PowerControlStatusBadge.swift",
                     "PowerControls/SystemSleepSettings.swift", "PowerControls/PowerControlKeywordSettingsView.swift",
                     "Ask/AskConversationModel+PowerControls.swift"]
        let regex = try NSRegularExpression(pattern: #"L\((?:[^"()]*\?\s*)?"(power\.[A-Za-z0-9.]+)"(?:\s*:\s*"(power\.[A-Za-z0-9.]+)")?"#)
        var keys = Set<String>()
        for file in files {
            let text = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
            for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                for group in 1 ..< match.numberOfRanges {
                    if let range = Range(match.range(at: group), in: text) { keys.insert(String(text[range])) }
                }
            }
        }
        return keys
    }
}

@Suite("Power controls in the launcher", .serialized, .exclusiveUIState)
@MainActor
struct PowerControlLauncherIntegrationTests {
    @MainActor
    struct Harness {
        let fixture: AskTestFixture
        let clock = PowerControlClock()
        let assertions = FakePowerAssertions()
        let blocker = FakeKeyboardBlocker()
        var toasts: [PowerControlToast.Content] { recorder.toasts }
        let recorder = Recorder()
        var model: AskConversationModel { fixture.model }

        final class Recorder {
            var toasts: [PowerControlToast.Content] = []
            var accessibility = 0
        }

        init() throws {
            fixture = try AskTestFixture()
            let clock = clock, assertions = assertions, blocker = blocker, recorder = recorder
            fixture.model.keepAwake = KeepAwakeService(assertions: assertions, battery: FakeBattery(),
                                                       now: { clock.date }, preferences: { PowerControlPreferences() },
                                                       schedulesTimers: false)
            fixture.model.keyboardLock = KeyboardLockService(blocker: blocker, now: { clock.date },
                                                             preferences: { PowerControlPreferences() },
                                                             schedulesTimers: false)
            fixture.model.systemSleepSettings = SystemSleepSettingsStore(runner: FakePMSetRunner(PowerControlFixtures.pmset))
            fixture.model.showPowerControlToast = { recorder.toasts.append($0) }
            fixture.model.openAccessibilitySettings = { recorder.accessibility += 1 }
        }
    }

    @Test func `the commands are registered with keywords for new and existing lists`() {
        #expect(AskSystemCommand.keepAwake.isPowerControl && AskSystemCommand.lockKeyboard.isPowerControl)
        #expect(!AskSystemCommand.cleanScreen.isPowerControl)
        #expect(AskSystemCommand.keepAwake.defaultKeyword == "keepawake")
        #expect(AskSystemCommand.lockKeyboard.defaultKeyword == "lockkeyboard")
        #expect(AskSystemCommand.keepAwake.searchNames.contains("不熄屏"))
        #expect(AskSystemCommand.lockKeyboard.searchNames.contains("键盘锁定"))
        #expect(AskSystemCommand.sleep.keywordAliases.isEmpty)
        #expect(AskPluginRegistry.pluginIDs.contains(AskSystemCommand.keepAwake.id))
        let defaults = AskPluginRegistry.defaultKeywords
        let keepAwake = defaults.first { $0.pluginID == AskSystemCommand.keepAwake.id }
        #expect(keepAwake?.allKeywords.prefix(4) == ["keepawake", "awake", "caffeinate", "不熄屏"])
        let lock = defaults.first { $0.pluginID == AskSystemCommand.lockKeyboard.id }
        #expect(lock?.allKeywords.prefix(3) == ["lockkeyboard", "键盘锁定", "锁键盘"])

        // A list saved before these commands existed gains them, with their aliases.
        let known = AskPluginRegistry.coveredGroups.filter { $0 != AskPluginRegistry.powerControlKeywords }
        let saved = [AskKeyword(keyword: "sleep", pluginID: AskSystemCommand.sleep.id)]
        let migrated = AskPluginRegistry.keywords(saved: saved, known: known)
        #expect(migrated.contains { $0.pluginID == AskSystemCommand.keepAwake.id && $0.allKeywords.contains("awake") })
        #expect(migrated.contains { $0.pluginID == AskSystemCommand.lockKeyboard.id })
        #expect(!migrated.contains { $0.pluginID == AskSystemCommand.cleanScreen.id })
        // Once covered, a removed keyword stays removed.
        let covered = AskPluginRegistry.keywords(saved: saved, known: AskPluginRegistry.coveredGroups)
        #expect(!covered.contains { $0.pluginID == AskSystemCommand.keepAwake.id })
        #expect(AskPluginRegistry.group(of: lock!) == AskPluginRegistry.powerControlKeywords)
        #expect(AskSystemCommandRunner.invocation(for: .keepAwake) == nil)
        #expect(AskSystemCommandRunner.invocation(for: .lockKeyboard) == nil)
        #expect(HelpKeywordGroup.of(pluginID: AskSystemCommand.keepAwake.id, isBuiltIn: true) == .system)
        #expect(AskLauncherFeatureIcons.name(for: lock!) == "system-lockKeyboard")
    }

    @Test func `the plugin only carries what was typed`() async throws {
        withSystemMonitorLanguage(.english) {
            let plugin = AskSystemCommandPlugin(command: .keepAwake)
            #expect(plugin.placeholder(selectionLines: nil).contains("45m"))
            #expect(AskSystemCommandPlugin(command: .lockKeyboard).placeholder(selectionLines: nil).contains("5m"))
            #expect(AskSystemCommandPlugin(command: .sleep).placeholder(selectionLines: nil) == AskSystemCommand.sleep.title)
        }
        let plugin = AskSystemCommandPlugin(command: .keepAwake)
        let keyword = AskKeyword(keyword: "awake", pluginID: plugin.id)
        let request = AskPluginRequest(text: "45m", origin: .argument, keyword: keyword, options: [:],
                                       interfaceLanguage: .english)
        let plan = await plugin.plan(request)
        #expect(plan.mode == .live && plan.actions.isEmpty)
        #expect(try await plugin.run(request, plan: plan, progress: { _ in }).body == "45m")
        var selection = request
        selection.origin = .selection
        #expect(try await plugin.run(selection, plan: plan, progress: { _ in }).body.isEmpty)
        let sleep = AskSystemCommandPlugin(command: .sleep)
        #expect(await sleep.plan(request).mode == .onSubmit)
    }

    @Test func `the keyword opens the page and Return switches Keep Awake on and off`() throws {
        try withSystemMonitorLanguage(.english) {
            let harness = try Harness()
            let model = harness.model
            defer { model.resetSession() }
            model.launcherDraft.text = "awake"
            #expect(model.enterLauncherKeywordFromText(pluginID: AskSystemCommand.keepAwake.id))
            #expect(model.powerControlCommand == .keepAwake)
            #expect(model.powerControlRows().first?.id == "forever")
            #expect(model.handlePowerControlKey(.down) == .stay)
            #expect(model.handlePowerControlKey(.up) == .stay)
            #expect(model.handlePowerControlKey(.number(42)) == nil)
            #expect(model.handlePowerControlKey(.enter) == .close)
            #expect(model.keepAwake.session?.endsAt == nil)
            #expect(harness.assertions.held.count == 1)
            #expect(harness.toasts.last?.title == "Keep Awake On")
            #expect(harness.toasts.last?.subtitle == "Until turned off")
            #expect(model.powerControlBadge(for: AskKeyword(keyword: "awake", pluginID: AskSystemCommand.keepAwake.id)) == "On")

            model.launcherDraft.text = "awake"
            #expect(model.enterLauncherKeywordFromText(pluginID: AskSystemCommand.keepAwake.id))
            #expect(model.powerControlRows().first?.id == "stop")
            #expect(model.handlePowerControlKey(.enter) == .close)
            #expect(model.keepAwake.session == nil)
            #expect(harness.assertions.held.isEmpty)
            #expect(harness.toasts.last?.title == "Keep Awake Off")
        }
    }

    @Test func `a typed duration and the adjustments reach the service`() throws {
        try withSystemMonitorLanguage(.english) {
            let harness = try Harness()
            let model = harness.model
            defer { model.resetSession() }
            model.launcherDraft.text = "awake 45m"
            #expect(model.enterLauncherKeywordFromText(pluginID: AskSystemCommand.keepAwake.id))
            #expect(model.launcherDraft.text == "45m")
            #expect(model.handlePowerControlKey(.enter) == .close)
            #expect(model.keepAwake.session?.endsAt == harness.clock.date.addingTimeInterval(2700))
            #expect(harness.toasts.last?.subtitle.hasPrefix("45 min · Ends at") == true)
            #expect(model.performPowerControl(.keepAwake(.extend(1800))) == .close)
            #expect(model.keepAwake.session?.endsAt == harness.clock.date.addingTimeInterval(4500))
            #expect(model.performPowerControl(.keepAwake(.setMode(.system))) == .close)
            #expect(harness.toasts.last?.title == "Mac Kept Awake")
            #expect(model.performPowerControl(.keepAwake(.setDuration(nil))) == .close)
            #expect(model.keepAwake.session?.endsAt == nil)
            harness.assertions.refuses = true
            #expect(model.performPowerControl(.keepAwake(.setMode(.display))) == .stay)
            #expect(model.commandFeedback == "macOS didn’t allow keeping the Mac awake. Try again.")
            #expect(model.keepAwakeToast(for: .extend(60)) != nil)
            model.keepAwake.stop()
            #expect(model.keepAwakeToast(for: .extend(60)) == nil)
        }
    }

    @Test func `search, the directory and settings open the page instead of running`() throws {
        try withSystemMonitorLanguage(.english) {
            let harness = try Harness()
            let model = harness.model
            defer { model.resetSession() }
            #expect(model.performSystemCommand(.lockKeyboard) == .stay)
            #expect(model.powerControlCommand == .lockKeyboard)
            #expect(model.powerControlRows().first?.id == "lock600")
            _ = model.plugins.deactivate()
            let entry = try #require(model.launcherSearchEntries(language: .english)
                .first { $0.command == .keepAwake })
            #expect(model.enterLauncherSearchEntry(entry) == .stay)
            #expect(model.powerControlCommand == .keepAwake)
            _ = model.plugins.deactivate()
            let directory = model.launcherKeywordDirectory(language: .english)
            let row = try #require(directory.first { $0.keyword.pluginID == AskSystemCommand.keepAwake.id })
            #expect(row.badge == "Off")
            #expect(directory.first { $0.keyword.pluginID == AskSystemCommand.sleep.id }?.badge == nil)
            #expect(model.enterSelectedLauncherKeyword(row.keyword, run: false) == .stay)
            #expect(model.powerControlCommand == .keepAwake)
        }
    }

    @Test func `lock keyboard locks, asks for access and unlocks`() throws {
        try withSystemMonitorLanguage(.english) {
            let harness = try Harness()
            let model = harness.model
            defer { model.resetSession() }
            harness.blocker.isTrusted = false
            #expect(model.performSystemCommand(.lockKeyboard) == .stay)
            #expect(model.powerControlRows().map(\.action) == [.openAccessibilitySettings])
            #expect(model.handlePowerControlKey(.enter) == .stay)
            #expect(harness.recorder.accessibility == 1)
            #expect(model.performPowerControl(.lockKeyboard(60)) == .stay)
            #expect(model.commandFeedback == "Accessibility access needed")

            harness.blocker.isTrusted = true
            #expect(model.handlePowerControlKey(.enter) == .close)
            #expect(model.keyboardLock.session?.endsAt == harness.clock.date.addingTimeInterval(600))
            #expect(harness.blocker.isRunning)
            #expect(model.powerControlBadge(for: AskKeyword(keyword: "k", pluginID: AskSystemCommand.lockKeyboard.id)) == "On")
            #expect(model.performPowerControl(.unlockKeyboard) == .stay)
            #expect(!model.keyboardLock.isLocked)
        }
    }

    @Test func `the menu bar item follows Keep Awake and its menu changes it`() throws {
        try withSystemMonitorLanguage(.english) {
            let clock = PowerControlClock()
            let service = KeepAwakeService(assertions: FakePowerAssertions(), battery: FakeBattery(), now: { clock.date },
                                           preferences: { PowerControlPreferences() }, schedulesTimers: false)
            var preferences = PowerControlPreferences()
            let controller = KeepAwakeStatusItemController(service: service, now: { clock.date },
                                                           preferences: { preferences })
            controller.start()
            defer { controller.stop() }
            #expect(!controller.isVisible)
            try service.start(mode: .display, duration: 2538)
            #expect(controller.isVisible)
            #expect(controller.title == " 42:18")
            let menu = NSMenu()
            controller.menuNeedsUpdate(menu)
            #expect(menu.items.map(\.title).contains("Turn Off Keep Awake"))
            #expect(menu.items.first?.title == "Keep Awake · 43 min left")
            controller.extend()
            #expect(service.session?.endsAt == clock.date.addingTimeInterval(2538 + 1800))
            controller.keepOn()
            controller.update(service.session)
            #expect(controller.title == "")
            controller.switchMode()
            #expect(service.session?.mode == .system)
            preferences.keepAwakeShowsMenuBarItem = false
            controller.update(service.session)
            #expect(!controller.isVisible)
            preferences.keepAwakeShowsMenuBarItem = true
            preferences.keepAwakeShowsCountdown = false
            try service.start(mode: .display, duration: 60)
            #expect(controller.title == "")
            controller.turnOff()
            #expect(!controller.isVisible)
            controller.menuNeedsUpdate(menu)
            #expect(menu.items.isEmpty)
        }
    }

    @Test func `the HUD shows while locked and its button unlocks`() throws {
        let blocker = FakeKeyboardBlocker()
        let lock = KeyboardLockService(blocker: blocker, preferences: { PowerControlPreferences() }, schedulesTimers: false)
        let hud = KeyboardLockHUDController(service: lock)
        hud.start()
        defer { hud.stop() }
        #expect(!hud.isVisible)
        try lock.lock(duration: 60)
        #expect(hud.isVisible)
        let panel = try #require(NSApp.windows.first { $0.identifier == KeyboardLockHUDController.identifier && $0.isVisible })
        #expect(!panel.canBecomeKey)
        #expect(panel.collectionBehavior.contains(.canJoinAllSpaces))
        lock.unlock()
        #expect(!hud.isVisible)
    }

    @Test func `the HUD grows with its text so Unlock stays whole`() async throws {
        // In Chinese the key row, not the notice above it, is the widest part of the bar.
        try await withSystemMonitorLanguageAsync(.simplifiedChinese) {
            let lock = KeyboardLockService(blocker: FakeKeyboardBlocker(), preferences: { PowerControlPreferences() },
                                           schedulesTimers: false)
            let hud = KeyboardLockHUDController(service: lock)
            hud.start()
            defer { hud.stop() }
            try lock.lock(duration: 60)
            let panel = try #require(NSApp.windows.first {
                $0.identifier == KeyboardLockHUDController.identifier && $0.isVisible
            })
            let before = panel.frame
            // The first stopped key adds "· 已拦截 12 次按键" to the detail line.
            for _ in 0 ..< 12 { lock.receive(.keyDown(code: 0, isRepeat: false)) }
            for _ in 0 ..< 50 where panel.frame.width == before.width {
                try await Task.sleep(for: .milliseconds(20))
            }
            let content = try #require(panel.contentView)
            content.layoutSubtreeIfNeeded()
            #expect(panel.frame.width > before.width)
            #expect(panel.frame.size == content.fittingSize)
            #expect(abs(panel.frame.midX - before.midX) <= 1, "The bar stays centred")
            hud.fitToContent()
            #expect(panel.frame.size == content.fittingSize)
        }
    }

    @Test func `the coordinator starts once and lets everything go on stop`() throws {
        let clock = PowerControlClock()
        let keepAwake = KeepAwakeService(assertions: FakePowerAssertions(), battery: FakeBattery(), now: { clock.date },
                                         preferences: { PowerControlPreferences() }, schedulesTimers: false)
        let lock = KeyboardLockService(blocker: FakeKeyboardBlocker(), preferences: { PowerControlPreferences() },
                                       schedulesTimers: false)
        let coordinator = PowerControlsCoordinator(keepAwake: keepAwake, keyboardLock: lock)
        coordinator.start()
        coordinator.start()
        #expect(coordinator.isStarted)
        try keepAwake.start(mode: .display, duration: nil)
        try lock.lock(duration: nil)
        coordinator.stop()
        #expect(!coordinator.isStarted && !keepAwake.isActive && !lock.isLocked)
        coordinator.stop()
    }
}
