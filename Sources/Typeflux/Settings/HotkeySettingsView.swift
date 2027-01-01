import AppKit
import SwiftUI

/// Settings → Shortcuts: compact, aligned tables for global and keyword shortcuts.
struct HotkeySettingsView: View {
    @ObservedObject var viewModel: StudioViewModel
    @StateObject private var model: HotkeySettingsModel
    @StateObject private var recorder = HotkeyRecorder()
    @State private var recordingTarget: HotkeyTarget?
    @State private var editing: KeywordHotkeyDraftItem?
    @State private var showDisabled = false
    @ObservedObject private var features: FeatureSettingsModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var occupiedBindings: [HotkeyTarget: String] = [:]
    var compact = false

    init(viewModel: StudioViewModel, settingsStore: SettingsStore,
         features: FeatureSettingsModel? = nil, compact: Bool = false) {
        self.compact = compact
        self.viewModel = viewModel
        self.features = features ?? FeatureSettingsModel(settings: settingsStore)
        _model = StateObject(wrappedValue: HotkeySettingsModel(settingsStore: settingsStore, workflows: .shared))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: TFMetrics.sectionSpacing) {
            if features.isEnabled(.windowManagement) {
                TFFormSection {
                    TFFormRow(title: L("window.title"), icon: "macwindow") {
                        Button(L("window.shortcuts.link")) { viewModel.navigate(toLauncherPane: .window) }
                            .buttonStyle(.link)
                            .accessibilityIdentifier("window.shortcuts.link")
                    }
                }
            }
            let (assignments, restoredTargets) = model.settingsStore.hotkeyAssignmentSnapshot
            ForEach(HotkeyGroup.allCases) { group in
                let rows = model.activeRows.filter { $0.group == group }
                if !rows.isEmpty || (group == .keywords && features.isEnabled(.launcher)) {
                    TFFormSection(title: group.title, count: rows.count) {
                        if group == .keywords, !model.options.isEmpty {
                            TFButton(title: L("hotkeys.keyword.add"), systemImage: "plus") { add(nil) }
                                .accessibilityIdentifier("hotkeys.keyword.add")
                        }
                    } content: {
                        if rows.isEmpty {
                            keywordEmptyState
                        }
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                            if index > 0 { TFDivider(inset: group == .keywords ? TFListGroupInset.form : 40) }
                            rowView(row, assignments: assignments, restored: restoredTargets.contains(row.target))
                        }
                    }
                }
            }
            if !model.disabledRows.isEmpty {
                disabledSection(assignments: assignments)
            }
        }
        .onAppear {
            model.reload()
            refreshOccupiedBindings()
        }
        .onReceive(NotificationCenter.default.publisher(for: .occupiedSystemShortcutsDidChange)) { _ in
            refreshOccupiedBindings()
        }
        .onChange(of: model.activeRows.map(\.target)) { targets in
            if let recordingTarget, !targets.contains(recordingTarget) { stopRecording() }
            if let id = editing?.draft.hotkey.id,
               model.keywordHotkey(id) != nil, !targets.contains(.keyword(id)) {
                editing = nil
            }
            if !features.isEnabled(.launcher) { editing = nil }
        }
        .onDisappear(perform: stopRecording)
        .sheet(item: $editing) { item in
            KeywordHotkeyEditorSheet(model: model, draft: item.draft) { editing = nil }
        }
    }

    // MARK: - Tables

    private var keyColumnWidth: CGFloat {
        compact ? 180 : 210
    }

    private let enabledColumnWidth: CGFloat = 44

    // MARK: - Rows

    private func rowView(
        _ row: HotkeyRow, assignments: [HotkeyTarget: HotkeyBinding], restored: Bool
    ) -> some View {
        let isOccupied = row.binding.map { occupiedBindings[row.target] == $0.signature } ?? false
        let owner = model.conflictingOwner(of: row, among: assignments)
        let blockedRestoration = row.binding != nil && (owner != nil || isOccupied && restored)
        var presented = row
        if blockedRestoration { presented.binding = nil }
        let warningKey = row.target == .action(.ring) ? "hotkeys.conflict.occupied.ring" : "hotkeys.conflict.occupied"
        let warning: String? = if let owner, let saved = row.binding {
            L("features.hotkeys.notRestored", HotkeyFormat.display(saved),
              HotkeyConflictMessages.name(of: owner, in: model.settingsStore))
        } else { isOccupied ? L(warningKey) : nil }
        return HStack(spacing: 10) {
            HotkeySettingsName(row: presented, warning: warning, edit: edit)
                .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 3) {
                HotkeyRecordingButton(title: row.title, binding: presented.binding,
                                      isRecording: recordingTarget == row.target,
                                      help: recordingHelp(for: row), isOccupied: isOccupied && !blockedRestoration,
                                      identifier: "hotkeys.binding." + identifier(row.target)) {
                    toggleRecording(row)
                }
                if blockedRestoration, recordingTarget != row.target {
                    HotkeyRestoreAlternative(record: { startRecording(row) },
                                             suggest: { alternative(for: row) },
                                             apply: { apply($0, to: row.target) })
                        .id(row.binding?.signature)
                }
            }
            .frame(width: keyColumnWidth)
            Group {
                if case let .keyword(id) = row.target {
                    TFSwitch(title: L("ask.settings.keywords.enabled") + " " + row.title, isOn: Binding(
                        get: { model.keywordHotkey(id)?.enabled ?? false },
                        set: { model.setEnabled($0, forKeywordHotkey: id) }
                    ))
                    .accessibilityLabel(L("ask.settings.keywords.enabled") + " " + row.title)
                    .help(L("ask.settings.keywords.enabled"))
                    .accessibilityIdentifier("hotkeys.enabled." + id.uuidString)
                } else {
                    Color.clear.frame(height: 1)
                }
            }
            .frame(width: enabledColumnWidth)
            HotkeyRowMenu(actions: menuActions(for: row))
        }
        .padding(.horizontal, 14).frame(minHeight: 44)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("hotkeys.row." + identifier(row.target))
    }

    private func refreshOccupiedBindings() {
        occupiedBindings = FeatureProcess.enabled
            ? FeatureShortcutHost.shared.occupiedSystemShortcuts
            : model.settingsStore.occupiedSystemShortcuts?() ?? [:]
    }

    private func recordingHelp(for row: HotkeyRow) -> String {
        guard recordingTarget == row.target else { return L("hotkeys.recordHelp") }
        return L(row.group == .keywords ? "hotkeys.recording.hint" : "settings.shortcuts.recordingGeneric")
    }

    private func identifier(_ target: HotkeyTarget) -> String {
        switch target {
        case let .builtIn(value): "builtIn." + value.rawValue
        case let .action(value): "action." + value.rawValue
        case let .keyword(id): "keyword." + id.uuidString
        case let .window(action): action.id
        }
    }

    private func menuActions(for row: HotkeyRow) -> [TFMenuAction] {
        var actions: [TFMenuAction] = [.action(L("hotkeys.menu.record")) { startRecording(row) }]
        if case let .keyword(id) = row.target {
            actions += [
                .action(L("hotkeys.menu.edit")) { edit(id) },
                .action(L("hotkeys.menu.duplicate")) {
                    stopRecording()
                    if let copy = model.duplicate(id) {
                        model.save(copy)
                        editing = KeywordHotkeyDraftItem(draft: KeywordHotkeyDraft(editing: copy))
                    }
                },
                .separator
            ]
        }
        if let defaultBinding = row.defaultBinding {
            actions.append(.action(L("hotkeys.menu.reset"), isEnabled: !row.isDefault) {
                apply(defaultBinding, to: row.target)
            })
        }
        actions.append(.action(L("settings.shortcuts.unset"), isEnabled: row.binding != nil) { unset(row.target) })
        if case let .keyword(id) = row.target {
            actions.append(.action(L("hotkeys.keyword.delete"), destructive: true) { model.delete(id) })
        }
        return actions
    }

    private var keywordEmptyState: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 8)], spacing: 8) {
            ForEach(HotkeySettingsPresentation.templates(in: model.options)) { option in
                Button { add(option) } label: {
                    HStack(spacing: 8) {
                        KeywordHotkeyBadge(keyword: option.keyword.keyword)
                        Text(option.name).lineLimit(1).layoutPriority(1)
                        Spacer(minLength: 0)
                        Image(systemName: "plus").foregroundStyle(TFColors.textSecondary)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(TFButtonStyle(kind: .secondary))
                .help(L("hotkeys.recordAccessibility", option.name))
                .accessibilityLabel(L("hotkeys.recordAccessibility", option.name))
                .accessibilityIdentifier("hotkeys.keyword.template." + option.keyword.keyword)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 14)
    }

    // MARK: - Actions

    private func edit(_ id: UUID) {
        guard model.canEdit(.keyword(id)), let hotkey = model.keywordHotkey(id) else { return }
        stopRecording()
        editing = KeywordHotkeyDraftItem(draft: KeywordHotkeyDraft(editing: hotkey))
    }

    private func add(_ option: KeywordHotkeyOption?) {
        stopRecording()
        editing = KeywordHotkeyDraftItem(draft: KeywordHotkeyDraft(adding: option))
    }

    private func toggleRecording(_ row: HotkeyRow) {
        if recordingTarget == row.target {
            stopRecording()
        } else {
            startRecording(row)
        }
    }

    private func startRecording(_ row: HotkeyRow) {
        guard model.canEdit(row.target) else { return }
        recordingTarget = row.target
        let supportsAuxiliary = row.target == .builtIn(.auxiliary) || row.target == .action(.ring)
        let doubleTap = HotkeyConflictChecker.modifierDoubleTapTargets.contains(row.target)
        recorder.start(supportsAuxiliaryBindings: supportsAuxiliary, allowsModifierDoubleTap: doubleTap) { binding in
            recordingTarget = nil
            apply(binding, to: row.target)
        }
    }

    private func stopRecording() {
        recorder.stop()
        recordingTarget = nil
    }

    private func apply(_ binding: HotkeyBinding, to target: HotkeyTarget) {
        guard model.canEdit(target) else { return }
        switch target {
        case let .builtIn(builtIn):
            applyBuiltIn(binding, to: builtIn)
        case let .action(action):
            report(model.setHotkey(binding, for: action), binding: binding)
        case let .window(action):
            model.settingsStore.setWindowHotkey(binding, for: action)
        case let .keyword(id):
            report(model.setBinding(binding, forKeywordHotkey: id), binding: binding)
        }
    }

    private func applyBuiltIn(_ binding: HotkeyBinding, to target: BuiltInHotkey) {
        switch target {
        case .activation: viewModel.setActivationHotkey(binding)
        case .auxiliary: viewModel.setAuxiliaryHotkey(binding)
        case .persona: viewModel.setPersonaHotkey(binding)
        case .ask: viewModel.setAskHotkey(binding)
        case .history: viewModel.setHistoryHotkey(binding)
        case .screenshot: viewModel.setScreenshotHotkey(binding)
        }
    }

    private func report(_ problem: String?, binding: HotkeyBinding) {
        if let problem {
            viewModel.showToast(problem)
        } else if HotkeyConflictChecker.isCommonSystemShortcut(binding) {
            viewModel.showToast(L("hotkeys.conflict.system"))
        } else {
            viewModel.showToast(L("hotkeys.updated", HotkeyFormat.display(binding)))
        }
    }

    private func unset(_ target: HotkeyTarget) {
        switch target {
        case let .builtIn(builtIn):
            switch builtIn {
            case .activation: viewModel.unsetActivationHotkey()
            case .auxiliary: viewModel.unsetAuxiliaryHotkey()
            case .persona: viewModel.unsetPersonaHotkey()
            case .ask: viewModel.unsetAskHotkey()
            case .history: viewModel.unsetHistoryHotkey()
            case .screenshot: viewModel.unsetScreenshotHotkey()
            }
        case let .action(action):
            model.unsetHotkey(for: action)
        case let .window(action):
            model.settingsStore.setWindowHotkey(nil, for: action)
        case let .keyword(id):
            model.unsetBinding(forKeywordHotkey: id)
        }
    }
}

extension HotkeySettingsView {
    private func disabledSection(assignments: [HotkeyTarget: HotkeyBinding]) -> some View {
        TFFormSection {
            DisclosureGroup(isExpanded: $showDisabled.animation(reduceMotion ? nil : .easeInOut(duration: 0.24))) {
                ForEach(AppFeature.allCases.filter { model.disabledRows[$0] != nil }, id: \.self) { feature in
                    let rows = model.disabledRows[feature, default: []]
                    let bindings = rows.compactMap(\.binding)
                    TFDivider.form
                    TFFormRow(title: feature.title,
                              valueText: disabledShortcutDetail(rows, assignments: assignments), icon: feature.symbol) {
                        ForEach(Array(bindings.prefix(compact ? 1 : 3).enumerated()), id: \.offset) { index, binding in
                            if index > 0 { Divider().frame(height: 16).accessibilityHidden(true) }
                            HotkeyKeysView(binding: binding).opacity(0.55)
                        }
                        TFButton(title: L("features.enable"), size: .small) { features.setEnabled(true, for: feature) }
                    }
                    .accessibilityIdentifier("hotkeys.disabled." + feature.rawValue)
                }
                .transition(reduceMotion ? .identity : .opacity)
            } label: {
                Text(L("features.hotkeys.disabled", model.disabledRows.count))
                    .font(.system(size: 13, weight: .semibold))
                    .accessibilityIdentifier("hotkeys.disabled")
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
        }
    }

    private func disabledShortcutDetail(_ rows: [HotkeyRow], assignments: [HotkeyTarget: HotkeyBinding]) -> String {
        for row in rows {
            if let binding = row.binding,
               let owner = HotkeyConflictChecker.owner(of: binding, excluding: row.target, among: assignments) {
                return L("features.hotkeys.used", HotkeyFormat.display(binding),
                         HotkeyConflictMessages.name(of: owner, in: model.settingsStore))
            }
        }
        let count = rows.compactMap(\.binding).count
        return count == 0 ? L("settings.shortcuts.none") : L("features.hotkeys.released", count)
    }

    private func alternative(for row: HotkeyRow) -> HotkeyBinding? {
        guard let binding = row.binding else { return nil }
        let assignments = model.settingsStore.hotkeyAssignments
        let symbols = SystemSymbolicHotkeys.current
        let modifiers: [NSEvent.ModifierFlags] = [
            [.option, .command], [.control, .option], [.control, .shift], [.option, .shift, .command]
        ]
        return modifiers.map { HotkeyBinding(keyCode: binding.keyCode, modifierFlags: $0.rawValue) }
            .first { candidate in
                candidate.signature != binding.signature && !symbols.contains(candidate)
                    && HotkeyConflictChecker.check(candidate, for: row.target, among: assignments).canSave
                    && SystemHotkeyPool.probeAvailability(of: candidate) == .available
            }
    }
}

private struct HotkeyRestoreAlternative: View {
    let record: () -> Void
    let suggest: () -> HotkeyBinding?
    let apply: (HotkeyBinding) -> Void
    @State private var suggestion: HotkeyBinding?

    var body: some View {
        Button(suggestion.map { L("features.hotkeys.useAlternative", HotkeyFormat.display($0)) }
            ?? L("features.hotkeys.alternative")) {
            if let suggestion, suggest()?.signature == suggestion.signature {
                apply(suggestion)
            } else {
                record()
            }
        }
        .buttonStyle(.link)
        .font(.system(size: 11))
        .onAppear { suggestion = suggest() }
    }
}

/// A keyword shortcut sheet to present: a fresh id each time, so reopening shows saved values.
struct KeywordHotkeyDraftItem: Identifiable {
    let id = UUID()
    var draft: KeywordHotkeyDraft
}

/// The keys of a shortcut as keycaps, "Not set", or a recording prompt.
struct HotkeyKeysView: View {
    let binding: HotkeyBinding?
    var isRecording = false
    var isOccupied = false

    var body: some View {
        HStack(spacing: 4) {
            if isRecording {
                TFKeyCap(text: L("hotkeys.recording"), style: .key, highlighted: true)
            } else if let binding {
                ForEach(Array(HotkeyFormat.components(binding).enumerated()), id: \.offset) { _, key in
                    TFKeyCap(text: key, style: .key, tint: isOccupied ? TFColors.danger : nil)
                }
                if let count = HotkeyFormat.pressCount(binding) {
                    Text("×\(count)").font(.system(size: 11.5, weight: .bold))
                        .foregroundStyle(TFColors.textSecondary)
                }
            } else {
                TFKeyCap(text: L("settings.shortcuts.none"), style: .key).opacity(0.55)
            }
        }
    }
}
