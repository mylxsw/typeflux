import Foundation

/// What the user chose for Keep Awake and Lock Keyboard, kept in the app's defaults.
struct PowerControlPreferences: Equatable, Sendable {
    static let keepAwakeDefaultMinutesKey = "powerControls.keepAwake.defaultMinutes"
    static let keepAwakeShowsMenuBarItemKey = "powerControls.keepAwake.showsMenuBarItem"
    static let keepAwakeShowsCountdownKey = "powerControls.keepAwake.showsCountdown"
    static let keepAwakeStopsOnLowBatteryKey = "powerControls.keepAwake.stopsOnLowBattery"
    static let keyboardLockDefaultMinutesKey = "powerControls.keyboardLock.defaultMinutes"
    static let keyboardLockEscapeUnlocksKey = "powerControls.keyboardLock.escapeUnlocks"

    /// Return's duration choices in settings; 0 means until turned off.
    static let keepAwakeMinuteChoices = [0, 30, 60, 120, 240]
    static let keyboardLockMinuteChoices = [1, 5, 10, 30, 0]

    /// Minutes Return keeps the Mac awake for; 0 keeps it awake until turned off.
    var keepAwakeDefaultMinutes = 0
    var keepAwakeShowsMenuBarItem = true
    var keepAwakeShowsCountdown = true
    var keepAwakeStopsOnLowBattery = true
    /// Minutes Return locks the keyboard for; 0 locks it until unlocked.
    var keyboardLockDefaultMinutes = 10
    /// Holding Escape for three seconds unlocks, for when the pointer cannot be used.
    var keyboardLockEscapeUnlocks = true

    init() {}

    init(defaults: UserDefaults) {
        keepAwakeDefaultMinutes = Self.minutes(defaults, Self.keepAwakeDefaultMinutesKey, fallback: 0)
        keepAwakeShowsMenuBarItem = Self.flag(defaults, Self.keepAwakeShowsMenuBarItemKey, fallback: true)
        keepAwakeShowsCountdown = Self.flag(defaults, Self.keepAwakeShowsCountdownKey, fallback: true)
        keepAwakeStopsOnLowBattery = Self.flag(defaults, Self.keepAwakeStopsOnLowBatteryKey, fallback: true)
        keyboardLockDefaultMinutes = Self.minutes(defaults, Self.keyboardLockDefaultMinutesKey, fallback: 10)
        keyboardLockEscapeUnlocks = Self.flag(defaults, Self.keyboardLockEscapeUnlocksKey, fallback: true)
    }

    static var current: PowerControlPreferences {
        PowerControlPreferences(defaults: .standard)
    }

    /// The default duration in seconds; nil until turned off.
    var keepAwakeDefaultDuration: TimeInterval? {
        keepAwakeDefaultMinutes > 0 ? TimeInterval(keepAwakeDefaultMinutes * 60) : nil
    }

    var keyboardLockDefaultDuration: TimeInterval? {
        keyboardLockDefaultMinutes > 0 ? TimeInterval(keyboardLockDefaultMinutes * 60) : nil
    }

    private static func minutes(_ defaults: UserDefaults, _ key: String, fallback: Int) -> Int {
        guard defaults.object(forKey: key) != nil else { return fallback }
        let value = defaults.integer(forKey: key)
        // A day is the longest a single choice may last; anything else falls back.
        return (0 ... 24 * 60).contains(value) ? value : fallback
    }

    private static func flag(_ defaults: UserDefaults, _ key: String, fallback: Bool) -> Bool {
        defaults.object(forKey: key) == nil ? fallback : defaults.bool(forKey: key)
    }
}
