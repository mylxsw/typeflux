import SwiftUI

/// The services the launcher's badges read; nil uses the shared ones.
struct PowerControlServices {
    var keepAwake: KeepAwakeService
    var keyboardLock: KeyboardLockService
}

private struct PowerControlServicesKey: EnvironmentKey {
    static let defaultValue: PowerControlServices? = nil
}

extension EnvironmentValues {
    var powerControlServices: PowerControlServices? {
        get { self[PowerControlServicesKey.self] }
        set { self[PowerControlServicesKey.self] = newValue }
    }
}

/// Whether Keep Awake or Lock Keyboard is on, beside the keyword wherever the launcher lists it.
struct PowerControlStatusBadge: View {
    var command: AskSystemCommand
    @Environment(\.powerControlServices) private var services

    var body: some View {
        PowerControlStatusBadgeContent(command: command, keepAwake: services?.keepAwake ?? .shared,
                                       keyboardLock: services?.keyboardLock ?? .shared)
    }

    /// "On · 42 min left", "On", or "Off".
    static func status(_ command: AskSystemCommand, keepAwake: KeepAwakeSession?, keyboardLock: KeyboardLockSession?,
                       at date: Date) -> (text: String, active: Bool) {
        switch command {
        case .keepAwake:
            guard let keepAwake else { return (L("power.status.off"), false) }
            guard let remaining = keepAwake.remaining(at: date) else { return (L("power.status.on"), true) }
            return (L("power.status.on") + " · " + L("power.keepAwake.remaining", PowerControlDuration.remaining(remaining)),
                    true)
        case .lockKeyboard:
            return keyboardLock == nil ? (L("power.status.off"), false) : (L("power.status.on"), true)
        default:
            return ("", false)
        }
    }
}

private struct PowerControlStatusBadgeContent: View {
    var command: AskSystemCommand
    @ObservedObject var keepAwake: KeepAwakeService
    @ObservedObject var keyboardLock: KeyboardLockService

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let status = PowerControlStatusBadge.status(command, keepAwake: keepAwake.session, keyboardLock: keyboardLock.session,
                                     at: context.date)
            Text(status.text).font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundStyle(status.active ? StudioTheme.success : StudioTheme.textSecondary)
                .padding(.horizontal, 7).frame(height: 19)
                .background((status.active ? StudioTheme.success : StudioTheme.textTertiary).opacity(0.15), in: Capsule())
                .lineLimit(1)
                .fixedSize()
                .accessibilityIdentifier("power.badge.\(command.rawValue)")
        }
    }
}
