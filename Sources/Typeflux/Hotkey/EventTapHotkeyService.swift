import AppKit
import Carbon.HIToolbox
import Foundation

extension Notification.Name {
    static let occupiedSystemShortcutsDidChange = Notification.Name("Hotkey.occupiedSystemShortcutsDidChange")
}

private let historySystemHotkeyID = EventHotKeyID(signature: 0x5459_4853, id: 1) // TYHS
private let screenshotSystemHotkeyID = EventHotKeyID(signature: 0x5459_4853, id: 2)

private func hotkeyEventTapCallback(
    proxy _: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let service = Unmanaged<EventTapHotkeyService>.fromOpaque(refcon).takeUnretainedValue()
    return service.handleEventTapEvent(type: type, event: event)
}

private func systemHotkeyCallback(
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
    let registrar = Unmanaged<SystemHotkeyRegistrar>.fromOpaque(userData).takeUnretainedValue()
    // Every registrar's handler sees every hotkey; pass on the ones that belong to another.
    guard status == noErr, hotkeyID.signature == registrar.hotkeyID.signature,
          hotkeyID.id == registrar.hotkeyID.id
    else {
        return OSStatus(eventNotHandledErr)
    }

    registrar.handlePressed()
    return noErr
}

private final class SystemHotkeyRegistrar {
    let hotkeyID: EventHotKeyID
    private let name: String
    private var hotkeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?

    var onPressed: (() -> Void)?

    var isRegistered: Bool {
        hotkeyRef != nil
    }

    init(hotkeyID: EventHotKeyID, name: String) {
        self.hotkeyID = hotkeyID
        self.name = name
        installEventHandler()
    }

    deinit {
        unregister()
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
        }
    }

    func register(_ binding: HotkeyBinding?) {
        unregister()

        guard let binding, SystemHotkeyPool.canRegister(binding), let code = UInt32(exactly: binding.keyCode) else {
            return
        }

        var newHotkeyRef: EventHotKeyRef?
        let status = RegisterEventHotKey(
            code,
            carbonModifierFlags(from: binding.modifierFlags),
            hotkeyID,
            GetApplicationEventTarget(),
            0,
            &newHotkeyRef
        )
        guard status == noErr else {
            ErrorLogStore.shared.log("Hotkey: failed to register \(name) system hotkey, status \(status)")
            return
        }

        hotkeyRef = newHotkeyRef
    }

    func unregister() {
        if let hotkeyRef {
            UnregisterEventHotKey(hotkeyRef)
        }
        hotkeyRef = nil
    }

    fileprivate func handlePressed() {
        let received = ProcessInfo.processInfo.systemUptime
        DispatchQueue.main.async { [weak self] in
            ShortcutLatency.$receivedUptime.withValue(received) { self?.onPressed?() }
        }
    }

    private func installEventHandler() {
        guard eventHandlerRef == nil else { return }

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let userData = Unmanaged.passUnretained(self).toOpaque()
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            systemHotkeyCallback,
            1,
            &eventType,
            userData,
            &eventHandlerRef
        )
        if status != noErr {
            ErrorLogStore.shared.log("Hotkey: failed to install \(name) system hotkey handler, status \(status)")
        }
    }

    private func carbonModifierFlags(from flags: UInt) -> UInt32 {
        let modifierFlags = NSEvent.ModifierFlags(rawValue: flags)
        var result: UInt32 = 0
        if modifierFlags.contains(.command) { result |= UInt32(cmdKey) }
        if modifierFlags.contains(.option) { result |= UInt32(optionKey) }
        if modifierFlags.contains(.control) { result |= UInt32(controlKey) }
        if modifierFlags.contains(.shift) { result |= UInt32(shiftKey) }
        return result
    }
}

final class EventTapHotkeyService: HotkeyService {
    /// Allows competing modifier shortcuts to win without delaying recording start.
    /// Recording mode is decided by `WorkflowController`, not by this timer.
    private static let modifierShortcutArbitrationDelay: TimeInterval = 0.22
    private static let duplicateHistoryRequestSuppression: TimeInterval = 0.18

    var recordingStopEnabled: (() -> Bool)?
    var onRecordingStop: (() -> Void)?
    private var recordingStopGesture = RecordingStopGesture()

