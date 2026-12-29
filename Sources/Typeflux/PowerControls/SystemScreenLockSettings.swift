import AppKit
import ApplicationServices

/// Selects the standard Lock Screen setting through its own UI. macOS prompts for the password.
@MainActor
final class SystemScreenLockSettings: ScreenLockChanging {
    private static let settingsID = "com.apple.systempreferences"
    private static let extensionURL = URL(fileURLWithPath: "/System/Library/ExtensionKit/Extensions/LockScreen.appex")
    private static let panelURL = URL(string: "x-apple.systempreferences:com.apple.Lock-Screen-Settings.extension")
    private static let passwordLabel = "Require password after screen saver begins or display is turned off"
    private let runner: any ProcessCommandRunning

    init(runner: any ProcessCommandRunning = ProcessCommandRunner(timeout: 3, outputLimit: 4096)) {
        self.runner = runner
    }

    func currentDelay() async throws -> ScreenLockDelay {
        let result = try await runner.run(executablePath: "/usr/sbin/sysadminctl", arguments: ["-screenLock", "status"])
        guard result.exitCode == 0, let delay = ScreenLockDelay.parseStatus(result.stderr + "\n" + result.stdout)
        else { throw ScreenLockError.unavailable }
        return delay
    }

    func changeDelay(from: ScreenLockDelay, to: ScreenLockDelay, targetTitle: String?,
                     beforeSelection: (String) throws -> Void) async throws {
        let choices = ScreenLockDelay.settingsChoices
        guard let original = choices.firstIndex(of: from)
        else { throw ScreenLockError.unsupportedDelay }
        let popup = try await openPasswordPicker()
        guard let value = attribute(popup, kAXValueAttribute) as? String,
              AXUIElementPerformAction(popup, kAXPressAction as CFString) == .success
        else { throw ScreenLockError.unavailable }

        // Some versions publish the AX menu on the next run-loop turn.
        var menu = children(popup).first { role($0) == kAXMenuRole }
        for _ in 0..<5 where menu == nil {
            try await Task.sleep(for: .milliseconds(100))
            menu = children(popup).first { role($0) == kAXMenuRole }
        }
        guard let menu else { throw ScreenLockError.unavailable }
        let items = children(menu).filter { role($0) == kAXMenuItemRole }
        let titles = items.compactMap { attribute($0, kAXTitleAttribute) as? String }
        // Refuse to act if Apple adds, removes or moves the bookends of the standard options,
        // or if the selection no longer agrees with the live setting just read.
        let neverLabels = localizedLabels("Never")
        let target = targetTitle.flatMap { titles.firstIndex(of: $0) }
            ?? (to == .never ? titles.firstIndex(where: neverLabels.contains) : nil)
        guard titles.count == choices.count, Set(titles).count == choices.count, let target,
              let first = titles.first, localizedLabels("Immediately").contains(first),
              let last = titles.last, neverLabels.contains(last), titles[original] == value,
              (to == .never) == neverLabels.contains(titles[target]) else {
            AXUIElementPerformAction(menu, kAXCancelAction as CFString)
            throw ScreenLockError.unavailable
        }
        do {
            try beforeSelection(value)
        } catch {
            AXUIElementPerformAction(menu, kAXCancelAction as CFString)
            throw error
        }
        let selection = AXUIElementPerformAction(items[target], kAXPressAction as CFString)
        guard selection == .success || selection == .cannotComplete else {
            AXUIElementPerformAction(menu, kAXCancelAction as CFString)
            throw ScreenLockError.unavailable
        }
        // A modal AX action can time out even when it opened the password sheet.
        // Read the effective setting instead of pressing again or trusting the popup's value.
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(35)
        while clock.now < deadline {
            if try await currentDelay() == to { return }
            try await Task.sleep(for: .milliseconds(500))
        }
        throw ScreenLockError.notApplied
    }

    func confirmNoPendingAuthorization() async throws {
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: Self.settingsID).isEmpty else { return }
        _ = try await openPasswordPicker()
    }

    private func openPasswordPicker() async throws -> AXUIElement {
        guard AXIsProcessTrusted() else {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
            throw ScreenLockError.accessRequired
        }
        guard let url = Self.panelURL, NSWorkspace.shared.open(url) else { throw ScreenLockError.unavailable }
        let labels = localizedLabels(Self.passwordLabel)
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(4)
        while clock.now < deadline {
            try Task.checkCancellation()
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: Self.settingsID).first {
                let element = AXUIElementCreateApplication(app.processIdentifier)
                AXUIElementSetMessagingTimeout(element, 0.3)
                let nodes = (attribute(element, kAXWindowsAttribute) as? [AXUIElement] ?? [])
                    .flatMap { descendants($0, depth: 7) }
                let pickers = nodes.filter { element in
                    role(element) == kAXPopUpButtonRole && [kAXTitleAttribute, kAXDescriptionAttribute].contains { key in
                        (attribute(element, key) as? String).map(labels.contains) == true
                    }
                }
                if !nodes.contains(where: {
                    role($0) == kAXSheetRole || (role($0) == kAXWindowRole
                        && attribute($0, kAXModalAttribute) as? Bool == true)
                }),
                   pickers.count == 1, let popup = pickers.first,
                   attribute(popup, kAXEnabledAttribute) as? Bool == true { return popup }
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw ScreenLockError.unavailable
    }

    private func localizedLabels(_ key: String) -> Set<String> {
        guard let bundle = Bundle(url: Self.extensionURL) else { return [key] }
        var labels: Set<String> = [key, bundle.localizedString(forKey: key, value: key, table: nil)]
        if let url = bundle.url(forResource: "Localizable", withExtension: "loctable"),
           let data = try? Data(contentsOf: url),
           let table = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            labels.formUnion(table.values.compactMap { ($0 as? [String: String])?[key] })
        } else {
            for language in bundle.localizations {
                if let url = bundle.url(forResource: language, withExtension: "lproj"),
                   let localization = Bundle(url: url) {
                    labels.insert(localization.localizedString(forKey: key, value: key, table: nil))
                }
            }
        }
        return labels
    }

    private func descendants(_ element: AXUIElement, depth: Int) -> [AXUIElement] {
        [element] + (depth > 0 ? children(element).flatMap { descendants($0, depth: depth - 1) } : [])
    }

    private func children(_ element: AXUIElement) -> [AXUIElement] {
        attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    private func role(_ element: AXUIElement) -> String? {
        attribute(element, kAXRoleAttribute) as? String
    }

    private func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value
    }
}
