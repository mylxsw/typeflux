import AppKit
import ApplicationServices

@MainActor
protocol WindowManaging: AnyObject {
    func captureLauncherTarget(pid: pid_t?) -> UUID
    func perform(_ action: WindowAction, launcherTarget: UUID?)
    func performShortcut(_ action: WindowAction, pid: pid_t?)
}

private enum WindowInvocation {
    case launcher(UUID?)
    case shortcut(pid_t?)

    var isShortcut: Bool {
        if case .shortcut = self { return true }
        return false
    }
}

@MainActor
final class WindowManager: WindowManaging {
    private let settings: SettingsStore
    private let permissionNotice: () -> Void
    private let queue = DispatchQueue(label: "ai.typeflux.window-management", qos: .userInitiated)
    private let worker = WindowAXWorker()
    private var showedPermissionNotice = false

    init(settings: SettingsStore, permissionNotice: @escaping () -> Void) {
        self.settings = settings
        self.permissionNotice = permissionNotice
    }

    static var frontmostPID: pid_t? {
        NSWorkspace.shared.frontmostApplication?.processIdentifier
    }

    func captureLauncherTarget(pid: pid_t?) -> UUID {
        let token = UUID()
        let enabled = settings.windowManagementEnabled
        queue.async { [worker] in
            worker.capture(token, pid: enabled && PrivacyGuard.isAccessibilityGranted() ? pid : nil)
        }
        return token
    }

    func perform(_ action: WindowAction, launcherTarget: UUID?) {
        submit(action, invocation: .launcher(launcherTarget))
    }

    func performShortcut(_ action: WindowAction, pid: pid_t?) {
        submit(action, invocation: .shortcut(pid))
    }

    private func submit(_ action: WindowAction, invocation: WindowInvocation) {
        guard settings.windowManagementEnabled else { return }
        let options = WindowLayout.Options(gap: CGFloat(settings.windowManagementGap),
                                           repeatMode: settings.windowShortcutRepeat,
                                           fromShortcut: invocation.isShortcut)
        let screens = Self.screens()
        queue.async { [weak self, worker] in
            guard PrivacyGuard.isAccessibilityGranted() else {
                DispatchQueue.main.async { [weak self] in self?.showPermissionFeedback() }
                return
            }
            let succeeded = worker.perform(action, invocation: invocation, screens: screens, options: options)
            if !succeeded { DispatchQueue.main.async { NSSound.beep() } }
        }
    }

    private func showPermissionFeedback() {
        if showedPermissionNotice {
            NSSound.beep()
        } else {
            showedPermissionNotice = true
            permissionNotice()
        }
    }

    private static func screens() -> [WindowLayout.Screen] {
        let screens = NSScreen.screens
        guard let primary = screens.first else { return [] }
        func convert(_ frame: CGRect) -> CGRect {
            CGRect(x: frame.minX, y: primary.frame.maxY - frame.maxY, width: frame.width, height: frame.height)
        }
        return screens.compactMap { screen in
            guard let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?
                .uint32Value else { return nil }
            return .init(id: id, frame: convert(screen.frame), visible: convert(screen.visibleFrame))
        }
    }
}

/// All AX calls and history access run on the window manager's serial queue.
private final class WindowAXWorker: @unchecked Sendable {
    private struct Target {
        let application: AXUIElement
        let window: AXUIElement
    }

    private var launcherTarget: (UUID, Target?)?
    private var history: [AXUIElement: WindowLayout.History] = [:]
    private var historyOrder: [AXUIElement] = []

    func capture(_ token: UUID, pid: pid_t?) {
        launcherTarget = (token, pid.flatMap(focusedWindow))
    }