    var onAuxiliaryPressBegan: ((HotkeyEventContext) -> Void)?
    var onAuxiliaryPressEnded: ((HotkeyEventContext) -> Void)?
    var onAuxiliaryPromoted: ((HotkeyEventContext) -> Void)?
    var onActivationTap: ((HotkeyEventContext) -> Void)?
    var onActivationPressBegan: ((HotkeyEventContext) -> Void)?
    var onActivationPressEnded: ((HotkeyEventContext) -> Void)?
    var onActivationCancelled: (() -> Void)?
    var onAskPressBegan: ((HotkeyEventContext) -> Void)?
    var onAskPressEnded: (() -> Void)?
    var onPersonaPickerRequested: (() -> Void)?
    var onHistoryRequested: (() -> Void)?
    var onScreenshotRequested: (() -> Void)?
    var onShortcutRequested: ((HotkeyTarget) -> Void)?
    var onShortcutReleased: ((HotkeyTarget) -> Void)?
    var onShortcutCancelled: ((HotkeyTarget) -> Void)?
    var onError: ((String) -> Void)?

    private let inputLock = NSRecursiveLock()
    private let settingsStore: SettingsStore

    private var activationBinding: HotkeyBinding?
    private var auxiliaryBinding: HotkeyBinding?
    private var askBinding: HotkeyBinding?
    private var personaBinding: HotkeyBinding?
    private var historyBinding: HotkeyBinding?
    private var screenshotBinding: HotkeyBinding?

    func refreshBindings() {
        refreshBindings(settingsStore.hotkeyAssignments)
    }

    private func refreshBindings(_ bindings: [HotkeyTarget: HotkeyBinding]) {
        inputLock.lock(); defer { inputLock.unlock() }
        let nextActivation = bindings[.builtIn(.activation)]
        if !settingsStore.featureAvailability.isEnabled(.voice) {
            // Keep only the release of a gesture that already started recording.
            // Its binding has been released and the remaining key-up is passed through.
            switch arbiter.phase {
            case .pendingModifierActivation, .active(.activation):
                if let activationBinding { pendingVoiceRelease = (.activation, activationBinding) }
            case .active(.auxiliary):
                if let auxiliaryBinding { pendingVoiceRelease = (.auxiliary, auxiliaryBinding) }
            default: break
            }
            if pendingVoiceRelease != nil {
                arbiter = HotkeyGestureArbiter()
                syncPendingModifierActivationTimer()
            }
        }
        if arbiter.hasPendingModifierActivation, activationBinding?.signature != nextActivation?.signature {
            arbiter = HotkeyGestureArbiter()
            syncPendingModifierActivationTimer()
        }
        activationBinding = nextActivation
        auxiliaryBinding = bindings[.builtIn(.auxiliary)]
        askBinding = bindings[.builtIn(.ask)]
        personaBinding = bindings[.builtIn(.persona)]
        historyBinding = bindings[.builtIn(.history)]
        screenshotBinding = bindings[.builtIn(.screenshot)]
        let configuredRingBinding = bindings[.action(.ring)]
        let nextRingBinding = configuredRingBinding?.isSingleModifierTrigger == true ? configuredRingBinding : nil
        if ringModifierBinding?.signature != nextRingBinding?.signature {
            if ringModifier.isActive { dispatchRingModifierEvent(.cancelled) }
            ringModifier = RingModifierHotkey()
        }
        ringModifierBinding = nextRingBinding
        modifierDoubleTap.reset()
    }

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var ringModifierBinding: HotkeyBinding?
    private var ringModifier = RingModifierHotkey()
    private var ringLatency: ShortcutLatencyTrace?
    private let beginShortcutTrace: (FeatureRole) -> ShortcutLatencyTrace?
    private var arbiter = HotkeyGestureArbiter()
    private var pendingVoiceRelease: (action: HotkeyAction, binding: HotkeyBinding)?
    private var modifierDoubleTap = ModifierDoubleTapDetector()
    private var pendingModifierActivationWorkItem: DispatchWorkItem?
    private var accessibilityRetryWorkItem: DispatchWorkItem?
    private let historySystemHotkey = SystemHotkeyRegistrar(hotkeyID: historySystemHotkeyID, name: "History")
    private let screenshotSystemHotkey = SystemHotkeyRegistrar(hotkeyID: screenshotSystemHotkeyID,
                                                               name: "Screenshot")
    /// Feature and keyword shortcuts: plain key chords the system delivers.
    private let shortcutPool = SystemHotkeyPool(name: "Shortcuts")
    private var blockedRestorations: [HotkeyTarget: String] = [:]
    private var occupiedShortcuts: [HotkeyTarget: String] {
        shortcutPool.occupiedBindings.merging(blockedRestorations) { _, restored in restored }
    }
    private var windowHotkeyRetry: Timer?
    private var carbonBuiltInsDown: Set<HotkeyTarget> = []
    private var hotkeySettingsObserver: NSObjectProtocol?
    private var isRunning = false
    private var lastHistoryRequestAt: Date?
    private var lastScreenshotRequestAt: Date?

