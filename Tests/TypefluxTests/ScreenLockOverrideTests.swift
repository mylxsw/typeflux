import Foundation
import Testing
@testable import Typeflux

@Suite(.exclusiveUIState)
@MainActor
struct ScreenLockOverrideTests {
    @Test(arguments: [KeepAwakeEndReason.manual, .expired, .lowBattery])
    func endsAndRestoresOriginalDelay(_ reason: KeepAwakeEndReason) async throws {
        let clock = PowerControlClock()
        let system = FakeScreenLockSettings()
        let directory = recoveryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let recovery = makeOverride(system, directory)
        let assertions = FakePowerAssertions()
        let battery = FakeBattery(.init(onBattery: true, percent: 60))
        let service = KeepAwakeService(assertions: assertions, battery: battery, now: { clock.date },
                                      preferences: { .init() }, schedulesTimers: false, screenLock: recovery)
        try await service.enableWithoutScreenLock(duration: 60)
        #expect(system.delay == .never)
        #expect(Array(assertions.held.values) == [.withoutScreenLock])
        #expect(recovery.hasRecovery)

        switch reason {
        case .manual: service.stop()
        case .expired: clock.advance(60); service.checkExpiry()
        case .lowBattery: battery.status = .init(onBattery: true, percent: 20); service.checkBattery()
        }
        #expect(service.lastEnd == reason)
        #expect(assertions.held.isEmpty)
        await service.stopForTermination()
        #expect(system.delay == .seconds(28800))
        #expect(!recovery.hasRecovery)
    }

    @Test func restartRecoversInterruptedActivationAndRetriesDeniedRestore() async throws {
        let system = FakeScreenLockSettings()
        let directory = recoveryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var previous: ScreenLockOverride? = makeOverride(system, directory)
        system.interruptAfterChanging = true
        await #expect(throws: ScreenLockError.self) { try await previous?.disable() }
        #expect(system.delay == .never)
        #expect(previous?.hasRecovery == true)
        previous = nil

        let recovery = makeOverride(system, directory)
        let service = KeepAwakeService(schedulesTimers: false, screenLock: recovery)
        system.interruptAfterChanging = false
        system.deny = true
        service.retryScreenLockRestore()
        await service.stopForTermination()
        #expect(recovery.hasRecovery)
        #expect(service.needsScreenLockRestore)
        #expect(system.delay == .never)
        system.deny = false
        service.retryScreenLockRestore()
        await service.stopForTermination()
        #expect(!recovery.hasRecovery)
        #expect(!service.needsScreenLockRestore)
        #expect(system.delay == .seconds(28800))
    }

    @Test func noChangeForExistingNeverOrCustomDelay() async throws {
        let system = FakeScreenLockSettings()
        let directory = recoveryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let recovery = makeOverride(system, directory)
        system.delay = .never
        try await recovery.disable()
        try await recovery.restore()
        #expect(system.attempts.isEmpty)
        #expect(!recovery.hasRecovery)
        system.delay = .seconds(20)
        await #expect(throws: ScreenLockError.self) { try await recovery.disable() }
        #expect(system.attempts.isEmpty)
    }

    @Test func externalPasswordDelayTakesPrecedence() async throws {
        let system = FakeScreenLockSettings()
        let directory = recoveryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let recovery = makeOverride(system, directory)
        try await recovery.disable()
        system.delay = .seconds(60)
        try await recovery.restore()
        #expect(!recovery.hasRecovery)
        #expect(system.delay == .seconds(60))
        #expect(system.attempts == [.never])
    }

    @Test func concurrentInstanceCannotRestoreAnActiveOverride() async throws {
        let system = FakeScreenLockSettings()
        let directory = recoveryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = makeOverride(system, directory)
        let second = makeOverride(system, directory)
        try await first.disable()
        await #expect(throws: ScreenLockError.self) { try await second.restore() }
        #expect(system.delay == .never)
        try await first.restore()
        #expect(system.delay == .seconds(28800))
    }

    @Test func refusalAfterJournalingDoesNotStartAnAssertion() async throws {
        let system = FakeScreenLockSettings()
        let directory = recoveryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let recovery = makeOverride(system, directory)
        let assertions = FakePowerAssertions()
        let service = KeepAwakeService(assertions: assertions, schedulesTimers: false, screenLock: recovery)
        system.deny = true
        await #expect(throws: ScreenLockError.self) { try await service.enableWithoutScreenLock(duration: nil) }
        #expect(!service.isActive)
        #expect(assertions.held.isEmpty)
        await service.stopForTermination()
        #expect(!recovery.hasRecovery)
    }

    @Test func assertionFailureRollsBackCompletedChange() async throws {
        let system = FakeScreenLockSettings()
        let directory = recoveryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let recovery = makeOverride(system, directory)
        let assertions = FakePowerAssertions()
        assertions.refuses = true
        let service = KeepAwakeService(assertions: assertions, schedulesTimers: false, screenLock: recovery)
        await #expect(throws: KeepAwakeError.assertionFailed) { try await service.enableWithoutScreenLock(duration: nil) }
        await service.stopForTermination()
        #expect(!service.isActive)
        #expect(system.delay == .seconds(28800))
        #expect(!recovery.hasRecovery)
    }

    @Test func parsesEffectiveStatusOnly() {
        #expect(ScreenLockDelay.parseStatus("sysadminctl[17:21] screenLock delay is 28800 seconds") == .seconds(28800))
        #expect(ScreenLockDelay.parseStatus("sysadminctl[17:21] screenLock delay is immediate") == .seconds(0))
        #expect(ScreenLockDelay.parseStatus("sysadminctl[17:21] screenLock is off") == .never)
        #expect(ScreenLockDelay.parseStatus("Password is required!") == nil)
    }

    private func recoveryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("typeflux-screen-lock-\(UUID())", isDirectory: true)
    }

    private func makeOverride(_ system: FakeScreenLockSettings, _ directory: URL) -> ScreenLockOverride {
        ScreenLockOverride(system: system, journal: directory.appendingPathComponent("recovery.json"))
    }
}

@MainActor
private final class FakeScreenLockSettings: ScreenLockChanging {
    var delay = ScreenLockDelay.seconds(28800)
    var attempts: [ScreenLockDelay] = []
    var deny = false
    var interruptAfterChanging = false

    func currentDelay() async throws -> ScreenLockDelay { delay }

    func changeDelay(from: ScreenLockDelay, to: ScreenLockDelay, targetTitle: String?,
                     beforeSelection: (String) throws -> Void) async throws {
        try beforeSelection("Original delay")
        attempts.append(to)
        if deny { throw ScreenLockError.notApplied }
        delay = to
        if interruptAfterChanging { throw ScreenLockError.notApplied }
    }

    func confirmNoPendingAuthorization() async throws {}
}
