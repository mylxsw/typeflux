import AppKit
import Carbon.HIToolbox
import Foundation

private let systemHotkeyPoolSignature: OSType = 0x5459_4850 // TYHP

private func systemHotkeyPoolCallback(
    nextHandler _: EventHandlerCallRef?,
    event: EventRef?,
    userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let event, let userData else { return noErr }
    var hotkeyID = EventHotKeyID()
    let status = GetEventParameter(
        event,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &hotkeyID
    )
    guard status == noErr, hotkeyID.signature == systemHotkeyPoolSignature else {
        return OSStatus(eventNotHandledErr)
    }
    let pool = Unmanaged<SystemHotkeyPool>.fromOpaque(userData).takeUnretainedValue()
    let handled = GetEventKind(event) == UInt32(kEventHotKeyReleased)
        ? pool.handleReleased(id: hotkeyID.id) : pool.handlePressed(id: hotkeyID.id)
    return handled ? noErr : OSStatus(eventNotHandledErr)
}

/// Registers any number of plain key chords (⌃⌥R) with the system, for the feature and
/// keyword shortcuts. They need no Accessibility permission and never pass through the
/// gesture arbiter, which only handles voice input's holds and taps.
final class SystemHotkeyPool {
    enum ProbeResult: Equatable {
        case available
        case occupied
        case notProbeable

        init(status: OSStatus, didRegister: Bool) {
            switch (status, didRegister) {
            case (noErr, true): self = .available
            case (OSStatus(eventHotKeyExistsErr), false): self = .occupied
            default: self = .notProbeable
            }
        }
    }

    /// Conflicts seen immediately before installing the corresponding regular registrations.
    private(set) var occupiedBindings: [HotkeyTarget: String] = [:]

    private let name: String
    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var targets: [UInt32: HotkeyTarget] = [:]
    private var eventHandlerRef: EventHandlerRef?
    private var heldWindowIDs: Set<UInt32> = []
    private var ringLatency: ShortcutLatencyTrace?
    private let beginShortcutTrace: (FeatureRole) -> ShortcutLatencyTrace?

    var onPressed: ((HotkeyTarget) -> Void)?
    /// The key of a registered chord was let go. Only shortcuts that are held (the ring) use it.
    var onReleased: ((HotkeyTarget) -> Void)?

    init(name: String, beginShortcutTrace: @escaping (FeatureRole) -> ShortcutLatencyTrace? = ShortcutLatency.begin) {
        self.name = name
        self.beginShortcutTrace = beginShortcutTrace
        installEventHandler()
    }

