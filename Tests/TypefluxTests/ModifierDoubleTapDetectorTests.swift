import AppKit
@testable import Typeflux
import XCTest

final class ModifierDoubleTapDetectorTests: XCTestCase {
    private let leftCommand = 55
    private let rightCommand = HotkeyBinding.rightCommandKeyCode
    private let leftShift = 56
    private let command = UInt(NSEvent.ModifierFlags.command.rawValue)
    private let shift = UInt(NSEvent.ModifierFlags.shift.rawValue)
    private let option = UInt(NSEvent.ModifierFlags.option.rawValue)
    private let function = UInt(NSEvent.ModifierFlags.function.rawValue)

    private func tap(_ detector: inout ModifierDoubleTapDetector, key: Int, flag: UInt,
                     at time: TimeInterval, hold: TimeInterval = 0.08) -> Int? {
        XCTAssertNil(detector.handle(type: .flagsChanged, keyCode: key, flags: flag, timestamp: time))
        return detector.handle(type: .flagsChanged, keyCode: key, flags: 0, timestamp: time + hold)
    }

    func testTwoQuickTapsOfLeftCommandFireOnTheSecondRelease() {
        var detector = ModifierDoubleTapDetector()
        XCTAssertNil(tap(&detector, key: leftCommand, flag: command, at: 10))
        XCTAssertEqual(tap(&detector, key: leftCommand, flag: command, at: 10.25), leftCommand)
        // The gesture is consumed; a third tap starts over.
        XCTAssertNil(tap(&detector, key: leftCommand, flag: command, at: 10.5))
    }

    func testSlowSecondTapStartsANewGesture() {
        var detector = ModifierDoubleTapDetector()
        XCTAssertNil(tap(&detector, key: leftCommand, flag: command, at: 10))
        XCTAssertNil(tap(&detector, key: leftCommand, flag: command, at: 11))
        XCTAssertEqual(tap(&detector, key: leftCommand, flag: command, at: 11.3), leftCommand)
    }

    func testHoldingTheModifierIsNotATap() {
        var detector = ModifierDoubleTapDetector()
        XCTAssertNil(tap(&detector, key: leftCommand, flag: command, at: 10, hold: 0.6))
        XCTAssertNil(tap(&detector, key: leftCommand, flag: command, at: 11))
    }

    func testTypedKeyBetweenTapsBreaksTheGesture() {
        var detector = ModifierDoubleTapDetector()
        XCTAssertNil(tap(&detector, key: leftCommand, flag: command, at: 10))
        XCTAssertNil(detector.handle(type: .keyDown, keyCode: 8, flags: 0, timestamp: 10.15))
        XCTAssertNil(tap(&detector, key: leftCommand, flag: command, at: 10.25))
    }

    func testCommandShortcutIsNotATap() {
        var detector = ModifierDoubleTapDetector()
        XCTAssertNil(tap(&detector, key: leftCommand, flag: command, at: 10))
        // ⌘C: Command down, C down/up, Command up.
        XCTAssertNil(detector.handle(type: .flagsChanged, keyCode: leftCommand, flags: command, timestamp: 10.2))
        XCTAssertNil(detector.handle(type: .keyDown, keyCode: 8, flags: command, timestamp: 10.22))
        XCTAssertNil(detector.handle(type: .keyUp, keyCode: 8, flags: command, timestamp: 10.24))
        XCTAssertNil(detector.handle(type: .flagsChanged, keyCode: leftCommand, flags: 0, timestamp: 10.26))
    }

    func testModifierChordIsNotATap() {
        var detector = ModifierDoubleTapDetector()
        XCTAssertNil(tap(&detector, key: leftCommand, flag: command, at: 10))
        XCTAssertNil(detector.handle(type: .flagsChanged, keyCode: leftCommand, flags: command, timestamp: 10.2))
        XCTAssertNil(detector.handle(type: .flagsChanged, keyCode: leftShift, flags: command | shift, timestamp: 10.21))
        XCTAssertNil(detector.handle(type: .flagsChanged, keyCode: leftShift, flags: command, timestamp: 10.22))
        XCTAssertNil(detector.handle(type: .flagsChanged, keyCode: leftCommand, flags: 0, timestamp: 10.23))
    }

    func testLeftAndRightCommandAreDifferentKeys() {
        var detector = ModifierDoubleTapDetector()
        XCTAssertNil(tap(&detector, key: leftCommand, flag: command, at: 10))
        XCTAssertNil(tap(&detector, key: rightCommand, flag: command, at: 10.2))
        XCTAssertEqual(tap(&detector, key: rightCommand, flag: command, at: 10.4), rightCommand)
    }

    func testNonModifierFlagsChangeResets() {
        var detector = ModifierDoubleTapDetector()
        XCTAssertNil(tap(&detector, key: leftCommand, flag: command, at: 10))
        // Caps Lock reports flagsChanged but is not a tap modifier.
        XCTAssertNil(detector.handle(type: .flagsChanged, keyCode: 57, flags: 0, timestamp: 10.1))
        XCTAssertNil(tap(&detector, key: leftCommand, flag: command, at: 10.2))
    }

    // MARK: - Bindings

