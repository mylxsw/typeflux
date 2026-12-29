import Foundation

/// A change to Keep Awake that a row or a menu item asks for.
enum KeepAwakeCommand: Equatable, Sendable {
    case start(KeepAwakeMode, TimeInterval?)
    case stop
    case extend(TimeInterval)
    case setDuration(TimeInterval?)
    case setMode(KeepAwakeMode)
    case restoreScreenLock
}

/// One choice on the Keep Awake or Lock Keyboard page.
struct PowerControlRow: Identifiable, Equatable {
    enum Action: Equatable {
        case keepAwake(KeepAwakeCommand)
        case lockKeyboard(TimeInterval?)
        case unlockKeyboard
        case openAccessibilitySettings
    }

    enum Tone: Equatable { case normal, stop }

    var id: String
    var title: String
    var subtitle: String
    var symbol: String
    /// Nil for a note that cannot be chosen, such as a duration that could not be read.
    var action: Action?
    var tone: Tone = .normal
}

/// Everything the page shows, read from the services at one moment.
struct PowerControlState: Equatable {
    var keepAwake: KeepAwakeSession?
    var keyboardLock: KeyboardLockSession?
    var keyboardPermission: Bool
    var preferences: PowerControlPreferences
    var now: Date
    var needsScreenLockRestore = false
}

enum PowerControlKey: Equatable {
    case up, down, enter, number(Int)
}

enum PowerControlEffect: Equatable {
    case handled
    case unhandled
    case perform(PowerControlRow.Action)
}

/// The Keep Awake and Lock Keyboard pages in the launcher: which choices they offer for the
/// current state and what was typed, which one is chosen, and what the keys do.
@MainActor
final class PowerControlLauncherModel: ObservableObject {
    static let presetMinutes = [30, 60, 120]
    static let lockPresetMinutes = [1, 10, 30]

    /// The chosen row, by id so it stays put while the rows refresh; nil chooses the default.
    @Published private(set) var selectedID: String?

    func reset() {
        selectedID = nil
    }

    func select(_ row: PowerControlRow) {
        guard row.action != nil else { return }
        selectedID = row.id
    }

    func selectedIndex(in rows: [PowerControlRow]) -> Int? {
        if let selectedID, let index = rows.firstIndex(where: { $0.id == selectedID && $0.action != nil }) {
            return index
        }
        return rows.firstIndex { $0.action != nil }
    }

    func handle(_ key: PowerControlKey, rows: [PowerControlRow]) -> PowerControlEffect {
        let choosable = rows.indices.filter { rows[$0].action != nil }
        switch key {
        case .up, .down:
            guard !choosable.isEmpty else { return .handled }
            let current = selectedIndex(in: rows).flatMap { choosable.firstIndex(of: $0) } ?? 0
            let next = key == .up ? max(0, current - 1) : min(choosable.count - 1, current + 1)
            selectedID = rows[choosable[next]].id
            return .handled
        case .enter:
            guard let index = selectedIndex(in: rows), let action = rows[index].action else { return .handled }
            return .perform(action)
        case let .number(number):
            // ⌘1… picks the choices in order, skipping notes.
            guard number >= 1, number <= choosable.count, let action = rows[choosable[number - 1]].action else {
                return .unhandled
            }
            selectedID = rows[choosable[number - 1]].id
            return .perform(action)
        }
    }

    /// When the typed text changes the rows, the default leads again.
    func queryChanged() {
        selectedID = nil
    }

    // MARK: Rows

    static func rows(for command: AskSystemCommand, query: String, state: PowerControlState) -> [PowerControlRow] {
        switch command {
        case .lockKeyboard: keyboardRows(query: query, state: state)
        default: keepAwakeRows(query: query, state: state)
        }
    }

