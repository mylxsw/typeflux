import AppKit
import Carbon.HIToolbox
import SwiftUI

@MainActor
struct WindowManagementSettingsView: View {
    let settings: SettingsStore
    @StateObject private var recorder: HotkeyRecorder
    @State private var recording: WindowAction?
    @State private var problem: HotkeyConflictChecker.Problem?
    @State private var enabled = true
    @State private var gap = 0
    @State private var repeatMode = WindowShortcutRepeat.cycle
    @State private var bindings: [WindowAction: HotkeyBinding] = [:]
    @State private var failures: Set<WindowAction> = []

    init(settings: SettingsStore, recorder: @autoclosure @escaping () -> HotkeyRecorder = HotkeyRecorder()) {
        self.settings = settings
        _recorder = StateObject(wrappedValue: recorder())
    }

    var body: some View {
        TFPaneHeader(systemImage: LauncherSettingsPane.window.symbol, title: L("window.title"),
                     subtitle: L("window.subtitle"))
        VStack(alignment: .leading, spacing: TFMetrics.sectionSpacing) {
            options
            TFFormSection(title: L("window.actions")) {
                if WindowAction.allCases.contains(where: { $0.presetKeyCode != nil && bindings[$0] == nil }) {
                    Button(L("window.presets")) {
                        stopRecording()
                        settings.applyWindowHotkeyPresets(isAvailable: SystemHotkeyPool.isWindowShortcutAvailable)
                        reload()
                    }
                    .buttonStyle(.link)
                    .accessibilityIdentifier("window.presets")
                }
            } content: {
                let (assignments, restoredTargets) = settings.hotkeyAssignmentSnapshot
                ForEach(Array(WindowAction.groups.enumerated()), id: \.offset) { index, group in
                    if index > 0 { TFDivider(inset: 0) }
                    ForEach(group) { action in
                        if action != group.first { TFDivider.form }
                        row(action, assignments: assignments, restored: restoredTargets.contains(.window(action)))
                    }
                }
            }
        }
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.55)
        .onAppear(perform: reload)
        .onDisappear(perform: stopRecording)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            stopRecording()
        }
        .onReceive(NotificationCenter.default.publisher(for: .hotkeySettingsDidChange)) { _ in reload() }
        .task(id: enabled) {
            guard enabled else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                refreshFailures()
            }
        }
    }

    private var options: some View {
        TFFormSection {
            TFFormRow(title: L("window.gap")) {
                Stepper(value: Binding(get: { gap }, set: { gap = $0; settings.windowManagementGap = $0 }),
                        in: 0...40, step: 2) {
                    Text(L("window.gap.value", gap)).monospacedDigit()
                }
                .fixedSize()
                .accessibilityLabel(L("window.gap"))
            }
            TFDivider(inset: 14)
            TFFormRow(title: L("window.repeat")) {
                TFPopUpButton(title: L("window.repeat"),
                              options: WindowShortcutRepeat.allCases.map { TFOption($0, $0.title) },
                              selection: Binding(get: { repeatMode }, set: {
                                  repeatMode = $0
                                  settings.windowShortcutRepeat = $0
                              }))
            }
        }
    }

    private func row(
        _ action: WindowAction, assignments: [HotkeyTarget: HotkeyBinding], restored: Bool
    ) -> some View {
        let saved = bindings[action]
        let target = HotkeyTarget.window(action)
        let owner = saved.flatMap {
            HotkeyConflictChecker.owner(of: $0, excluding: target, among: assignments)
        }
        let occupiedShortcuts = settings.occupiedSystemShortcuts?() ?? [:]
        let occupied = saved.map { occupiedShortcuts[target] == $0.signature } ?? false
        return HStack(spacing: 10) {
            WindowActionIcon(action: action)
                .foregroundStyle(StudioTheme.textSecondary)
            Text(action.title).font(.system(size: 13, weight: .medium))
            Spacer(minLength: 8)
            if let owner, let saved, restored {
                TFFieldMessage(text: L("features.hotkeys.notRestored", HotkeyFormat.display(saved),
                                       HotkeyConflictMessages.name(of: owner, in: settings)), tone: .warning)
            } else if occupied, restored {
                TFFieldMessage(text: L("hotkeys.conflict.occupied"), tone: .warning)
            } else if let message = message(for: action) {
                let tone: TFFieldMessage.Tone = recording == action && problem != nil ? .error : .warning
                TFFieldMessage(text: message, tone: tone)
                    .multilineTextAlignment(.trailing)
            }
            HotkeyRecordingButton(title: action.title, binding: restored && (owner != nil || occupied) ? nil : saved,
                                  isRecording: recording == action,
                                  help: L("window.recordHelp"), identifier: "window.binding." + action.rawValue) {
                toggleRecording(action)
            }
            .fixedSize(horizontal: true, vertical: false)
            HotkeyRowMenu(actions: menuActions(for: action), identifier: "window.menu." + action.rawValue)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 44)
    }

    private func menuActions(for action: WindowAction) -> [TFMenuAction] {
        [
            .action(L(recording == action ? "common.cancel" : "hotkeys.menu.record")) {
                toggleRecording(action)
            },
            .action(L("settings.shortcuts.unset"), isEnabled: bindings[action] != nil) {
                stopRecording()
                settings.setWindowHotkey(nil, for: action)
            }
        ]
    }

    private func message(for action: WindowAction) -> String? {
        if recording == action, let problem {
            switch problem {
            case .needsModifier: return L("window.needsModifier")
            case let .taken(owner): return L("window.usedBy", HotkeyConflictMessages.name(of: owner, in: settings))
            case .gesture: return HotkeyConflictMessages.describe(problem, in: settings)
            }
        }
        let warnings = Self.warningKeys(binding: bindings[action], occupied: failures.contains(action)).map { L($0) }
        return warnings.isEmpty ? nil : warnings.joined(separator: " · ")
    }

    static func warningKeys(binding: HotkeyBinding?, occupied: Bool) -> [String] {
        guard let binding else { return [] }
        var keys: [String] = []
        if HotkeyConflictChecker.isCommonSystemShortcut(binding) { keys.append("window.systemShortcut") }
        if occupied { keys.append("window.occupied") }
        return keys
    }

    private func toggleRecording(_ action: WindowAction) {
        if recording == action { stopRecording() } else { startRecording(action) }
    }

    private func startRecording(_ action: WindowAction) {
        recording = action
        problem = nil
        recorder.startChordRecording(onCancel: resetRecording, accept: { binding in
            if Self.isClearKey(binding) { return true }
            let result = HotkeyConflictChecker.check(binding, for: .window(action), among: settings.hotkeyAssignments)
            problem = result.problem
            return result.canSave
        }, onRecorded: { binding in
            resetRecording()
            settings.setWindowHotkey(Self.isClearKey(binding) ? nil : binding, for: action)
        })
    }

    private static func isClearKey(_ binding: HotkeyBinding) -> Bool {
        binding.modifierFlags == 0 && [kVK_Delete, kVK_ForwardDelete].contains(binding.keyCode)
    }

    private func stopRecording() {
        recorder.stop()
        resetRecording()
    }

    private func resetRecording() {
        recording = nil
        problem = nil
    }

    private func reload() {
        enabled = settings.windowManagementEnabled
        if !enabled, recording != nil { stopRecording() }
        gap = settings.windowManagementGap
        repeatMode = settings.windowShortcutRepeat
        bindings = settings.windowHotkeys
        refreshFailures()
    }

    private func refreshFailures() {
        let registeredFailures = FeatureProcess.enabled
            ? FeatureShortcutHost.shared.windowHotkeyFailures()
            : settings.windowHotkeyFailures?() ?? []
        failures = enabled ? registeredFailures.intersection(bindings.keys) : []
    }
}
