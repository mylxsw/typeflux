import AppKit
import Carbon.HIToolbox
import Foundation

private func hotkeyRecorderEventTapCallback(
    proxy _: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let recorder = Unmanaged<HotkeyRecorder>.fromOpaque(refcon).takeUnretainedValue()
    return recorder.handleEventTapEvent(type: type, event: event)
}

final class HotkeyRecorder: ObservableObject {
    private static let doubleTapMaximumInterval: TimeInterval = 0.45

    @Published var isRecording: Bool = false

    private var acceptChord: ((HotkeyBinding) -> Bool)?
    private var pendingChordWorkItem: DispatchWorkItem?
    private var supportsAuxiliaryBindings = false
    private var allowsModifierDoubleTap = false
    private var modifierDoubleTap = ModifierDoubleTapDetector()
    private var auxiliaryCapture = AuxiliaryHotkeyCapture()
    private var localMonitor: Any?
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var onCancel: (() -> Void)?
    private var onRecorded: ((HotkeyBinding) -> Void)?
    private var pendingModifierOnlyBinding: HotkeyBinding?
    private var pendingModifierOnlyWorkItem: DispatchWorkItem?
    private var lastModifierTap: ModifierTap?

    private struct ModifierTap {
        let binding: HotkeyBinding
        let timestamp: TimeInterval
    }

