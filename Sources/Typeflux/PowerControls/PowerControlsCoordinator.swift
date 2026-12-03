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
    }

    func stop() {
        keyboardLock.unlock(.manual)
        keepAwake.stop(.manual)
        guard isStarted else { return }
        isStarted = false
        statusItem.stop()
        hud.stop()
    }
}
