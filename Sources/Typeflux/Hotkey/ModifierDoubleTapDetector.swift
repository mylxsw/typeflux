import Foundation

/// Recognizes a double tap of one modifier key on its own (⌘ ⌘, ⌥ ⌥, ⇧ ⇧, ⌃ ⌃, Fn Fn).
///
/// A tap is a press and release of a single modifier with nothing else held and no
/// other key in between, so ⌘C, ⌘-click chords and held modifiers never count. The
/// detector only observes events; it never asks for them to be consumed, so the
/// modifier keeps working everywhere else.
struct ModifierDoubleTapDetector {
    /// Longer presses are holds, not taps.
    static let maximumTapDuration: TimeInterval = 0.35

    private var pressedKeys = Set<Int>()
    private var held: (keyCode: Int, since: TimeInterval)?
    private var lastTap: (keyCode: Int, releasedAt: TimeInterval)?

    /// Returns the physical key code of a modifier that was just double tapped.
    mutating func handle(type: HotkeyPhysicalEventType, keyCode: Int, flags: UInt,
                         timestamp: TimeInterval) -> Int? {
        guard type == .flagsChanged else {
            // Any typed key breaks the gesture, including a key pressed between taps.
            reset()
            return nil
        }
        let mask = HotkeyBinding.modifierFlag(for: keyCode)
        guard mask != 0 else {
            reset()
            return nil
        }

        let isRelease = flags & mask == 0 || pressedKeys.contains(keyCode)
        if isRelease { pressedKeys.remove(keyCode) } else { pressedKeys.insert(keyCode) }
        pressedKeys = pressedKeys.filter { flags & HotkeyBinding.modifierFlag(for: $0) != 0 }

        if !isRelease {
            // Only a lone modifier starts a tap; a second modifier turns it into a chord.
            guard pressedKeys == [keyCode], flags == mask else {
                reset()
                return nil
            }
            if let lastTap, lastTap.keyCode != keyCode
                || timestamp - lastTap.releasedAt > HotkeyGestureArbiter.doubleTapMaximumInterval {
                self.lastTap = nil
            }
            held = (keyCode, timestamp)
            return nil
        }

        guard let held, held.keyCode == keyCode, pressedKeys.isEmpty,
              timestamp - held.since <= Self.maximumTapDuration else {
            reset()
            return nil
        }
        self.held = nil
        if let lastTap, lastTap.keyCode == keyCode {
            self.lastTap = nil
            return keyCode
        }
        lastTap = (keyCode, timestamp)
        return nil
    }

    mutating func reset() {
        held = nil
        lastTap = nil
    }
}
