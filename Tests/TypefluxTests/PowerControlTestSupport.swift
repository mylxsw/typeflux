import Foundation
@testable import Typeflux

/// A clock tests move by hand.
@MainActor
final class PowerControlClock {
    var date: Date

    init(_ date: Date = Date(timeIntervalSince1970: 1_800_000_000)) {
        self.date = date
    }

    func advance(_ seconds: TimeInterval) {
        date = date.addingTimeInterval(seconds)
    }
}

/// Records the assertions Keep Awake takes and lets go of, without touching the real power manager.
final class FakePowerAssertions: PowerAssertionProviding {
    var refuses = false
    private(set) var held: [UInt32: KeepAwakeMode] = [:]
    private(set) var acquired: [KeepAwakeMode] = []
    private(set) var reasons: [String] = []
    private var next: UInt32 = 1

    func acquire(_ mode: KeepAwakeMode, reason: String) -> UInt32? {
        guard !refuses else { return nil }
        let id = next
        next += 1
        held[id] = mode
        acquired.append(mode)
        reasons.append(reason)
        return id
    }

    func release(_ id: UInt32) {
        held[id] = nil
    }
}

final class FakeBattery: BatteryStatusReading {
    var status: BatteryStatus?

    init(_ status: BatteryStatus? = nil) {
        self.status = status
    }

    func read() -> BatteryStatus? { status }
}

/// Stands in for the session event tap.
@MainActor
final class FakeKeyboardBlocker: KeyboardEventBlocking {
    var isTrusted = true
    var refusesStart = false
    private(set) var started = 0
    private(set) var stopped = 0
    private(set) var onEvent: (@MainActor (KeyboardLockEvent) -> Void)?
    private(set) var onInterrupted: (@MainActor () -> Void)?

    var isRunning: Bool { onEvent != nil }

    func start(onEvent: @escaping @MainActor (KeyboardLockEvent) -> Void,
               onInterrupted: @escaping @MainActor () -> Void) -> Bool {
        guard !refusesStart else { return false }
        started += 1
        self.onEvent = onEvent
        self.onInterrupted = onInterrupted
        return true
    }

    func stop() {
        stopped += 1
        onEvent = nil
        onInterrupted = nil
    }
}

/// Answers `pmset -g` with fixed output.
final class FakePMSetRunner: ProcessCommandRunning {
    var output: String
    var exitCode: Int32 = 0
    private(set) var calls = 0

    init(_ output: String) {
        self.output = output
    }

    func run(executablePath _: String, arguments _: [String], environment _: [String: String]?,
             currentDirectoryURL _: URL?) async throws -> ProcessCommandResult {
        calls += 1
        return ProcessCommandResult(stdout: output, stderr: "", exitCode: exitCode)
    }
}

enum PowerControlFixtures {
    static let pmset = """
    System-wide power settings:
    Currently in use:
     standby              1
     Sleep On Power Button 1
     hibernatefile        /var/vm/sleepimage
     powernap             1
     networkoversleep     0
     disksleep            10
     sleep                60 (sleep prevented by coreaudiod)
     hibernatemode        3
     ttyskeepawake        1
     displaysleep         10
     tcpkeepalive         1
     lowpowermode         0
     womp                 1
    """
}
