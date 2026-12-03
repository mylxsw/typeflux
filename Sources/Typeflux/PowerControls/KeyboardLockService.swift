import AppKit
import ApplicationServices

/// A keyboard event the lock swallowed, as far as the lock cares.
enum KeyboardLockEvent: Equatable, Sendable {
    case keyDown(code: Int64, isRepeat: Bool)
    case keyUp(code: Int64)
    case modifiers
    /// Media, brightness and volume keys.
    case systemKey
}

/// A running lock: when it started and ends, and what it has stopped so far.
struct KeyboardLockSession: Equatable, Sendable {
    var startedAt: Date
    var endsAt: Date?
    var blockedKeys = 0
    var lastBlockedAt: Date?
    /// When Escape went down, while it stays down.
    var escapeHeldSince: Date?

    func remaining(at now: Date) -> TimeInterval? {
        endsAt.map { max(0, $0.timeIntervalSince(now)) }
    }
}

enum KeyboardLockEndReason: Equatable, Sendable {
    /// The Unlock button, the launcher or the menu.
    case manual
    case expired
    case escapeHeld
    /// Sleep, the screen locking or another user: nobody should come back to a dead keyboard.
    case system
    /// macOS stopped delivering events (secure input), so the lock could not hold anyway.
    case interrupted
}

enum KeyboardLockError: Error, Equatable {
    /// Swallowing keys needs Accessibility access.
    case permission
}

/// Swallows keyboard input and reports each event; implemented with a session event tap.
@MainActor
protocol KeyboardEventBlocking: AnyObject {
    var isTrusted: Bool { get }
    /// Starts swallowing keys; false when macOS refuses.
    func start(onEvent: @escaping @MainActor (KeyboardLockEvent) -> Void,
               onInterrupted: @escaping @MainActor () -> Void) -> Bool
    func stop()
}

/// Locks the keyboard while the screen and the pointer keep working. The pointer (the HUD's
/// Unlock button), holding Escape, the time limit and sleep or screen lock all release it.
@MainActor
final class KeyboardLockService: ObservableObject {
    static let shared = KeyboardLockService()
    static let escapeHoldDuration: TimeInterval = 3
    static let escapeKeyCode: Int64 = 53

    @Published private(set) var session: KeyboardLockSession?
    @Published private(set) var lastEnd: KeyboardLockEndReason?

    private let blocker: any KeyboardEventBlocking
    private let now: () -> Date
    private let preferences: () -> PowerControlPreferences
    private let schedulesTimers: Bool
    private var ticker: Task<Void, Never>?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    init(blocker: (any KeyboardEventBlocking)? = nil,
         now: @escaping () -> Date = Date.init,
         preferences: @escaping () -> PowerControlPreferences = { .current },
         schedulesTimers: Bool = true) {
        self.blocker = blocker ?? CGKeyboardEventBlocker()
        self.now = now
        self.preferences = preferences
        self.schedulesTimers = schedulesTimers
    }

    var isLocked: Bool { session != nil }
    var hasPermission: Bool { blocker.isTrusted }

    /// How far a held Escape is toward unlocking, 0…1.
    func escapeProgress(at date: Date) -> Double {
        guard let since = session?.escapeHeldSince else { return 0 }
        return min(1, max(0, date.timeIntervalSince(since) / Self.escapeHoldDuration))
    }

    func lock(duration: TimeInterval?) throws {
        if session != nil { unlock(.manual) }
        guard blocker.isTrusted else { throw KeyboardLockError.permission }
        let started = blocker.start(onEvent: { [weak self] event in self?.receive(event) },
                                    onInterrupted: { [weak self] in self?.unlock(.interrupted) })
        guard started else { throw KeyboardLockError.permission }
        let date = now()
        session = KeyboardLockSession(startedAt: date, endsAt: duration.map { date.addingTimeInterval($0) })
        lastEnd = nil
        observeSystem()
        startTicker()
    }

    func unlock(_ reason: KeyboardLockEndReason = .manual) {
        guard session != nil else { return }
        blocker.stop()
        session = nil
        lastEnd = reason
        ticker?.cancel(); ticker = nil
        for (center, observer) in observers { center.removeObserver(observer) }
        observers = []
    }

    /// Counts a swallowed key and follows Escape for the hold-to-unlock fallback.
    func receive(_ event: KeyboardLockEvent) {
        guard var current = session else { return }
        let date = now()
        switch event {
        case let .keyDown(code, isRepeat):
            if !isRepeat {
                current.blockedKeys += 1
                current.lastBlockedAt = date
            }
            if code == Self.escapeKeyCode, current.escapeHeldSince == nil, preferences().keyboardLockEscapeUnlocks {
                current.escapeHeldSince = date
            }
        case let .keyUp(code):
            if code == Self.escapeKeyCode { current.escapeHeldSince = nil }
        case .systemKey:
            current.blockedKeys += 1
            current.lastBlockedAt = date
        case .modifiers:
            break
        }
        session = current
    }