    func testLoneModifierDoubleTapBinding() {
        XCTAssertTrue(HotkeyBinding(keyCode: leftCommand, modifierFlags: command, pressCount: 2).isLoneModifierDoubleTap)
        XCTAssertTrue(HotkeyBinding.rightCommandAsk.isLoneModifierDoubleTap)
        XCTAssertTrue(HotkeyBinding(keyCode: 63, modifierFlags: function, pressCount: 2).isLoneModifierDoubleTap)
        XCTAssertFalse(HotkeyBinding(keyCode: leftCommand, modifierFlags: command).isLoneModifierDoubleTap)
        XCTAssertFalse(HotkeyBinding(keyCode: 8, modifierFlags: command, pressCount: 2).isLoneModifierDoubleTap)
        XCTAssertFalse(HotkeyBinding(keyCode: leftCommand, modifierFlags: command | shift, pressCount: 2)
            .isLoneModifierDoubleTap)
        XCTAssertEqual(HotkeyFormat.display(HotkeyBinding(keyCode: leftCommand, modifierFlags: command, pressCount: 2)),
                       "⌘(L)×2")
    }

    func testDoubleTapRoutesToTheOneShotShortcutThatOwnsTheKey() {
        let doubleCommand = HotkeyBinding(keyCode: leftCommand, modifierFlags: command, pressCount: 2)
        let doubleShift = HotkeyBinding(keyCode: leftShift, modifierFlags: shift, pressCount: 2)
        XCTAssertEqual(EventTapHotkeyService.modifierDoubleTapAction(
            keyCode: leftCommand, history: doubleCommand, screenshot: doubleShift, persona: nil), .history)
        XCTAssertEqual(EventTapHotkeyService.modifierDoubleTapAction(
            keyCode: leftShift, history: doubleCommand, screenshot: doubleShift, persona: nil), .screenshot)
        XCTAssertEqual(EventTapHotkeyService.modifierDoubleTapAction(
            keyCode: leftShift, history: nil, screenshot: nil, persona: doubleShift), .personaPicker)
        XCTAssertNil(EventTapHotkeyService.modifierDoubleTapAction(
            keyCode: rightCommand, history: doubleCommand, screenshot: nil, persona: nil))
        // A plain chord never answers a double tap.
        XCTAssertNil(EventTapHotkeyService.modifierDoubleTapAction(
            keyCode: leftCommand, history: .defaultHistory, screenshot: nil, persona: nil))
    }

    // MARK: - Conflicts

    func testHistoryDoubleTapOnLeftCommandIsFreeWithDefaults() {
        let doubleCommand = HotkeyBinding(keyCode: leftCommand, modifierFlags: command, pressCount: 2)
        let assignments: [HotkeyTarget: HotkeyBinding] = [
            .builtIn(.activation): .defaultActivation, .builtIn(.auxiliary): .defaultAuxiliary,
            .builtIn(.ask): .defaultAsk, .builtIn(.screenshot): .defaultScreenshot
        ]
        XCTAssertNil(HotkeyConflictChecker.check(doubleCommand, for: .builtIn(.history), among: assignments).problem)
    }

    func testOneShotDoubleTapCannotShareAVoiceModifier() {
        let doubleFn = HotkeyBinding(keyCode: 63, modifierFlags: function, pressCount: 2)
        XCTAssertEqual(
            HotkeyConflictChecker.check(doubleFn, for: .builtIn(.history),
                                        among: [.builtIn(.activation): .defaultActivation]).problem,
            .taken(.builtIn(.activation))
        )
        // And the other way round: hold to talk on a key a one-shot double tap already uses.
        XCTAssertEqual(
            HotkeyConflictChecker.check(.rightOptionActivation, for: .builtIn(.activation),
                                        among: [.builtIn(.screenshot): .rightOptionAsk]).problem,
            .taken(.builtIn(.screenshot))
        )
    }

    func testAskKeepsSharingItsKeyWithHoldToTalk() {
        XCTAssertNil(HotkeyConflictChecker.check(.rightCommandAsk, for: .builtIn(.ask),
                                                 among: [.builtIn(.activation): .rightCommandActivation]).problem)
    }

    func testOneShotDoubleTapCannotReuseTheAskDoubleTap() {
        XCTAssertEqual(
            HotkeyConflictChecker.check(.rightCommandAsk, for: .builtIn(.history),
                                        among: [.builtIn(.ask): .rightCommandAsk]).problem,
            .taken(.builtIn(.ask))
        )
    }

    // MARK: - Recorder

    func testRecorderCapturesLeftCommandDoubleTapForOneShotTargets() {
        let recorder = HotkeyRecorder()
        var recorded: HotkeyBinding?
        recorder.start(allowsModifierDoubleTap: true) { recorded = $0 }
        defer { recorder.stop() }
        for (flags, time) in [(command, 1.0), (UInt(0), 1.08), (command, 1.2), (UInt(0), 1.28)] {
            _ = recorder.processRecordedEvent(eventType: .flagsChanged, keyCode: leftCommand,
                                              modifierFlags: flags, isRepeat: false, timestamp: time)
        }
        XCTAssertEqual(recorded?.keyCode, leftCommand)
        XCTAssertEqual(recorded?.modifierFlags, command)
        XCTAssertEqual(recorded?.pressCount, 2)
        XCTAssertFalse(recorder.isRecording)
    }

    func testRecorderIgnoresLeftCommandDoubleTapWhenNotAllowed() {
        let recorder = HotkeyRecorder()
        var recorded: HotkeyBinding?
        recorder.start { recorded = $0 }
        defer { recorder.stop() }
        for (flags, time) in [(command, 1.0), (UInt(0), 1.08), (command, 1.2), (UInt(0), 1.28)] {
            _ = recorder.processRecordedEvent(eventType: .flagsChanged, keyCode: leftCommand,
                                              modifierFlags: flags, isRepeat: false, timestamp: time)
        }
        XCTAssertNil(recorded)
        XCTAssertTrue(recorder.isRecording)
    }
}