    init(
        settingsStore: SettingsStore,
        beginShortcutTrace: @escaping (FeatureRole) -> ShortcutLatencyTrace? = ShortcutLatency.begin
    ) {
        self.settingsStore = settingsStore
        self.beginShortcutTrace = beginShortcutTrace
        historySystemHotkey.onPressed = { [weak self] in
            ErrorLogStore.shared.log("Hotkey(System): history")
            self?.requestHistoryPicker()
        }
        screenshotSystemHotkey.onPressed = { [weak self] in
            ErrorLogStore.shared.log("Hotkey(System): screenshot")
            self?.requestScreenshot()
        }
        shortcutPool.onPressed = { [weak self] target in
            guard let self else { return }
            if case .builtIn = target, !carbonBuiltInsDown.insert(target).inserted { return }
            ErrorLogStore.shared.log("Hotkey(System): shortcut \(target)")
            switch target {
            case .builtIn(.ask):
                onAskPressBegan?(HotkeyEventContext())
            case .builtIn(.persona):
                onPersonaPickerRequested?()
            default:
                onShortcutRequested?(target)
            }
        }
        shortcutPool.onReleased = { [weak self] target in
            guard let self else { return }
            if case .builtIn = target {
                let wasDown = carbonBuiltInsDown.remove(target) != nil
                if wasDown, target == .builtIn(.ask) { onAskPressEnded?() }
            } else {
                onShortcutReleased?(target)
            }
        }
    }

    func start() {
        stop()

        NSLog("[Hotkey] Starting event tap service...")
        ErrorLogStore.shared.log("Hotkey: starting")

        settingsStore.occupiedSystemShortcuts = { [weak self] in self?.occupiedShortcuts ?? [:] }
        registerSystemHotkeys()
        settingsStore.windowHotkeyFailures = { [weak self] in self?.shortcutPool.failedWindowActions ?? [] }
        isRunning = true
        hotkeySettingsObserver = NotificationCenter.default.addObserver(
            forName: .hotkeySettingsDidChange, object: settingsStore, queue: .main
        ) { [weak self] _ in
            self?.applySettings()
        }
        updateEventListening()
    }

    func applySettings() {
        guard isRunning else { start(); return }
        registerSystemHotkeys()
        updateEventListening()
    }

    private func updateEventListening() {
        if needsEventTap || inputLock.withLock({ pendingVoiceRelease != nil }) {
            if eventTap == nil, localMonitor == nil { installEventTapIfPossible() }
        } else {
            inputLock.withLock { stopEventListening() }
        }
    }

    private var needsEventTap: Bool {
        inputLock.withLock {
            Self.needsEventTap(holds: [activationBinding, auxiliaryBinding],
                               chords: [askBinding, personaBinding, historyBinding, screenshotBinding],
                               ring: ringModifierBinding)
        }
    }

    static func needsEventTap(holds: [HotkeyBinding?], chords: [HotkeyBinding?], ring: HotkeyBinding?) -> Bool {
        holds.contains { $0 != nil } || chords.compactMap { $0 }.contains { !SystemHotkeyPool.canRegister($0) }
            || ring?.isSingleModifierTrigger == true
    }

    func settleActivationGesture() {
        inputLock.lock(); defer { inputLock.unlock() }
        arbiter.settleActivationGesture()
    }

    func stop() {
        inputLock.lock()
        let hadOccupiedShortcuts = !occupiedShortcuts.isEmpty
        defer {
            inputLock.unlock()
            if hadOccupiedShortcuts { publishOccupiedShortcuts() }
        }
        isRunning = false
        stopEventListening()
        if let hotkeySettingsObserver { NotificationCenter.default.removeObserver(hotkeySettingsObserver) }
        hotkeySettingsObserver = nil
        historySystemHotkey.unregister()
        screenshotSystemHotkey.unregister()
        windowHotkeyRetry?.invalidate()
        windowHotkeyRetry = nil
        shortcutPool.unregisterAll()
        blockedRestorations = [:]
        carbonBuiltInsDown.removeAll()
        if ringModifier.isActive { dispatchRingModifierEvent(.cancelled) }
        ringModifier = RingModifierHotkey()
        ringModifierBinding = nil
    }