    /// Ends the lock when Escape has been held long enough or its time is up.
    func tick() {
        guard let current = session else { return }
        let date = now()
        if let since = current.escapeHeldSince, date.timeIntervalSince(since) >= Self.escapeHoldDuration {
            unlock(.escapeHeld)
        } else if let endsAt = current.endsAt, endsAt <= date {
            unlock(.expired)
        }
    }

    private func startTicker() {
        guard schedulesTimers else { return }
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                // Quick while Escape is held so the HUD's ring and the unlock follow the key.
                let interval = self?.session?.escapeHeldSince == nil ? 0.5 : 0.05
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled, let self, self.session != nil else { return }
                self.tick()
            }
        }
    }

    private func observeSystem() {
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification,
                     NSWorkspace.screensDidSleepNotification] {
            let observer = workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.unlock(.system) }
            }
            observers.append((workspace, observer))
        }
        let distributed = DistributedNotificationCenter.default()
        let observer = distributed.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil,
                                               queue: .main) { [weak self] _ in
            Task { @MainActor in self?.unlock(.system) }
        }
        observers.append((distributed, observer))
    }
}

/// A session event tap at the head of the queue that swallows key presses, modifier presses and media
/// keys. Releases still reach apps, so a key held when the lock began (the ⌘ of ⌘2) does not stay down.
@MainActor
final class CGKeyboardEventBlocker: KeyboardEventBlocking {
    private var tap: CFMachPort?
    /// The modifiers down as far as apps know, to tell a release from a press.
    private var heldModifiers: CGEventFlags = []
    private var source: CFRunLoopSource?
    private var onEvent: (@MainActor (KeyboardLockEvent) -> Void)?
    private var onInterrupted: (@MainActor () -> Void)?

    /// `NX_SYSDEFINED`, which carries media keys as subtype 8.
    static let systemDefinedType: UInt32 = 14
    static let auxiliaryControlSubtype: Int16 = 8

    /// The modifiers the lock follows. Caps Lock is left out: it toggles, so losing it is a press.
    static let modifierMask: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskCommand,
                                             .maskSecondaryFn]

    var isTrusted: Bool { AXIsProcessTrusted() }

    /// Whether an event reaches apps while locked: a key going up, or modifiers only being let go of.
    /// A lone release is harmless; swallowing one would leave the key down in the app in front.
    static func letsThrough(_ type: CGEventType, flags: CGEventFlags, held: CGEventFlags) -> Bool {
        switch type {
        case .keyUp:
            return true
        case .flagsChanged:
            let now = flags.intersection(modifierMask)
            return now != held && now.isSubset(of: held)
        default:
            return false
        }
    }

    func start(onEvent: @escaping @MainActor (KeyboardLockEvent) -> Void,
               onInterrupted: @escaping @MainActor () -> Void) -> Bool {
        stop()
        let types: [UInt32] = [CGEventType.keyDown.rawValue, CGEventType.keyUp.rawValue,
                               CGEventType.flagsChanged.rawValue, Self.systemDefinedType]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1) }
        let callback: CGEventTapCallBack = { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let blocker = Unmanaged<CGKeyboardEventBlocker>.fromOpaque(info).takeUnretainedValue()
            // The source runs on the main run loop, so the callback is already on the main thread.
            return MainActor.assumeIsolated { blocker.handle(type, event) }
        }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: callback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        self.onEvent = onEvent
        self.onInterrupted = onInterrupted
        self.tap = tap
        heldModifiers = CGEventSource.flagsState(.combinedSessionState).intersection(Self.modifierMask)
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    func stop() {
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
        onEvent = nil
        onInterrupted = nil
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        switch type {
        case .tapDisabledByTimeout:
            // A slow moment, not a refusal: carry on locking.
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        case .tapDisabledByUserInput:
            onInterrupted?()
            return Unmanaged.passUnretained(event)
        case .keyDown:
            onEvent?(.keyDown(code: event.getIntegerValueField(.keyboardEventKeycode),
                              isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0))
            return nil
        case .keyUp:
            // Escape's release ends the hold-to-unlock; the release itself goes on to the app.
            onEvent?(.keyUp(code: event.getIntegerValueField(.keyboardEventKeycode)))
            return Unmanaged.passUnretained(event)
        case .flagsChanged:
            let passes = Self.letsThrough(type, flags: event.flags, held: heldModifiers)
            heldModifiers = event.flags.intersection(Self.modifierMask)
            onEvent?(.modifiers)
            return passes ? Unmanaged.passUnretained(event) : nil
        default:
            guard type.rawValue == Self.systemDefinedType,
                  NSEvent(cgEvent: event)?.subtype.rawValue == Self.auxiliaryControlSubtype else {
                return Unmanaged.passUnretained(event)
            }
            // Count a media key once, when it goes down.
            if let data = NSEvent(cgEvent: event)?.data1, (data & 0xFF00) >> 8 == 0x0A {
                onEvent?(.systemKey)
            }
            return nil
        }
    }
}
