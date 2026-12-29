import AppKit
import Combine

/// While Keep Awake runs: a cup in the menu bar, with the time left when timed, whose menu
/// turns it off, extends it or changes what it keeps on. It goes away when Keep Awake ends.
@MainActor
final class KeepAwakeStatusItemController: NSObject, NSMenuDelegate {
    static let identifier = NSUserInterfaceItemIdentifier("typeflux.keepAwake.statusItem")
    static let extension30 = TimeInterval(30 * 60)

    private let service: KeepAwakeService
    private let now: () -> Date
    private let preferences: () -> PowerControlPreferences
    private var statusItem: NSStatusItem?
    private var subscriptions: Set<AnyCancellable> = []
    private var ticker: Timer?

    init(service: KeepAwakeService, now: @escaping () -> Date = Date.init,
         preferences: @escaping () -> PowerControlPreferences = { .current }) {
        self.service = service
        self.now = now
        self.preferences = preferences
    }

    func start() {
        service.$session.sink { [weak self] session in
            // `$session` publishes before the value changes; read the new one.
            self?.update(session)
        }.store(in: &subscriptions)
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.update(self?.service.session) }
            .store(in: &subscriptions)
    }

    func stop() {
        subscriptions = []
        remove()
    }

    var isVisible: Bool { statusItem != nil }
    var title: String? { statusItem?.button?.title }

    func update(_ session: KeepAwakeSession?) {
        let settings = preferences()
        guard let session, settings.keepAwakeShowsMenuBarItem else { remove(); return }
        if statusItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            item.button?.image = NSImage(systemSymbolName: session.mode == .display ? "cup.and.saucer.fill"
                : "cup.and.saucer", accessibilityDescription: L("ask.system.keepAwake"))
            item.button?.image?.isTemplate = true
            item.button?.imagePosition = .imageLeading
            item.button?.window?.identifier = Self.identifier
            item.button?.setAccessibilityIdentifier(Self.identifier.rawValue)
            let menu = NSMenu()
            menu.delegate = self
            item.menu = menu
            statusItem = item
        }
        statusItem?.button?.image = NSImage(systemSymbolName: session.mode == .display ? "cup.and.saucer.fill"
            : "cup.and.saucer", accessibilityDescription: L("ask.system.keepAwake"))
        statusItem?.button?.image?.isTemplate = true
        let countdown = settings.keepAwakeShowsCountdown ? session.remaining(at: now()) : nil
        statusItem?.button?.title = countdown.map { " " + PowerControlDuration.countdown($0) } ?? ""
        statusItem?.button?.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        statusItem?.button?.toolTip = Self.status(session, at: now())
        if countdown != nil, ticker == nil {
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.update(self?.service.session) }
            }
            RunLoop.main.add(timer, forMode: .common)
            ticker = timer
        } else if countdown == nil {
            ticker?.invalidate(); ticker = nil
        }
    }

    private func remove() {
        ticker?.invalidate(); ticker = nil
        if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
        statusItem = nil
    }

    /// "Keep Awake · 42 min left", or "Keep Awake · until turned off".
    static func status(_ session: KeepAwakeSession, at date: Date) -> String {
        let title = session.mode == .withoutScreenLock ? L("power.keepAwake.unlocked")
            : L(session.mode == .display ? "ask.system.keepAwake" : "power.keepAwake.systemOnly.short")
        guard let remaining = session.remaining(at: date) else {
            return title + " · " + L("power.keepAwake.untilOff")
        }
        return title + " · " + L("power.keepAwake.remaining", PowerControlDuration.remaining(remaining))
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let session = service.session else { return }
        let header = NSMenuItem(title: Self.status(session, at: now()), action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        if let endsAt = session.endsAt {
            let until = NSMenuItem(title: L("power.keepAwake.endsAt", PowerControlDuration.clock(endsAt)),
                                   action: nil, keyEquivalent: "")
            until.isEnabled = false
            menu.addItem(until)
        }
        menu.addItem(.separator())
        menu.addItem(item(L("power.keepAwake.turnOff"), #selector(turnOff)))
        if session.endsAt != nil {
            menu.addItem(item(L("power.keepAwake.extend", PowerControlDuration.label(Self.extension30)), #selector(extend)))
            menu.addItem(item(L("power.keepAwake.keepOn"), #selector(keepOn)))
        }
        menu.addItem(item(L(session.mode == .display ? "power.keepAwake.switchToSystem" : "power.keepAwake.switchToDisplay"),
                          #selector(switchMode)))
        if session.mode == .withoutScreenLock {
            menu.addItem(item(L("power.keepAwake.switchToSystem"), #selector(switchToSystem)))
        } else if !service.needsScreenLockRestore {
            menu.addItem(item(L("power.keepAwake.unlocked"), #selector(switchToUnlocked)))
        }
        if service.needsScreenLockRestore {
            menu.addItem(item(L("power.keepAwake.restore"), #selector(restoreScreenLock)))
        }
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc func turnOff() { service.stop(.manual) }
    @objc func extend() { service.extend(by: Self.extension30) }
    @objc func keepOn() { service.setDuration(nil) }
    @objc func switchMode() {
        guard let mode = service.session?.mode else { return }
        try? service.setMode(mode == .display ? .system : .display)
    }
    @objc func switchToSystem() { try? service.setMode(.system) }
    @objc func switchToUnlocked() {
        Task { await service.requestWithoutScreenLock(duration: nil, switchingMode: true) }
    }
    @objc func restoreScreenLock() { service.retryScreenLockRestore() }
}