    func perform(_ action: WindowAction, invocation: WindowInvocation, screens: [WindowLayout.Screen],
                 options: WindowLayout.Options) -> Bool {
        let target: Target? = switch invocation {
        case let .launcher(token): launcherTarget.flatMap { $0.0 == token ? $0.1 : nil }
        case let .shortcut(pid): pid.flatMap(focusedWindow)
        }
        guard let target, let current = frame(target.window),
              attribute(target.window, "AXFullScreen") as? Bool != true,
              let decision = WindowLayout.plan(action, frame: current, screens: screens,
                                               history: history[target.window], options: options)
        else { return false }
        guard case let .move(requested, anchor, pendingHistory) = decision else { return true }
        if WindowLayout.matches(current, requested) {
            remember(pendingHistory, actual: current, for: target.window)
            return true
        }
        let enhancedUI = "AXEnhancedUserInterface"
        let wasEnhanced = attribute(target.application, enhancedUI) as? Bool == true
        let restoreEnhanced = wasEnhanced
            && AXUIElementSetAttributeValue(target.application, enhancedUI as CFString, kCFBooleanFalse) == .success
        defer {
            if restoreEnhanced {
                AXUIElementSetAttributeValue(target.application, enhancedUI as CFString, kCFBooleanTrue)
            }
        }
        guard let result = apply(requested, current: current, anchor: anchor, to: target.window) else { return false }
        if result.succeeded || (pendingHistory != nil && !WindowLayout.matches(result.frame, current)) {
            remember(pendingHistory, actual: result.frame, for: target.window)
        }
        return result.succeeded
    }

    private func remember(_ pending: WindowLayout.History?, actual: CGRect, for window: AXUIElement) {
        historyOrder.removeAll { $0 == window }
        guard var pending else { history.removeValue(forKey: window); return }
        pending.actual = actual
        history[window] = pending
        historyOrder.append(window)
        if historyOrder.count > 128 {
            history.removeValue(forKey: historyOrder.removeFirst())
        }
    }

    private func focusedWindow(pid: pid_t) -> Target? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        guard let value = attribute(app, kAXFocusedWindowAttribute), CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        // swiftlint:disable:next force_cast
        let window = value as! AXUIElement
        AXUIElementSetMessagingTimeout(window, 0.25)
        return Target(application: app, window: window)
    }

    private func apply(_ target: CGRect, current: CGRect, anchor: CGPoint,
                       to window: AXUIElement) -> (frame: CGRect, succeeded: Bool)? {
        var position = target.origin
        var size = target.size
        // Move first so the destination screen's sizing constraints apply. Read back
        // after resizing, since an app can accept the request and clamp its dimensions.
        if !originMatches(current.origin, position) {
            _ = set(window, kAXPositionAttribute, .cgPoint, &position)
        }
        let resized = abs(current.width - size.width) < 1 && abs(current.height - size.height) < 1
            || set(window, kAXSizeAttribute, .cgSize, &size)
        guard let measured = frame(window) else { return nil }
        position = WindowLayout.alignedOrigin(target: target, actual: measured.size, anchor: anchor)
        if originMatches(measured.origin, position) {
            return (measured, resized)
        }
        _ = set(window, kAXPositionAttribute, .cgPoint, &position)
        guard let actual = frame(window) else { return nil }
        return (actual, resized && originMatches(actual.origin, position))
    }

    private func originMatches(_ first: CGPoint, _ second: CGPoint) -> Bool {
        abs(first.x - second.x) < 2 && abs(first.y - second.y) < 2
    }

    private func frame(_ window: AXUIElement) -> CGRect? {
        var position = CGPoint.zero
        var size = CGSize.zero
        guard read(window, kAXPositionAttribute, .cgPoint, &position),
              read(window, kAXSizeAttribute, .cgSize, &size),
              size.width > 0, size.height > 0,
              [position.x, position.y, size.width, size.height].allSatisfy(\.isFinite)
        else { return nil }
        return CGRect(origin: position, size: size)
    }

    private func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value
    }

    private func read<T>(_ element: AXUIElement, _ key: String, _ type: AXValueType, _ output: inout T) -> Bool {
        guard let value = attribute(element, key), CFGetTypeID(value) == AXValueGetTypeID() else { return false }
        // swiftlint:disable:next force_cast
        let boxed = value as! AXValue
        return withUnsafeMutablePointer(to: &output) { AXValueGetValue(boxed, type, $0) }
    }

    private func set<T>(_ element: AXUIElement, _ key: String, _ type: AXValueType, _ input: inout T) -> Bool {
        guard let value = withUnsafePointer(to: &input, { AXValueCreate(type, $0) }) else { return false }
        return AXUIElementSetAttributeValue(element, key as CFString, value) == .success
    }
}
