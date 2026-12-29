import Foundation
import IOKit.ps
import IOKit.pwr_mgt

/// Which idle behavior Keep Awake changes.
enum KeepAwakeMode: String, Sendable, CaseIterable {
    /// The screen stays on and the Mac does not sleep while idle.
    case display
    /// The screen may turn off; the Mac keeps running (downloads, renders, remote sessions).
    case system
    /// The display may turn off, with automatic password locking temporarily disabled.
    case withoutScreenLock
}

/// A running Keep Awake: when it started and, when timed, when it ends.
struct KeepAwakeSession: Equatable, Sendable {
    var mode: KeepAwakeMode
    var startedAt: Date
    var endsAt: Date?

    func remaining(at now: Date) -> TimeInterval? {
        endsAt.map { max(0, $0.timeIntervalSince(now)) }
    }

    /// The share of a timed session still left, for the countdown ring.
    func fractionRemaining(at now: Date) -> Double? {
        guard let endsAt else { return nil }
        let total = endsAt.timeIntervalSince(startedAt)
        guard total > 0 else { return 0 }
        return min(1, max(0, endsAt.timeIntervalSince(now) / total))
    }
}

enum KeepAwakeEndReason: Equatable, Sendable {
    case manual, expired, lowBattery
}

enum KeepAwakeError: Error, Equatable {
    /// macOS refused the power assertion.
    case assertionFailed
}

/// Holds a power assertion for as long as the system should stay awake.
protocol PowerAssertionProviding: AnyObject {
    func acquire(_ mode: KeepAwakeMode, reason: String) -> UInt32?
    func release(_ id: UInt32)
}

final class IOKitPowerAssertions: PowerAssertionProviding {
    func acquire(_ mode: KeepAwakeMode, reason: String) -> UInt32? {
        // The idle-only assertion types: a manual sleep, closing the lid or a low battery still win.
        let type = mode == .display ? "PreventUserIdleDisplaySleep" : "PreventUserIdleSystemSleep"
        var id = IOPMAssertionID(0)
        let result = IOPMAssertionCreateWithName(type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                 reason as CFString, &id)
        return result == kIOReturnSuccess ? id : nil
    }

    func release(_ id: UInt32) {
        IOPMAssertionRelease(id)
    }
}

struct BatteryStatus: Equatable, Sendable {
    var onBattery: Bool
    var percent: Int
}

protocol BatteryStatusReading {
    func read() -> BatteryStatus?
}

/// The internal battery's charge and whether the Mac runs on it; nil on a desktop.
struct IOKitBatteryReader: BatteryStatusReading {
    func read() -> BatteryStatus? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        let providing = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?
        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue()
                as? [String: Any],
                description["Type"] as? String == "InternalBattery",
                let current = description["Current Capacity"] as? Int,
                let maximum = description["Max Capacity"] as? Int, maximum > 0 else { continue }
            return BatteryStatus(onBattery: providing == "Battery Power", percent: current * 100 / maximum)
        }
        return nil
    }
}

/// Keeps the Mac awake on request: one power assertion, an optional end time and a guard
/// that lets go when the battery runs low. Ends with the process, as assertions do.
@MainActor
final class KeepAwakeService: ObservableObject {
    static let shared = KeepAwakeService(screenLock: ScreenLockOverride(
        system: SystemScreenLockSettings(),
        journal: TypefluxDataDirectories.data.appendingPathComponent("keep-awake-screen-lock-recovery.json")
    ))
    static let lowBatteryPercent = 20
    static let batteryCheckInterval: TimeInterval = 60

    @Published private(set) var session: KeepAwakeSession?
    @Published private(set) var lastEnd: KeepAwakeEndReason?
    @Published private(set) var needsScreenLockRestore = false

    private let assertions: any PowerAssertionProviding
    private let battery: any BatteryStatusReading
    private let now: () -> Date
    private let preferences: () -> PowerControlPreferences
    private let schedulesTimers: Bool
    private let screenLock: ScreenLockOverride?
    private var enablingWithoutScreenLock = false
    private var cancelEnable = false
    private var restoringScreenLock: Task<Void, Never>?
    private var assertionID: UInt32?
    /// The battery was already low when this session started; only a further drop ends it.
    private var startedOnLowBattery = false
    private var expiry: Task<Void, Never>?
    private var batteryWatch: Task<Void, Never>?

    init(assertions: any PowerAssertionProviding = IOKitPowerAssertions(),
         battery: any BatteryStatusReading = IOKitBatteryReader(),
         now: @escaping () -> Date = Date.init,
         preferences: @escaping () -> PowerControlPreferences = { .current },
         schedulesTimers: Bool = true,
         screenLock: ScreenLockOverride? = nil) {
        self.assertions = assertions
        self.battery = battery
        self.now = now
        self.preferences = preferences
        self.schedulesTimers = schedulesTimers
        self.screenLock = screenLock
    }

    var isActive: Bool { session != nil }

    /// Starts, or restarts with new choices, keeping the Mac awake for `duration` (nil: until stopped).
    func start(mode: KeepAwakeMode, duration: TimeInterval?) throws {
        guard mode != .withoutScreenLock, !enablingWithoutScreenLock else { throw ScreenLockError.unavailable }
        try startSession(mode: mode, duration: duration)
    }

