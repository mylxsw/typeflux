import Foundation

enum ScreenLockDelay: Equatable {
    case never
    case seconds(Int)

    static let settingsChoices: [Self] = [0, 5, 60, 300, 900, 3600, 14400, 28800].map(Self.seconds) + [.never]

    static func parseStatus(_ output: String) -> Self? {
        for line in output.split(whereSeparator: \.isNewline) {
            if line.hasSuffix("screenLock is off") { return .never }
            if line.hasSuffix("screenLock delay is immediate") { return .seconds(0) }
            guard let range = line.range(of: "screenLock delay is "), line.hasSuffix(" seconds"),
                  let seconds = Int(line[range.upperBound...].dropLast(" seconds".count)), seconds >= 0 else { continue }
            return .seconds(seconds)
        }
        return nil
    }
}

enum ScreenLockError: Error {
    case unavailable, accessRequired, unsupportedDelay, notApplied, restorationPending
}

@MainActor
protocol ScreenLockChanging {
    func currentDelay() async throws -> ScreenLockDelay
    func changeDelay(from: ScreenLockDelay, to: ScreenLockDelay, targetTitle: String?,
                     beforeSelection: (String) throws -> Void) async throws
    /// An interrupted activation may still have an open macOS password sheet.
    func confirmNoPendingAuthorization() async throws
}

/// Only the original delay is persisted. The system owns authentication and its dialog.
@MainActor
final class ScreenLockOverride {
    private struct Recovery: Codable {
        var seconds: Int
        var title: String
        var confirmedDisabled = false
    }

    private let system: any ScreenLockChanging
    private let journal: URL
    private var lease: Int32 = -1

    init(system: any ScreenLockChanging, journal: URL) {
        self.system = system
        self.journal = journal
    }

    deinit { if lease >= 0 { close(lease) } }

    var hasRecovery: Bool { FileManager.default.fileExists(atPath: journal.path) }

    func disable() async throws {
        guard !hasRecovery else { throw ScreenLockError.restorationPending }
        try acquireLease()
        defer { if !hasRecovery { releaseLease() } }
        guard !hasRecovery else { throw ScreenLockError.restorationPending }
        let original = try await system.currentDelay()
        guard case let .seconds(seconds) = original else { return }
        guard ScreenLockDelay.settingsChoices.contains(original) else { throw ScreenLockError.unsupportedDelay }
        var recovery = Recovery(seconds: seconds, title: "")
        try await system.changeDelay(from: original, to: .never, targetTitle: nil) { title in
            recovery.title = title
            try save(recovery)
        }
        guard try await system.currentDelay() == .never else { throw ScreenLockError.notApplied }
        recovery.confirmedDisabled = true
        try save(recovery)
    }

    func restore() async throws {
        guard hasRecovery else { return }
        try acquireLease()
        defer { releaseLease() }
        guard hasRecovery else { return }
        let recovery = try JSONDecoder().decode(Recovery.self, from: Data(contentsOf: journal))
        let original = ScreenLockDelay.seconds(recovery.seconds)
        guard ScreenLockDelay.settingsChoices.contains(original) else { throw ScreenLockError.unsupportedDelay }
        var current = try await system.currentDelay()
        if current != .never, !recovery.confirmedDisabled {
            try await system.confirmNoPendingAuthorization()
            current = try await system.currentDelay()
        }
        if current == .never {
            try await system.changeDelay(from: current, to: original, targetTitle: recovery.title) { _ in }
            guard try await system.currentDelay() == original else { throw ScreenLockError.notApplied }
        }
        // A password delay selected elsewhere takes precedence.
        try FileManager.default.removeItem(at: journal)
    }

    private func save(_ recovery: Recovery) throws {
        try JSONEncoder().encode(recovery).write(to: journal, options: .atomic)
    }

    private func acquireLease() throws {
        guard lease < 0 else { return }
        try FileManager.default.createDirectory(at: journal.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(journal.appendingPathExtension("lock").path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw ScreenLockError.unavailable }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            throw ScreenLockError.restorationPending
        }
        lease = fd
    }

    private func releaseLease() {
        if lease >= 0 { close(lease) }
        lease = -1
    }
}
