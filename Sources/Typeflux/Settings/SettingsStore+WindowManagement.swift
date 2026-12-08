import AppKit

extension SettingsStore {
    var windowManagementEnabled: Bool {
        get { defaults.object(forKey: "windowManagement.enabled") as? Bool ?? true }
        set {
            defaults.set(newValue, forKey: "windowManagement.enabled")
            NotificationCenter.default.post(name: .hotkeySettingsDidChange, object: self)
        }
    }

    var windowManagementGap: Int {
        get { Self.normalizedWindowGap(defaults.integer(forKey: "windowManagement.gap")) }
        set { defaults.set(Self.normalizedWindowGap(newValue), forKey: "windowManagement.gap") }
    }

    var windowShortcutRepeat: WindowShortcutRepeat {
        get {
            defaults.string(forKey: "windowManagement.repeat").flatMap(WindowShortcutRepeat.init(rawValue:)) ?? .cycle
        }
        set { defaults.set(newValue.rawValue, forKey: "windowManagement.repeat") }
    }

    var windowHotkeys: [WindowAction: HotkeyBinding] {
        get {
            guard let data = defaults.data(forKey: "windowManagement.hotkeys"),
                  let decoded = try? JSONDecoder().decode([String: HotkeyBinding].self, from: data) else { return [:] }
            return decoded.reduce(into: [:]) { result, pair in
                if let action = WindowAction(rawValue: pair.key) { result[action] = pair.value }
            }
        }
        set {
            let encoded = Dictionary(uniqueKeysWithValues: newValue.map { ($0.key.rawValue, $0.value) })
            guard let data = try? JSONEncoder().encode(encoded) else { return }
            defaults.set(data, forKey: "windowManagement.hotkeys")
            NotificationCenter.default.post(name: .hotkeySettingsDidChange, object: self)
        }
    }

    func setWindowHotkey(_ binding: HotkeyBinding?, for action: WindowAction) {
        var bindings = windowHotkeys
        bindings[action] = binding
        windowHotkeys = bindings
    }

    func applyWindowHotkeyPresets(isAvailable: (HotkeyBinding) -> Bool) {
        var bindings = windowHotkeys
        var assignments = hotkeyAssignments
        let modifiers = NSEvent.ModifierFlags([.control, .option]).rawValue
        for action in WindowAction.allCases where bindings[action] == nil {
            guard let code = action.presetKeyCode else { continue }
            let binding = HotkeyBinding(keyCode: code, modifierFlags: modifiers)
            let target = HotkeyTarget.window(action)
            guard HotkeyConflictChecker.check(binding, for: target, among: assignments).canSave,
                  isAvailable(binding) else { continue }
            bindings[action] = binding
            assignments[target] = binding
        }
        if bindings != windowHotkeys { windowHotkeys = bindings }
    }

    private static func normalizedWindowGap(_ gap: Int) -> Int {
        min(max(gap, 0), 40) / 2 * 2
    }
}