    private func startSession(mode: KeepAwakeMode, duration: TimeInterval?) throws {
        let previousMode = session?.mode
        let date = now()
        try hold(mode)
        session = KeepAwakeSession(mode: mode, startedAt: date, endsAt: duration.map { date.addingTimeInterval($0) })
        startedOnLowBattery = isBatteryLow()
        lastEnd = nil
        reschedule()
        if previousMode == .withoutScreenLock, mode != previousMode { retryScreenLockRestore() }
    }

    func stop(_ reason: KeepAwakeEndReason = .manual) {
        cancelEnable = true
        guard let session else { return }
        releaseAssertion()
        self.session = nil
        lastEnd = reason
        expiry?.cancel(); expiry = nil
        batteryWatch?.cancel(); batteryWatch = nil
        if session.mode == .withoutScreenLock { retryScreenLockRestore() }
    }

    /// Pushes a timed session's end back; a session without an end stays as it is.
    func extend(by seconds: TimeInterval) {
        guard var current = session, let endsAt = current.endsAt else { return }
        let date = now()
        let latest = date.addingTimeInterval(PowerControlDuration.maximum)
        current.endsAt = min(max(endsAt, date).addingTimeInterval(seconds), latest)
        // The ring shows the share left of the whole span, so a longer span starts it over.
        current.startedAt = date
        session = current
        reschedule()
    }

    /// Ends after `seconds` from now, or never.
    func setDuration(_ seconds: TimeInterval?) {
        guard var current = session else { return }
        let date = now()
        current.startedAt = date
        current.endsAt = seconds.map { date.addingTimeInterval($0) }
        session = current
        reschedule()
    }

    func setMode(_ mode: KeepAwakeMode) throws {
        guard mode != .withoutScreenLock, !enablingWithoutScreenLock else { throw ScreenLockError.unavailable }
        let previousMode = session?.mode
        try changeMode(mode)
        if previousMode == .withoutScreenLock { retryScreenLockRestore() }
    }

    private func changeMode(_ mode: KeepAwakeMode) throws {
        guard var current = session, current.mode != mode else { return }
        try hold(mode)
        current.mode = mode
        session = current
    }

    func enableWithoutScreenLock(duration: TimeInterval?, switchingMode: Bool = false) async throws {
        guard let screenLock, !enablingWithoutScreenLock, restoringScreenLock == nil
        else { throw ScreenLockError.unavailable }
        if session?.mode == .withoutScreenLock { return }
        if switchingMode, session == nil { throw CancellationError() }
        enablingWithoutScreenLock = true
        cancelEnable = false
        defer {
            enablingWithoutScreenLock = false
            if session?.mode != .withoutScreenLock { retryScreenLockRestore() }
        }
        try await screenLock.disable()
        guard !cancelEnable else { throw CancellationError() }
        if switchingMode {
            try changeMode(.withoutScreenLock)
        } else {
            try startSession(mode: .withoutScreenLock, duration: duration)
        }
    }

    func retryScreenLockRestore() {
        guard let screenLock, screenLock.hasRecovery, session?.mode != .withoutScreenLock,
              !enablingWithoutScreenLock, restoringScreenLock == nil else { return }
        restoringScreenLock = Task { [weak self] in
            defer { self?.restoringScreenLock = nil }
            do {
                try await screenLock.restore()
                self?.needsScreenLockRestore = false
            } catch {
                self?.needsScreenLockRestore = true
            }
        }
    }

    func stopForTermination() async {
        stop()
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(44)
        while enablingWithoutScreenLock || restoringScreenLock != nil {
            guard clock.now < deadline, !Task.isCancelled else { return }
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    /// Ends a timed session whose time has come.
    func checkExpiry() {
        guard let endsAt = session?.endsAt, endsAt <= now() else { return }
        stop(.expired)
    }

    /// Lets the Mac sleep again once it runs on a low battery, unless the user turned that off.
    func checkBattery() {
        guard session != nil, preferences().keepAwakeStopsOnLowBattery else { return }
        let low = isBatteryLow()
        if !low { startedOnLowBattery = false }
        guard low, !startedOnLowBattery else { return }
        stop(.lowBattery)
    }

    private func isBatteryLow() -> Bool {
        guard let status = battery.read() else { return false }
        return status.onBattery && status.percent <= Self.lowBatteryPercent
    }

    /// Takes the new assertion before letting go of the old one, so there is no gap.
    private func hold(_ mode: KeepAwakeMode) throws {
        let reason = mode == .display ? "Typeflux Keep Awake: keeping the display on"
            : "Typeflux Keep Awake: keeping the Mac from sleeping"
        guard let id = assertions.acquire(mode, reason: reason) else { throw KeepAwakeError.assertionFailed }
        releaseAssertion()
        assertionID = id
    }

    private func releaseAssertion() {
        if let assertionID { assertions.release(assertionID) }
        assertionID = nil
    }

    private func reschedule() {
        guard schedulesTimers else { return }
        expiry?.cancel(); expiry = nil
        if let endsAt = session?.endsAt {
            let delay = max(0, endsAt.timeIntervalSince(now()))
            expiry = Task { [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }
                self?.checkExpiry()
            }
        }
        guard batteryWatch == nil else { return }
        batteryWatch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Self.batteryCheckInterval))
                guard !Task.isCancelled, let self, self.session != nil else { return }
                self.checkBattery()
            }
        }
    }
}