    /// `allowsModifierDoubleTap` also records a double tap of any lone modifier
    /// (left ⌘, ⇧, ⌃…), for the one-shot shortcuts that support it.
    func start(supportsAuxiliaryBindings: Bool = false, allowsModifierDoubleTap: Bool = false,
               onCancel: (() -> Void)? = nil, onRecorded: @escaping (HotkeyBinding) -> Void) {
        stop()
        self.supportsAuxiliaryBindings = supportsAuxiliaryBindings
        self.allowsModifierDoubleTap = allowsModifierDoubleTap
        modifierDoubleTap = ModifierDoubleTapDetector()
        auxiliaryCapture = AuxiliaryHotkeyCapture()
        isRecording = true
        self.onRecorded = onRecorded
        self.onCancel = onCancel

        if installEventTapIfPossible() {
            return
        }

        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            self?.processRecordedEvent(event) == true ? nil : event
        }
    }

    func startChordRecording(onCancel: @escaping () -> Void,
                             accept: @escaping (HotkeyBinding) -> Bool,
                             onRecorded: @escaping (HotkeyBinding) -> Void) {
        start(onCancel: onCancel, onRecorded: onRecorded)
        acceptChord = accept
    }

    func stop() {
        if let eventTap {
            CGEvent.tapEnable(tap: eventTap, enable: false)
            if let runLoopSource {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
            }
            CFMachPortInvalidate(eventTap)
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
        }
        localMonitor = nil
        eventTap = nil
        runLoopSource = nil
        acceptChord = nil
        pendingChordWorkItem?.cancel()
        pendingChordWorkItem = nil
        onRecorded = nil
        onCancel = nil
        allowsModifierDoubleTap = false
        pendingModifierOnlyWorkItem?.cancel()
        pendingModifierOnlyWorkItem = nil
        pendingModifierOnlyBinding = nil
        lastModifierTap = nil
        isRecording = false
    }

    private func installEventTapIfPossible() -> Bool {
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
            callback: hotkeyRecorderEventTapCallback,
            userInfo: selfPointer
        ) else {
            return false
        }

        eventTap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    fileprivate func handleEventTapEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let eventTap {
                CGEvent.tapEnable(tap: eventTap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        guard let eventType = nsEventType(for: type) else {
            return Unmanaged.passUnretained(event)
        }

        let shouldConsume = processRecordedEvent(
            eventType: eventType,
            keyCode: Int(event.getIntegerValueField(.keyboardEventKeycode)),
            modifierFlags: Self.filteredFlags(NSEvent.ModifierFlags(rawValue: UInt(event.flags.rawValue))),
            isRepeat: eventType == .keyDown && event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        )
        return shouldConsume ? nil : Unmanaged.passUnretained(event)
    }

    func processRecordedEvent(_ event: NSEvent) -> Bool {
        processRecordedEvent(
            eventType: event.type,
            keyCode: Int(event.keyCode),
            modifierFlags: Self.filteredFlags(event.modifierFlags),
            isRepeat: event.type == .keyDown && event.isARepeat
        )
    }

    func processRecordedEvent(
        eventType: NSEvent.EventType,
        keyCode: Int,
        modifierFlags: UInt,
        isRepeat: Bool,
        timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Bool {
        if acceptChord != nil {
            guard eventType == .keyDown else { return false }
            if !isRepeat { enqueueChordKeyDown(keyCode, modifierFlags: modifierFlags) }
            return true
        }
        if eventType == .keyDown, keyCode == kVK_Escape, let onCancel {
            stop()
            onCancel()
            return true
        }
        if allowsModifierDoubleTap, !supportsAuxiliaryBindings, !isRepeat,
           let physicalType = Self.physicalEventType(eventType),
           let tapped = modifierDoubleTap.handle(type: physicalType, keyCode: keyCode, flags: modifierFlags,
                                                 timestamp: timestamp),
           Self.modifierOnlyBinding(keyCode: tapped, modifierFlags: HotkeyBinding.modifierFlag(for: tapped)) == nil {
            // Right ⌘, right ⌥ and Fn keep their existing single or double tap capture below.
            completeRecording(HotkeyBinding(
                keyCode: tapped, modifierFlags: HotkeyBinding.modifierFlag(for: tapped), pressCount: 2
            ))
            return false
        }
        if supportsAuxiliaryBindings {
            guard let binding = auxiliaryCapture.handle(
                type: eventType, keyCode: keyCode, flags: modifierFlags,
                isRepeat: isRepeat, timestamp: ProcessInfo.processInfo.systemUptime
            ) else { return true }
            pendingModifierOnlyWorkItem?.cancel()
            if binding.pressCount == 2 || binding.modifierKeyCodes != nil || modifierFlags != 0 && binding.physicalModifierKeys.isEmpty {
                completeRecording(binding)
            } else {
                let workItem = DispatchWorkItem { [weak self] in self?.completeRecording(binding) }
                pendingModifierOnlyWorkItem = workItem
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.doubleTapMaximumInterval, execute: workItem)
            }
            return true
        }
        if eventType == .flagsChanged {
            return processModifierOnlyRecordingEvent(
                keyCode: keyCode,
                modifierFlags: modifierFlags,
                timestamp: Date().timeIntervalSinceReferenceDate
            )
        }

        guard let binding = Self.recordedBinding(
            eventType: eventType,
            keyCode: keyCode,
            modifierFlags: modifierFlags,
            isRepeat: isRepeat
        ) else {
            return eventType == .keyDown && isRepeat
        }

        completeRecording(binding)
        return true
    }

    private func enqueueChordKeyDown(_ keyCode: Int, modifierFlags: UInt) {
        if keyCode == kVK_Escape {
            pendingChordWorkItem?.cancel()
            enqueueChordWork { recorder in
                let onCancel = recorder.onCancel
                recorder.stop()
                onCancel?()
            }
        } else if pendingChordWorkItem == nil {
            let flags = modifierFlags & ~NSEvent.ModifierFlags.function.rawValue
            let binding = HotkeyBinding(keyCode: keyCode, modifierFlags: flags)
            enqueueChordWork { recorder in
                guard recorder.acceptChord?(binding) == true else { return }
                let onRecorded = recorder.onRecorded
                recorder.stop()
                onRecorded?(binding)
            }
        }
    }

    // Setting changes can synchronously re-register Carbon hotkeys through WindowServer.
    // Finish the event-tap callback before validating, stopping, or saving the chord.
    private func enqueueChordWork(_ work: @escaping (HotkeyRecorder) -> Void) {
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            pendingChordWorkItem = nil
            work(self)
        }
        pendingChordWorkItem = item
        DispatchQueue.main.async(execute: item)
    }

    private static func physicalEventType(_ type: NSEvent.EventType) -> HotkeyPhysicalEventType? {
        switch type {
        case .keyDown: .keyDown
        case .keyUp: .keyUp
        case .flagsChanged: .flagsChanged
        default: nil
        }
    }

    private func nsEventType(for type: CGEventType) -> NSEvent.EventType? {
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

    static func recordedBinding(
        eventType: NSEvent.EventType,
        keyCode: Int,
        modifierFlags: UInt,
        isRepeat: Bool
    ) -> HotkeyBinding? {
        if eventType == .flagsChanged {
            return modifierOnlyBinding(keyCode: keyCode, modifierFlags: modifierFlags)
        }

        guard eventType == .keyDown, !isRepeat, modifierFlags != 0 else { return nil }
        return HotkeyBinding(keyCode: keyCode, modifierFlags: modifierFlags)
    }

    private func processModifierOnlyRecordingEvent(
        keyCode: Int,
        modifierFlags: UInt,
        timestamp: TimeInterval
    ) -> Bool {
        guard let binding = Self.modifierOnlyBinding(keyCode: keyCode, modifierFlags: modifierFlags) else {
            return pendingModifierOnlyBinding?.keyCode == keyCode
        }

        if let lastModifierTap,
           lastModifierTap.binding.keyCode == binding.keyCode,
           lastModifierTap.binding.modifierFlags == binding.modifierFlags,
           timestamp - lastModifierTap.timestamp <= Self.doubleTapMaximumInterval {
            pendingModifierOnlyWorkItem?.cancel()
            pendingModifierOnlyWorkItem = nil
            pendingModifierOnlyBinding = nil
            self.lastModifierTap = nil
            completeRecording(
                HotkeyBinding(
                    keyCode: binding.keyCode,
                    modifierFlags: binding.modifierFlags,
                    pressCount: 2
                )
            )
            return true
        }

        pendingModifierOnlyWorkItem?.cancel()
        pendingModifierOnlyBinding = binding
        lastModifierTap = ModifierTap(binding: binding, timestamp: timestamp)

        let workItem = DispatchWorkItem { [weak self] in
            guard let self, let pendingModifierOnlyBinding else { return }
            completeRecording(pendingModifierOnlyBinding)
        }
        pendingModifierOnlyWorkItem = workItem
        DispatchQueue.main.asyncAfter(
            deadline: .now() + Self.doubleTapMaximumInterval,
            execute: workItem
        )
        return true
    }

    private func completeRecording(_ binding: HotkeyBinding) {
        pendingModifierOnlyWorkItem?.cancel()
        pendingModifierOnlyWorkItem = nil
        pendingModifierOnlyBinding = nil
        lastModifierTap = nil
        onRecorded?(binding)
        stop()
    }

    private static func modifierOnlyBinding(keyCode: Int, modifierFlags: UInt) -> HotkeyBinding? {
        let expectedModifierFlags: UInt? = switch keyCode {
        case HotkeyBinding.rightCommandKeyCode:
            UInt(NSEvent.ModifierFlags.command.rawValue)
        case HotkeyBinding.rightOptionKeyCode:
            UInt(NSEvent.ModifierFlags.option.rawValue)
        case HotkeyBinding.functionKeyCode:
            UInt(NSEvent.ModifierFlags.function.rawValue)
        default:
            nil
        }

        guard let expectedModifierFlags else { return nil }
        guard modifierFlags & expectedModifierFlags == expectedModifierFlags else { return nil }
        return HotkeyBinding(keyCode: keyCode, modifierFlags: expectedModifierFlags)
    }

    private static func filteredFlags(_ flags: NSEvent.ModifierFlags) -> UInt {
        UInt(flags.intersection([.command, .option, .control, .shift, .function]).rawValue)
    }
}