    /// A row for what was typed: the parsed duration, a note when it cannot be read, or nothing.
    private static func typed(_ query: String, now: Date) -> (seconds: TimeInterval?, invalid: Bool) {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return (nil, false) }
        let seconds = PowerControlDuration.parse(text, now: now)
        return (seconds, seconds == nil)
    }

    private static func invalidRow() -> PowerControlRow {
        PowerControlRow(id: "invalid", title: L("power.duration.invalid"), subtitle: L("power.duration.examples"),
                        symbol: "questionmark.circle", action: nil)
    }

    private static func until(_ seconds: TimeInterval, _ key: String, now: Date) -> String {
        L(key, PowerControlDuration.clock(now.addingTimeInterval(seconds)))
    }

    static func keepAwakeRows(query: String, state: PowerControlState) -> [PowerControlRow] {
        let now = state.now
        let typed = typed(query, now: now)
        var rows: [PowerControlRow] = []
        if let session = state.keepAwake {
            if let seconds = typed.seconds {
                rows.append(.init(id: "custom", title: L("power.keepAwake.changeTo", PowerControlDuration.label(seconds)),
                                  subtitle: until(seconds, "power.keepAwake.endsAt", now: now), symbol: "timer",
                                  action: .keepAwake(.setDuration(seconds))))
            } else if typed.invalid {
                rows.append(invalidRow())
            }
            rows.append(.init(id: "stop", title: L("power.keepAwake.turnOff"), subtitle: L("power.keepAwake.turnOff.detail"),
                              symbol: "stop.circle.fill", action: .keepAwake(.stop), tone: .stop))
            if let endsAt = session.endsAt {
                let extension30 = TimeInterval(30 * 60)
                let extended = max(endsAt, now).addingTimeInterval(extension30)
                rows.append(.init(id: "extend", title: L("power.keepAwake.extend", PowerControlDuration.label(extension30)),
                                  subtitle: L("power.keepAwake.endsAt", PowerControlDuration.clock(extended)),
                                  symbol: "plus.circle", action: .keepAwake(.extend(extension30))))
                rows.append(.init(id: "keepOn", title: L("power.keepAwake.keepOn"), subtitle: L("power.keepAwake.keepOn.detail"),
                                  symbol: "infinity", action: .keepAwake(.setDuration(nil))))
            } else {
                rows.append(.init(id: "endIn60", title: L("power.keepAwake.endIn", PowerControlDuration.label(3600)),
                                  subtitle: until(3600, "power.keepAwake.endsAt", now: now), symbol: "timer",
                                  action: .keepAwake(.setDuration(3600))))
            }
            rows.append(session.mode == .display
                ? .init(id: "mode", title: L("power.keepAwake.switchToSystem"), subtitle: L("power.keepAwake.systemOnly.detail"),
                        symbol: "display", action: .keepAwake(.setMode(.system)))
                : .init(id: "mode", title: L("power.keepAwake.switchToDisplay"), subtitle: L("power.keepAwake.display.detail"),
                        symbol: "sun.max", action: .keepAwake(.setMode(.display))))
            if session.mode == .withoutScreenLock {
                rows.append(.init(id: "modeSystem", title: L("power.keepAwake.switchToSystem"),
                                  subtitle: L("power.keepAwake.systemOnly.detail"), symbol: "display",
                                  action: .keepAwake(.setMode(.system))))
            }
            if session.mode != .withoutScreenLock, !state.needsScreenLockRestore {
                rows.append(unlockedRow(command: .setMode(.withoutScreenLock)))
            }
            if state.needsScreenLockRestore { rows.append(restoreRow()) }
            return rows
        }
        if let seconds = typed.seconds {
            rows.append(.init(id: "custom", title: L("power.keepAwake.for", PowerControlDuration.label(seconds)),
                              subtitle: until(seconds, "power.keepAwake.endsAt", now: now), symbol: "timer",
                              action: .keepAwake(.start(.display, seconds))))
        } else if typed.invalid {
            rows.append(invalidRow())
        }
        var presets: [TimeInterval?] = [nil] + presetMinutes.map { TimeInterval($0 * 60) }
        // A default outside the presets (4 hours) still gets its row, in order.
        if let preferred = state.preferences.keepAwakeDefaultDuration, !presets.contains(preferred) {
            presets.append(preferred)
            presets = [nil] + presets.compactMap { $0 }.sorted().map { Optional($0) }
        }
        let preferred = state.preferences.keepAwakeDefaultDuration
        // The default comes first, so Return (and the first ⌘ number) does what settings say.
        presets = presets.filter { $0 == preferred } + presets.filter { $0 != preferred }
        for seconds in presets {
            if let seconds {
                rows.append(.init(id: "for\(Int(seconds))", title: L("power.keepAwake.for", PowerControlDuration.label(seconds)),
                                  subtitle: until(seconds, "power.keepAwake.endsAt", now: now), symbol: "timer",
                                  action: .keepAwake(.start(.display, seconds))))
            } else {
                rows.append(.init(id: "forever", title: L("power.keepAwake.forever"), subtitle: L("power.keepAwake.forever.detail"),
                                  symbol: "cup.and.saucer.fill", action: .keepAwake(.start(.display, nil))))
            }
        }
        rows.append(.init(id: "systemOnly", title: L("power.keepAwake.systemOnly"),
                          subtitle: L("power.keepAwake.systemOnly.detail"), symbol: "display",
                          action: .keepAwake(.start(.system, typed.seconds ?? preferred))))
        if state.needsScreenLockRestore {
            rows.append(restoreRow())
        } else {
            rows.append(unlockedRow(command: .start(.withoutScreenLock, typed.seconds ?? preferred)))
        }
        return rows
    }

    private static func unlockedRow(command: KeepAwakeCommand) -> PowerControlRow {
        .init(id: "withoutScreenLock", title: L("power.keepAwake.unlocked"), subtitle: L("power.keepAwake.unlocked.detail"),
              symbol: "lock.open", action: .keepAwake(command))
    }

    private static func restoreRow() -> PowerControlRow {
        .init(id: "restoreScreenLock", title: L("power.keepAwake.restore"),
              subtitle: L("power.keepAwake.restore.detail"), symbol: "lock", action: .keepAwake(.restoreScreenLock))
    }

    static func keyboardRows(query: String, state: PowerControlState) -> [PowerControlRow] {
        if state.keyboardLock != nil {
            return [.init(id: "unlock", title: L("power.keyboardLock.unlock"), subtitle: L("power.keyboardLock.unlock.detail"),
                          symbol: "lock.open.fill", action: .unlockKeyboard, tone: .stop)]
        }
        guard state.keyboardPermission else {
            return [.init(id: "permission", title: L("power.keyboardLock.permission.action"),
                          subtitle: L("power.keyboardLock.permission.detail"), symbol: "hand.raised.fill",
                          action: .openAccessibilitySettings)]
        }
        let now = state.now
        let typed = typed(query, now: now)
        let escape = state.preferences.keyboardLockEscapeUnlocks
        var rows: [PowerControlRow] = []
        if let seconds = typed.seconds {
            rows.append(.init(id: "custom", title: L("power.keyboardLock.for", PowerControlDuration.label(seconds)),
                              subtitle: until(seconds, "power.keyboardLock.endsAt", now: now), symbol: "timer",
                              action: .lockKeyboard(seconds)))
        } else if typed.invalid {
            rows.append(invalidRow())
        }
        let preferred = state.preferences.keyboardLockDefaultDuration
        var presets: [TimeInterval?] = lockPresetMinutes.map { TimeInterval($0 * 60) }
        if let preferred, !presets.contains(preferred) { presets.append(preferred) }
        presets = presets.compactMap { $0 }.sorted().map { Optional($0) } + [nil]
        presets = presets.filter { $0 == preferred } + presets.filter { $0 != preferred }
        for seconds in presets {
            if let seconds {
                rows.append(.init(id: "lock\(Int(seconds))", title: L("power.keyboardLock.for", PowerControlDuration.label(seconds)),
                                  subtitle: until(seconds, "power.keyboardLock.endsAt", now: now),
                                  symbol: seconds == preferred ? "lock.fill" : "timer", action: .lockKeyboard(seconds)))
            } else {
                rows.append(.init(id: "lockForever", title: L("power.keyboardLock.forever"),
                                  subtitle: L(escape ? "power.keyboardLock.forever.detail" : "power.keyboardLock.forever.detailNoEscape"),
                                  symbol: "infinity", action: .lockKeyboard(nil)))
            }
        }
        return rows
    }
}
