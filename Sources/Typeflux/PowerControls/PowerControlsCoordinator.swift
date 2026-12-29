import Combine
import Foundation

/// Starts what Keep Awake and Lock Keyboard show outside the launcher (the menu bar cup and
/// the lock's HUD) in the process that holds them, and lets both go when the app quits.
@MainActor
final class PowerControlsCoordinator {
    static let shared = PowerControlsCoordinator()

    let keepAwake: KeepAwakeService
    let keyboardLock: KeyboardLockService
    private lazy var statusItem = KeepAwakeStatusItemController(service: keepAwake)
    private lazy var hud = KeyboardLockHUDController(service: keyboardLock)
    private var restoreNotice: AnyCancellable?
    private(set) var isStarted = false

    init(keepAwake: KeepAwakeService = .shared, keyboardLock: KeyboardLockService = .shared) {
        self.keepAwake = keepAwake
        self.keyboardLock = keyboardLock
    }

    func start() {
        guard !isStarted else { return }
        isStarted = true
        statusItem.start()
        hud.start()
        restoreNotice = keepAwake.$needsScreenLockRestore.sink { needed in
            if needed {
                PowerControlToast.show(.init(symbol: "lock.trianglebadge.exclamationmark",
                                             title: L("power.keepAwake.restore"), subtitle: L("power.keepAwake.restore.detail")))
            }
        }
        keepAwake.retryScreenLockRestore()
    }

    func stop() {
        keyboardLock.unlock(.manual)
        keepAwake.stop(.manual)
        guard isStarted else { return }
        isStarted = false
        restoreNotice = nil
        statusItem.stop()
        hud.stop()
    }
}

extension KeepAwakeService {
    func requestWithoutScreenLock(duration: TimeInterval?, switchingMode: Bool) async {
        do {
            try await enableWithoutScreenLock(duration: duration, switchingMode: switchingMode)
            PowerControlToast.show(.init(symbol: "lock.open", title: L("power.keepAwake.unlocked"),
                                         subtitle: L("power.keepAwake.unlocked.active")))
        } catch is CancellationError {
            return
        } catch {
            let detail: String
            switch error as? ScreenLockError {
            case .accessRequired: detail = L("power.keepAwake.unlocked.access")
            case .unsupportedDelay: detail = L("power.keepAwake.unlocked.unsupported")
            case .restorationPending: detail = L("power.keepAwake.restore.detail")
            default: detail = L("power.keepAwake.unlocked.failed")
            }
            PowerControlToast.show(.init(symbol: "lock", title: L("power.keepAwake.unlocked"), subtitle: detail))
        }
    }
}