    private func stopEventListening() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            if let source = runLoopSource {
                CFRunLoopRemoveSource(HotkeyInputRunLoop.shared.value, source, .commonModes)
            }
            CFMachPortInvalidate(tap)
        }
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
        }
        eventTap = nil
        runLoopSource = nil
        globalMonitor = nil
        localMonitor = nil
        pendingModifierActivationWorkItem?.cancel()
        pendingModifierActivationWorkItem = nil
        accessibilityRetryWorkItem?.cancel()
        accessibilityRetryWorkItem = nil
        arbiter = HotkeyGestureArbiter()
        modifierDoubleTap = ModifierDoubleTapDetector()
        recordingStopGesture = RecordingStopGesture()
        pendingVoiceRelease = nil
    }

    private func registerSystemHotkeys() {
        let previouslyOccupied = occupiedShortcuts
        historySystemHotkey.unregister()
        screenshotSystemHotkey.unregister()
        shortcutPool.unregisterAll()

        let (assignments, restoredTargets) = settingsStore.hotkeyAssignmentSnapshot
        var usable = assignments
        blockedRestorations = [:]
        for (target, binding) in assignments where restoredTargets.contains(target) {
            guard case .occupied = SystemHotkeyPool.probeAvailability(of: binding) else { continue }
            usable[target] = nil
            blockedRestorations[target] = binding.signature
        }
        refreshBindings(usable)
        historySystemHotkey.register(historyBinding)
        screenshotSystemHotkey.register(screenshotBinding)
        var bindings = Self.shortcutBindings(in: settingsStore, assignments: usable)
        if !needsEventTap {
            bindings[.builtIn(.ask)] = askBinding
            bindings[.builtIn(.persona)] = personaBinding
        }
        carbonBuiltInsDown.removeAll()
        shortcutPool.register(bindings)
        if previouslyOccupied != occupiedShortcuts { publishOccupiedShortcuts() }
        windowHotkeyRetry?.invalidate()
        windowHotkeyRetry = nil
        guard !shortcutPool.failedWindowActions.isEmpty else { return }
        windowHotkeyRetry = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] timer in
            if self?.shortcutPool.retryWindowFailures().isEmpty != false { timer.invalidate() }
        }
    }

    private func publishOccupiedShortcuts() {
        NotificationCenter.default.post(name: .occupiedSystemShortcutsDidChange, object: settingsStore)
    }

    /// The feature shortcuts and the keyword shortcuts that are switched on. The ring's
    /// shortcut is registered only when assigned and the ring has actions.
    static func shortcutBindings(in settingsStore: SettingsStore,
                                 assignments: [HotkeyTarget: HotkeyBinding]? = nil) -> [HotkeyTarget: HotkeyBinding] {
        let keywords = Set(settingsStore.keywordHotkeys.filter(\.enabled).map(\.id))
        return (assignments ?? settingsStore.hotkeyAssignments).filter { target, _ in
            switch target {
            case .builtIn: false
            case let .keyword(id): keywords.contains(id)
            case .action, .window: true
            }
        }
    }

    private func installEventTapIfPossible() {
        let mask =
            (1 << CGEventType.keyDown.rawValue)
                | (1 << CGEventType.keyUp.rawValue)
                | (1 << CGEventType.flagsChanged.rawValue)
        let selfPointer = Unmanaged.passUnretained(self).toOpaque()

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: hotkeyEventTapCallback,
            userInfo: selfPointer
        ) else {
            ErrorLogStore.shared.log("Hotkey: failed to create CGEventTap, using NSEvent fallback")
            installNSEventMonitorFallback()
            scheduleEventTapRetryAfterAccessibilityGrant()
            return
        }

        accessibilityRetryWorkItem?.cancel()
        accessibilityRetryWorkItem = nil
        eventTap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        runLoopSource = source
        CFRunLoopAddSource(HotkeyInputRunLoop.shared.value, source, .commonModes)
        CFRunLoopWakeUp(HotkeyInputRunLoop.shared.value)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func installNSEventMonitorFallback() {
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [
            .keyDown,
            .keyUp,
            .flagsChanged
        ]) { [weak self] event in
            _ = self?.processNSEvent(event, canConsume: false)
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [
            .keyDown,
            .keyUp,
            .flagsChanged
        ]) { [weak self] event in
            guard let self else { return event }
            let shouldConsume = processNSEvent(event, canConsume: true)
            return shouldConsume ? nil : event
        }
    }

    private func scheduleEventTapRetryAfterAccessibilityGrant() {
        guard !PrivacyGuard.isAccessibilityGranted() else { return }
        guard accessibilityRetryWorkItem == nil else { return }

        let workItem = DispatchWorkItem { [weak self] in
            guard let self, isRunning, accessibilityRetryWorkItem != nil else { return }
            accessibilityRetryWorkItem = nil

            guard PrivacyGuard.isAccessibilityGranted() else {
                scheduleEventTapRetryAfterAccessibilityGrant()
                return
            }

            ErrorLogStore.shared.log("Hotkey: accessibility granted, restarting event tap service")
            start()
        }
        accessibilityRetryWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: workItem)
    }

    private func handleNSEvent(_ event: NSEvent) {
        _ = processNSEvent(event, canConsume: false)
    }

    func processNSEvent(_ event: NSEvent, canConsume: Bool) -> Bool {
        guard let eventType = physicalEventType(for: event.type) else { return false }
        return processPhysicalEvent(
            eventType: eventType,
            keyCode: Int(event.keyCode),
            modifierFlags: filteredFlags(event.modifierFlags),
            // AppKit raises an exception when isARepeat is read on a flags-changed event.
            isRepeat: eventType == .keyDown && event.isARepeat,
            canConsume: canConsume,
            timestamp: event.timestamp
        )
    }

    fileprivate func handleEventTapEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        inputLock.lock(); defer { inputLock.unlock() }
        guard eventTap != nil else { return Unmanaged.passUnretained(event) }
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        guard let eventType = physicalEventType(for: type) else {
            return Unmanaged.passUnretained(event)
        }

        let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = filteredFlags(NSEvent.ModifierFlags(rawValue: UInt(event.flags.rawValue)))
        let isRepeat = eventType == .keyDown && event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        let shouldConsume = processPhysicalEvent(
            eventType: eventType,
            keyCode: keyCode,
            modifierFlags: flags,
            isRepeat: isRepeat,
            canConsume: true,
            timestamp: TimeInterval(event.timestamp) / 1_000_000_000
        )
        return shouldConsume ? nil : Unmanaged.passUnretained(event)
    }

    func processPhysicalEvent(
        eventType: HotkeyPhysicalEventType?,
        keyCode: Int,
        modifierFlags: UInt,
        isRepeat: Bool,
        canConsume: Bool,
        timestamp: TimeInterval
    ) -> Bool {
        inputLock.lock(); defer { inputLock.unlock() }
        guard let eventType else { return false }

        if let pending = pendingVoiceRelease,
           Self.releasesVoiceBinding(pending.binding, eventType: eventType, keyCode: keyCode, flags: modifierFlags) {
            pendingVoiceRelease = nil
            handleGestureEvents([.end(pending.action)], context: .init(uptime: timestamp))
            DispatchQueue.main.async { [weak self] in self?.updateEventListening() }
        }

        if let event = ringModifier.handle(type: eventType, keyCode: keyCode, flags: modifierFlags,
                                           binding: ringModifierBinding) {
            dispatchRingModifierEvent(event)
        }
        let consumesRingModifier = eventType == .flagsChanged && keyCode == ringModifierBinding?.keyCode
        if let tapped = modifierDoubleTap.handle(type: eventType, keyCode: keyCode, flags: modifierFlags,
                                                 timestamp: timestamp) {
            dispatchModifierDoubleTap(tapped)
        }

        let activationHotkey = activationBinding
        let askHotkey = askBinding
        let personaHotkey = personaBinding
        let historyHotkey = historyBinding
        let screenshotHotkey = screenshotBinding
        let shouldConsume = canConsume && (consumesRingModifier || arbiter.shouldConsume(
            eventType: eventType,
            keyCode: keyCode,
            modifierFlags: modifierFlags,
            activationHotkey: activationHotkey,
            askHotkey: askHotkey,
            personaHotkey: personaHotkey,
            historyHotkey: historyHotkey,
            screenshotHotkey: screenshotHotkey,
            auxiliaryHotkey: auxiliaryBinding
        ))

        let stopEnabled = recordingStopEnabled?() == true
        let stopRequested = recordingStopGesture.handle(
            type: eventType, keyCode: keyCode, flags: modifierFlags, isRepeat: isRepeat,
            bindings: [activationHotkey, auxiliaryBinding, askHotkey].compactMap { $0 },
            enabled: stopEnabled, timestamp: timestamp
        )
        if stopRequested {
            // Discard the old gesture so neither shortcut's release can submit or restart it.
            arbiter = HotkeyGestureArbiter()
            syncPendingModifierActivationTimer()
            DispatchQueue.main.async { [weak self] in self?.onRecordingStop?() }
            return canConsume
        }
        if recordingStopGesture.suppressesActivation { return canConsume }
        if stopEnabled, recordingStopGesture.isPress || isRepeat {
            // Independent features must not change the held voice gesture. In particular,
            // passing their modifier chords to the voice arbiter can cancel hold-to-talk.
            func matches(_ binding: HotkeyBinding?) -> Bool {
                guard let binding else { return false }
                let expectedType: HotkeyPhysicalEventType = binding.isModifierOnlyTrigger ? .flagsChanged : .keyDown
                let heldVoiceBinding: HotkeyBinding?
                switch arbiter.phase {
                case .active(.activation), .pendingModifierActivation: heldVoiceBinding = activationHotkey
                case .active(.auxiliary): heldVoiceBinding = auxiliaryBinding
                case .active(.ask): heldVoiceBinding = askHotkey
                default: heldVoiceBinding = nil
                }
                // Keep modifiers required by the feature, ignoring only extra modifiers
                // belonging to the voice shortcut that is already being held.
                let extraVoiceFlags = (heldVoiceBinding?.modifierFlags ?? 0) & ~binding.modifierFlags
                let featureFlags = modifierFlags & ~extraVoiceFlags
                return eventType == expectedType && binding.matches(keyCode: keyCode, modifierFlags: featureFlags)
            }
            if matches(historyHotkey) {
                if recordingStopGesture.isPress { requestHistoryPicker() }
                return canConsume
            }
            if matches(screenshotHotkey) {
                if recordingStopGesture.isPress { requestScreenshot() }
                return canConsume
            }
            // Voice presses remain stop candidates; releases retain hold-to-talk behavior.
            return shouldConsume
        }

        switch eventType {
        case .keyDown:
            handleGestureEvents(
                arbiter.handleKeyDown(
                    keyCode: keyCode,
                    modifierFlags: modifierFlags,
                    isRepeat: isRepeat,
                    activationHotkey: activationHotkey,
                    askHotkey: askHotkey,
                    personaHotkey: personaHotkey,
                    historyHotkey: historyHotkey,
                    screenshotHotkey: screenshotHotkey,
                    auxiliaryHotkey: auxiliaryBinding,
                    timestamp: timestamp
                ),
                context: HotkeyEventContext(uptime: timestamp)
            )
        case .keyUp:
            handleGestureEvents(
                arbiter.handleKeyUp(
                    keyCode: keyCode,
                    activationHotkey: activationHotkey,
                    askHotkey: askHotkey,
                    auxiliaryHotkey: auxiliaryBinding,
                    timestamp: timestamp
                ),
                context: HotkeyEventContext(uptime: timestamp)
            )
        case .flagsChanged:
            handleGestureEvents(
                arbiter.handleFlagsChanged(
                    keyCode: keyCode,
                    modifierFlags: modifierFlags,
                    activationHotkey: activationHotkey,
                    askHotkey: askHotkey,
                    personaHotkey: personaHotkey,
                    historyHotkey: historyHotkey,
                    screenshotHotkey: screenshotHotkey,
                    auxiliaryHotkey: auxiliaryBinding,
                    timestamp: timestamp
                ),
                context: HotkeyEventContext(uptime: timestamp)
            )
        }

        return shouldConsume
    }

    /// One-shot shortcuts bound to a double tap of a lone modifier. Modifier events are
    /// never consumed for them, so the key keeps working in every app.
    private func dispatchModifierDoubleTap(_ keyCode: Int) {
        switch Self.modifierDoubleTapAction(
            keyCode: keyCode, history: historyBinding, screenshot: screenshotBinding, persona: personaBinding
        ) {
        case .history?:
            ErrorLogStore.shared.log("Hotkey(double tap): history")
            requestHistoryPicker()
        case .screenshot?:
            ErrorLogStore.shared.log("Hotkey(double tap): screenshot")
            requestScreenshot()
        case .personaPicker?:
            ErrorLogStore.shared.log("Hotkey(double tap): persona picker")
            DispatchQueue.main.async { [weak self] in self?.onPersonaPickerRequested?() }
        default:
            break
        }
    }

    /// The one-shot shortcut that owns a double tap of `keyCode`, if any.
    static func modifierDoubleTapAction(keyCode: Int, history: HotkeyBinding?, screenshot: HotkeyBinding?,
                                        persona: HotkeyBinding?) -> HotkeyAction? {
        func owns(_ binding: HotkeyBinding?) -> Bool {
            binding.map { $0.isLoneModifierDoubleTap && $0.keyCode == keyCode } ?? false
        }
        if owns(history) { return .history }
        if owns(screenshot) { return .screenshot }
        if owns(persona) { return .personaPicker }
        return nil
    }

    private func dispatchRingModifierEvent(_ event: RingModifierHotkey.Event) {
        if event == .began {
            ringLatency = beginShortcutTrace(.ring)
        }
        let trace = ringLatency
        if event != .began {
            ringLatency = nil
        }
        ShortcutLatency.deliver(trace) { [weak self] in
            switch event {
            case .began:
                ShortcutLatency.record(.callback)
                ShortcutLatency.record(.ringPressed)
                self?.onShortcutRequested?(.action(.ring))
            case .ended:
                ShortcutLatency.record(.ringReleased)
                self?.onShortcutReleased?(.action(.ring))
            case .cancelled:
                ShortcutLatency.record(.ringCancelled)
                self?.onShortcutCancelled?(.action(.ring))
            }
        }
    }

    private func filteredFlags(_ flags: NSEvent.ModifierFlags) -> UInt {
        UInt(flags.intersection([.command, .shift, .control, .option, .function]).rawValue)
    }

    static func releasesVoiceBinding(
        _ binding: HotkeyBinding, eventType: HotkeyPhysicalEventType, keyCode: Int, flags: UInt
    ) -> Bool {
        if eventType == .keyUp { return keyCode == binding.keyCode && binding.physicalModifierKeys.isEmpty }
        guard eventType == .flagsChanged, binding.physicalModifierKeys.contains(keyCode) else { return false }
        return flags & HotkeyBinding.modifierFlag(for: keyCode) == 0
    }

    private func physicalEventType(for type: NSEvent.EventType) -> HotkeyPhysicalEventType? {
        switch type {
        case .keyDown:
            .keyDown
        case .keyUp:
            .keyUp
        case .flagsChanged:
            .flagsChanged
        default:
            nil
        }
    }

    private func physicalEventType(for type: CGEventType) -> HotkeyPhysicalEventType? {
        switch type {
        case .keyDown:
            .keyDown
        case .keyUp:
            .keyUp
        case .flagsChanged:
            .flagsChanged
        default:
            nil
        }
    }

    private func handleGestureEvents(
        _ events: [HotkeyGestureEvent],
        context: HotkeyEventContext = HotkeyEventContext()
    ) {
        syncPendingModifierActivationTimer()

        for event in events {
            switch event {
            case .auxiliaryPromoted:
                RecordingStartupLatencyTrace.shared.mark("hotkey.auxiliary_promoted")
                DispatchQueue.main.async { [weak self] in self?.onAuxiliaryPromoted?(context) }
            case .begin(.auxiliary):
                RecordingStartupLatencyTrace.shared.begin("hotkey.auxiliary_begin", physicalUptime: context.uptime)
                DispatchQueue.main.async { [weak self] in self?.onAuxiliaryPressBegan?(context) }
            case .end(.auxiliary):
                DispatchQueue.main.async { [weak self] in self?.onAuxiliaryPressEnded?(context) }
            case .cancel(.auxiliary):
                break
            case .activationTapped:
                ErrorLogStore.shared.log("Hotkey(NSEvent): activation tap")
                RecordingStartupLatencyTrace.shared.mark("hotkey.activation_tap")
                DispatchQueue.main.async { [weak self] in
                    self?.onActivationTap?(context)
                }
            case .begin(.activation):
                ErrorLogStore.shared.log("Hotkey(NSEvent): activation down")
                RecordingStartupLatencyTrace.shared.begin("hotkey.activation_begin", physicalUptime: context.uptime)
                DispatchQueue.main.async { [weak self] in
                    self?.onActivationPressBegan?(context)
                }
            case .end(.activation):
                ErrorLogStore.shared.log("Hotkey(NSEvent): activation up")
                RecordingStartupLatencyTrace.shared.mark("hotkey.activation_end")
                DispatchQueue.main.async { [weak self] in
                    self?.onActivationPressEnded?(context)
                }
            case .cancel(.activation):
                ErrorLogStore.shared.log("Hotkey(NSEvent): activation cancel")
                RecordingStartupLatencyTrace.shared.mark("hotkey.activation_cancel")
                DispatchQueue.main.async { [weak self] in
                    self?.onActivationCancelled?()
                }
            case .cancel(.ask), .cancel(.personaPicker), .cancel(.history), .cancel(.screenshot):
                break
            case .begin(.ask):
                ErrorLogStore.shared.log("Hotkey(NSEvent): ask down")
                RecordingStartupLatencyTrace.shared.mark("hotkey.ask_begin")
                let trace = ShortcutLatency.begin(.launcher)
                DispatchQueue.main.async { [weak self] in
                    ShortcutLatency.$current.withValue(trace) {
                        ShortcutLatency.record(.callback)
                        self?.onAskPressBegan?(context)
                    }
                }
            case .end(.ask):
                ErrorLogStore.shared.log("Hotkey(NSEvent): ask up")
                RecordingStartupLatencyTrace.shared.mark("hotkey.ask_end")
                DispatchQueue.main.async { [weak self] in
                    self?.onAskPressEnded?()
                }
            case .begin(.personaPicker), .end(.personaPicker), .begin(.history), .end(.history),
                 .begin(.screenshot), .end(.screenshot):
                break
            case .personaRequested:
                ErrorLogStore.shared.log("Hotkey(NSEvent): persona picker")
                DispatchQueue.main.async { [weak self] in
                    self?.onPersonaPickerRequested?()
                }
            case .historyRequested:
                ErrorLogStore.shared.log("Hotkey(NSEvent): history")
                requestHistoryPicker()
            case .screenshotRequested:
                ErrorLogStore.shared.log("Hotkey(NSEvent): screenshot")
                requestScreenshot()
            }
        }
    }

    private func requestHistoryPicker() {
        inputLock.lock(); defer { inputLock.unlock() }
        let now = Date()
        if let lastHistoryRequestAt,
           now.timeIntervalSince(lastHistoryRequestAt) < Self.duplicateHistoryRequestSuppression {
            ErrorLogStore.shared.log("Hotkey: suppressed duplicate History request")
            return
        }
        lastHistoryRequestAt = now
        let trace = ShortcutLatency.begin(.clipboard)
        DispatchQueue.main.async { [weak self] in
            ShortcutLatency.$current.withValue(trace) {
                ShortcutLatency.record(.callback)
                self?.onHistoryRequested?()
            }
        }
    }

    /// The event tap and the system hotkey both report one press; deliver it once.
    private func requestScreenshot() {
        inputLock.lock(); defer { inputLock.unlock() }
        let now = Date()
        if let lastScreenshotRequestAt,
           now.timeIntervalSince(lastScreenshotRequestAt) < Self.duplicateHistoryRequestSuppression {
            return
        }
        lastScreenshotRequestAt = now
        let trace = ShortcutLatency.begin(.screenshot)
        DispatchQueue.main.async { [weak self] in
            ShortcutLatency.$current.withValue(trace) {
                ShortcutLatency.record(.callback)
                self?.onScreenshotRequested?()
            }
        }
    }

    private func syncPendingModifierActivationTimer() {
        guard arbiter.hasPendingModifierActivation else {
            pendingModifierActivationWorkItem?.cancel()
            pendingModifierActivationWorkItem = nil
            return
        }

        guard pendingModifierActivationWorkItem == nil else { return }

        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            inputLock.lock(); defer { inputLock.unlock() }
            pendingModifierActivationWorkItem = nil
            handleGestureEvents(arbiter.handlePendingModifierActivationTimeout())
        }
        pendingModifierActivationWorkItem = workItem
        DispatchQueue.main.asyncAfter(
            deadline: .now() + Self.modifierShortcutArbitrationDelay,
            execute: workItem
        )
    }
}
