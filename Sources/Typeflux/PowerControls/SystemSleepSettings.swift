import Foundation

/// When macOS turns the display off and puts the Mac to sleep while idle, in minutes; 0 is never.
struct SystemSleepSettings: Equatable, Sendable {
    var displayMinutes: Int?
    var systemMinutes: Int?

    /// Reads the active power settings from `pmset -g`.
    static func parse(_ output: String) -> SystemSleepSettings {
        var settings = SystemSleepSettings()
        for line in output.split(whereSeparator: \.isNewline) {
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count >= 2, let minutes = Int(fields[1]), minutes >= 0 else { continue }
            switch fields[0] {
            case "displaysleep": settings.displayMinutes = minutes
            case "sleep": settings.systemMinutes = minutes
            default: continue
            }
        }
        return settings
    }

    /// "Display off after 10 min idle, sleep after 1 hr", for the status card.
    var summary: String? {
        switch (displayMinutes, systemMinutes) {
        case let (display?, system?):
            return L("power.keepAwake.system.both", Self.text(display), Self.text(system))
        case let (display?, nil):
            return L("power.keepAwake.system.display", Self.text(display))
        default:
            return nil
        }
    }

    private static func text(_ minutes: Int) -> String {
        minutes == 0 ? L("power.keepAwake.system.never")
            : L("power.keepAwake.system.after", PowerControlDuration.label(TimeInterval(minutes * 60)))
    }
}

/// The idle settings, read in the background when the Keep Awake page opens.
@MainActor
final class SystemSleepSettingsStore: ObservableObject {
    static let shared = SystemSleepSettingsStore()
    /// Settings rarely change while the launcher is used; one read covers several openings.
    static let freshness: TimeInterval = 30

    @Published private(set) var settings: SystemSleepSettings?
    private let runner: any ProcessCommandRunning
    private let now: () -> Date
    private var readAt: Date?
    private var reading: Task<Void, Never>?

    init(runner: any ProcessCommandRunning = ProcessCommandRunner(timeout: 5, outputLimit: 64000),
         now: @escaping () -> Date = Date.init) {
        self.runner = runner
        self.now = now
    }

    func refresh() {
        guard reading == nil else { return }
        if let readAt, now().timeIntervalSince(readAt) < Self.freshness { return }
        reading = Task { [weak self, runner] in
            let result = try? await runner.run(executablePath: "/usr/bin/pmset", arguments: ["-g"])
            guard let self else { return }
            self.reading = nil
            guard let result, result.exitCode == 0 else { return }
            self.settings = SystemSleepSettings.parse(result.stdout)
            self.readAt = self.now()
        }
    }

    /// Waits for a read in flight; for tests.
    func settle() async {
        await reading?.value
    }
}
