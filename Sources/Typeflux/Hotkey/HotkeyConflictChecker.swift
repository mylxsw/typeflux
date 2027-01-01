import AppKit
import Foundation

/// One check for every global shortcut: Typeflux's own, the feature shortcuts and the
/// keyword shortcuts. Pure, so the rules are tested without the settings window.
enum HotkeyConflictChecker {
    enum Problem: Equatable {
        /// A gesture that this target does not support.
        case gesture
        /// No ⌘, ⌥ or ⌃ (and not an F key): it would fire while typing.
        case needsModifier
        /// Another Typeflux shortcut already has these keys.
        case taken(HotkeyTarget)
    }

    struct Result: Equatable {
        var problem: Problem?
        /// A common macOS shortcut (⌘C, ⌃Space…): allowed, with a warning.
        var overridesSystemShortcut = false

        var canSave: Bool {
            problem == nil
        }
    }

    static let functionKeyCodes: Set<Int> = [
        122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90
    ]

    /// Checks `binding` for `target` against every other assigned shortcut.
    static func check(_ binding: HotkeyBinding, for target: HotkeyTarget,
                      among assignments: [HotkeyTarget: HotkeyBinding]) -> Result {
        if !allowsGestures(target), !(target == .action(.ring) && binding.isSingleModifierTrigger) {
            if binding.isModifierOnlyTrigger || binding.isModifierDoubleTapTrigger || (binding.pressCount ?? 1) > 1
                || binding.modifierKeyCodes != nil || HotkeyBinding.modifierFlag(for: binding.keyCode) != 0 {
                return Result(problem: .gesture)
            }
            if !hasCommandModifier(binding), !functionKeyCodes.contains(binding.keyCode) {
                return Result(problem: .needsModifier)
            }
        }
        if let owner = owner(of: binding, excluding: target, among: assignments) {
            return Result(problem: .taken(owner))
        }
        return Result(overridesSystemShortcut: isCommonSystemShortcut(binding))
    }

    /// A binding restored by a feature switch may be dormant even though its value is saved.
    /// Preserve existing assignments, then consider restored groups in enablement order.
    static func retainingOwners(
        in candidates: [HotkeyTarget: HotkeyBinding],
        restoredPriorities: [HotkeyTarget: Int]
    ) -> [HotkeyTarget: HotkeyBinding] {
        var owners = candidates.filter { restoredPriorities[$0.key] == nil }
        for priority in Set(restoredPriorities.values).sorted() {
            let group = orderedTargets(restoredPriorities.keys.filter { restoredPriorities[$0] == priority })
            for target in group {
                guard let binding = candidates[target],
                      owner(of: binding, excluding: target, among: owners) == nil else { continue }
                owners[target] = binding
            }
        }
        return owners
    }

    /// The shortcut that already has `binding`, in page order so the answer is stable.
    static func owner(of binding: HotkeyBinding, excluding target: HotkeyTarget,
                      among assignments: [HotkeyTarget: HotkeyBinding]) -> HotkeyTarget? {
        orderedTargets(assignments.keys).first { other in
            guard other != target, let existing = assignments[other] else { return false }
            // A ring press must not also become another action on the second tap.
            let sharesRingModifier = (target == .action(.ring) && binding.isSingleModifierTrigger
                || other == .action(.ring) && existing.isSingleModifierTrigger)
                && binding.physicalModifierKeys == existing.physicalModifierKeys
                && binding.modifierFlags == existing.modifierFlags
            return sharesRingModifier || sharesTappedModifier(target, binding, other, existing)
                || existing.signature == binding.signature || existing.conflicts(with: binding)
        }
    }

    /// The one-shot shortcuts that can fire on a double tap of a lone modifier.
    static let modifierDoubleTapTargets: Set<HotkeyTarget> = [
        .builtIn(.persona), .builtIn(.history), .builtIn(.screenshot)
    ]

    /// Each tap of a one-shot double tap would also press a shortcut that owns a single
    /// press of the same physical modifier (hold to talk on Fn, the ring on ⌥…).
    private static func sharesTappedModifier(_ target: HotkeyTarget, _ binding: HotkeyBinding,
                                             _ other: HotkeyTarget, _ existing: HotkeyBinding) -> Bool {
        func collides(_ doubleTap: HotkeyBinding, owner: HotkeyTarget, with single: HotkeyBinding) -> Bool {
            modifierDoubleTapTargets.contains(owner) && doubleTap.isLoneModifierDoubleTap
                && (single.isSingleModifierTrigger || single.isModifierOnlyTrigger)
                && single.keyCode == doubleTap.keyCode
        }
        return collides(binding, owner: target, with: existing) || collides(existing, owner: other, with: binding)
    }

    /// Typeflux's own shortcuts keep accepting what they always did; voice input needs
    /// gestures, and the others were never limited.
    static func allowsGestures(_ target: HotkeyTarget) -> Bool {
        if case .builtIn = target {
            return true
        }
        return false
    }

    static func hasCommandModifier(_ binding: HotkeyBinding) -> Bool {
        let flags = NSEvent.ModifierFlags(rawValue: binding.modifierFlags)
        return !flags.isDisjoint(with: [.command, .option, .control])
    }

    /// Shortcuts most Mac apps or macOS itself use.
    static func isCommonSystemShortcut(_ binding: HotkeyBinding) -> Bool {
        let flags = NSEvent.ModifierFlags(rawValue: binding.modifierFlags)
            .intersection([.command, .option, .control, .shift])
        return commonSystemShortcuts.contains { $0.keyCode == binding.keyCode && $0.flags == flags }
    }

    private struct SystemShortcut {
        let keyCode: Int
        let flags: NSEvent.ModifierFlags
    }

    private static let commonSystemShortcuts: [SystemShortcut] = {
        let command: NSEvent.ModifierFlags = .command
        let commandShift: NSEvent.ModifierFlags = [.command, .shift]
        // A S D F Z X C V Q W T N O P H M , Tab Space ` and screenshots ⇧⌘3/4/5.
        let commandKeys = [0, 1, 2, 3, 6, 7, 8, 9, 12, 13, 17, 45, 31, 35, 4, 46, 43, 48, 49, 50]
        return commandKeys.map { SystemShortcut(keyCode: $0, flags: command) }
            + [20, 21, 23, 6].map { SystemShortcut(keyCode: $0, flags: commandShift) }
            + [123, 124, 125, 126].map { SystemShortcut(keyCode: $0, flags: .control) }
            + [SystemShortcut(keyCode: 49, flags: .control), SystemShortcut(keyCode: 49, flags: [.control, .command]),
               SystemShortcut(keyCode: 49, flags: [.command, .option]), SystemShortcut(
                   keyCode: 53,
                   flags: [.command, .option]
               )]
    }()

    private static func orderedTargets(_ targets: some Sequence<HotkeyTarget>) -> [HotkeyTarget] {
        targets.sorted { rank($0) < rank($1) }
    }

    private static func rank(_ target: HotkeyTarget) -> String {
        switch target {
        case let .builtIn(builtIn):
            "0\(BuiltInHotkey.allCases.firstIndex(of: builtIn) ?? 0)"
        case let .action(action):
            "1\(AppHotkeyAction.allCases.firstIndex(of: action) ?? 0)"
        case let .window(action):
            "3" + action.rawValue
        case let .keyword(id):
            "2\(id.uuidString)"
        }
    }
}