    deinit {
        unregisterAll()
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
        }
    }

    /// The targets that are registered now.
    var registeredTargets: Set<HotkeyTarget> {
        Set(targets.values)
    }

    private var failures: [HotkeyTarget: HotkeyBinding] = [:]
    private var nextID: UInt32 = 1

    /// Replaces registrations and returns the bindings rejected by the system.
    @discardableResult
    func register(_ bindings: [HotkeyTarget: HotkeyBinding]) -> Set<HotkeyTarget> {
        unregisterAll()
        for (target, binding) in bindings.sorted(by: { $0.value.signature < $1.value.signature }) {
            guard Self.canRegister(binding) else { continue }
            // Window registrations are already exclusive and have their own retry policy.
            let occupied = !target.usesExclusiveRegistration && Self.probeAvailability(of: binding) == .occupied
            if !register(binding, for: target) {
                failures[target] = binding
            } else if occupied {
                // A successful non-exclusive registration rules out another owner in this process.
                occupiedBindings[target] = binding.signature
            }
        }
        return Set(failures.keys)
    }

    var failedWindowActions: Set<WindowAction> {
        Set(failures.keys.compactMap { target in
            if case let .window(action) = target { return action }
            return nil
        })
    }

    @discardableResult
    func retryWindowFailures() -> Set<WindowAction> {
        for (target, binding) in failures {
            guard case .window = target else { continue }
            if register(binding, for: target, logFailure: false) { failures.removeValue(forKey: target) }
        }
        return failedWindowActions
    }

    private func register(_ binding: HotkeyBinding, for target: HotkeyTarget, logFailure: Bool = true) -> Bool {
        let id = EventHotKeyID(signature: systemHotkeyPoolSignature, id: nextID)
        let (status, ref) = Self.request(binding, id: id, exclusive: target.usesExclusiveRegistration)
        guard status == noErr, let ref else {
            if logFailure {
                ErrorLogStore.shared
                    .log("Hotkey: failed to register \(name) \(HotkeyFormat.display(binding)), status \(status)")
            }
            return false
        }
        refs[nextID] = ref
        targets[nextID] = target
        nextID &+= 1
        return true
    }

    /// Call on the main thread before registering the chord here. Carbon returns the same
    /// error for our own live registrations and an exclusive registration in another app.
    static func probeAvailability(of binding: HotkeyBinding) -> ProbeResult {
        guard canProbe(binding) else { return .notProbeable }
        let id = EventHotKeyID(signature: 0x5459_4150, id: 1) // TYAP, never dispatched by the pool
        let (status, ref) = request(binding, id: id, exclusive: true)
        if let ref { UnregisterEventHotKey(ref) }
        return ProbeResult(status: status, didRegister: ref != nil)
    }

    static func canProbe(_ binding: HotkeyBinding) -> Bool {
        let carbonFlags: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
        // Carbon would drop flags such as Fn and probe a different chord.
        return canRegister(binding) && (0...127).contains(binding.keyCode) && binding.keyCode != kVK_CapsLock
            && binding.modifierFlags & ~carbonFlags.rawValue == 0
    }

    static func isWindowShortcutAvailable(_ binding: HotkeyBinding) -> Bool {
        let id = EventHotKeyID(signature: 0x5459_5750, id: 1) // TYWP
        let (status, ref) = request(binding, id: id, exclusive: true)
        if let ref { UnregisterEventHotKey(ref) }
        return status == noErr && ref != nil
    }

    private static func request(_ binding: HotkeyBinding, id: EventHotKeyID,
                                exclusive: Bool) -> (OSStatus, EventHotKeyRef?) {
        guard let keyCode = UInt32(exactly: binding.keyCode) else { return (OSStatus(paramErr), nil) }
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            keyCode, carbonModifierFlags(from: binding.modifierFlags), id,
            GetApplicationEventTarget(), exclusive ? UInt32(kEventHotKeyExclusive) : 0, &ref
        )
        return (status, ref)
    }

    func unregisterAll() {
        for ref in refs.values {
            UnregisterEventHotKey(ref)
        }
        refs = [:]
        targets = [:]
        failures = [:]
        occupiedBindings = [:]
        heldWindowIDs = []
        ringLatency = nil
    }

    func handlePressed(id: UInt32) -> Bool {
        guard let target = targets[id] else { return false }
        if case .window = target, !heldWindowIDs.insert(id).inserted { return true }
        let role = FeatureHotkeyEvent.destination(for: target)
        let trace = role == .host ? nil : beginShortcutTrace(role)
        if target == .action(.ring) {
            ringLatency = trace
        }
        ShortcutLatency.deliver(trace) { [weak self] in
            ShortcutLatency.record(.callback)
            if target == .action(.ring) {
                ShortcutLatency.record(.ringPressed)
            }
            self?.onPressed?(target)
        }
        return true
    }

    func handleReleased(id: UInt32) -> Bool {
        guard let target = targets[id] else { return false }
        if case .window = target { heldWindowIDs.remove(id) }
        let trace = target == .action(.ring) ? ringLatency : nil
        if target == .action(.ring) {
            ringLatency = nil
        }
        ShortcutLatency.deliver(trace) { [weak self] in
            if target == .action(.ring) {
                ShortcutLatency.record(.ringReleased)
            }
            self?.onReleased?(target)
        }
        return true
    }

    /// The registration id of `target`, for tests that drive the callbacks.
    func registrationID(of target: HotkeyTarget) -> UInt32? {
        targets.first { $0.value == target }?.key
    }

    static func canRegister(_ binding: HotkeyBinding) -> Bool {
        (binding.pressCount ?? 1) == 1 && !binding.isModifierOnlyTrigger && binding.modifierKeyCodes == nil
            && HotkeyBinding.modifierFlag(for: binding.keyCode) == 0
    }

    static func carbonModifierFlags(from flags: UInt) -> UInt32 {
        let modifierFlags = NSEvent.ModifierFlags(rawValue: flags)
        var result: UInt32 = 0
        if modifierFlags.contains(.command) {
            result |= UInt32(cmdKey)
        }
        if modifierFlags.contains(.option) {
            result |= UInt32(optionKey)
        }
        if modifierFlags.contains(.control) {
            result |= UInt32(controlKey)
        }
        if modifierFlags.contains(.shift) {
            result |= UInt32(shiftKey)
        }
        return result
    }

    private func installEventHandler() {
        var eventTypes = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))
        ]
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            systemHotkeyPoolCallback,
            eventTypes.count,
            &eventTypes,
            Unmanaged.passUnretained(self).toOpaque(),
            &eventHandlerRef
        )
        if status != noErr {
            ErrorLogStore.shared.log("Hotkey: failed to install \(name) hotkey handler, status \(status)")
        }
    }
}

private extension HotkeyTarget {
    var usesExclusiveRegistration: Bool {
        if case .window = self { return true }
        return false
    }
}
