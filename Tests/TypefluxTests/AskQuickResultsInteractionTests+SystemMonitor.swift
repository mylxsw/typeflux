import AppKit
import Foundation
import Testing
@testable import Typeflux

/// The system monitor (`top`) in the real launcher, driven by key presses.
extension AskQuickResultsInteractionTests {
    /// A store already holding figures, and a window that is not the app's.
    @MainActor final class Monitor {
        let defaults = UserDefaults(suiteName: "system-monitor-launcher-" + UUID().uuidString)!
        let store = SystemMonitorStore(sampler: FakeSystemMetricsSampler(), runningApps: { [] })
        lazy var window = SystemMonitorWindowController(defaults: defaults, store: store)

        init() {
            let counters = SystemMonitorFixtures.processes.map {
                SystemMonitorFixtures.process($0.pid, $0.name, memory: $0.memory, uid: getuid())
            }
            store.receive(SystemMonitorFixtures.raw(time: 0, processes: counters))
            let busier = counters.map { process in
                var process = process
                process.cpuTime = UInt64(process.pid) * 100_000
                return process
            }
            store.receive(SystemMonitorFixtures.raw(time: 1, processes: busier))
        }

        func install(in model: AskConversationModel) {
            model.systemMonitorWindow = window
        }
    }
}
