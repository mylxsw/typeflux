import SwiftUI

struct FeatureSettingsView: View {
    @EnvironmentObject private var model: FeatureSettingsModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let openDetails: (AppFeature) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: TFMetrics.sectionSpacing) {
            HStack(alignment: .firstTextBaseline) {
                Text(L("features.settings.subtitle")).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                TFButton(title: L("features.onboarding.preset.all"), size: .small, action: model.enableAll)
                    .disabled(AppFeature.allCases.allSatisfy(model.isEnabled))
            }
            if AppFeature.topLevel.allSatisfy({ !model.availability.isEnabled($0) }) {
                TFFormSection {
                    TFFormRow(title: L("features.settings.allOff"), valueText: L("features.settings.allOff.detail"),
                              icon: "switch.2") { EmptyView() }
                }
            }
            featureGroup("common", features: AppFeature.settingsGroups[0])
            featureGroup("capture", features: AppFeature.settingsGroups[1])
            featureGroup("more", features: AppFeature.settingsGroups[2])
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: model.availability)
    }

    private func featureGroup(_ key: String, features: [AppFeature]) -> some View {
        TFFormSection(title: L("features.settings.group.\(key)")) {
            ForEach(features, id: \.self) { feature in
                if feature != features.first { TFDivider.formWithIcon }
                row(feature)
                    .padding(.leading, feature == .fileIndex ? TFMetrics.iconTileSize + 12 : 0)
            }
        }
    }

    private func row(_ feature: AppFeature) -> some View {
        let active = model.isEnabled(feature)
        let locked = feature == .fileIndex && !model.availability.isEnabled(.launcher)
        let state = model.state(for: feature)
        let resources = feature.resourceLabels
        return TFFormRow(title: feature.title, valueText: active ? feature.detail : feature.disabledDetail,
                         icon: feature.symbol) {
            if state == .enabled {
                ForEach(resources, id: \.self) { resource in TFTag(text: resource) }
            }
            if locked {
                Text(L("features.settings.inherited")).font(.system(size: 11)).foregroundStyle(.secondary)
            } else {
                status(state, feature: feature)
            }
            TFSwitch(title: feature.title, isOn: Binding(
                get: { model.isEnabled(feature) },
                set: { model.setEnabled($0, for: feature) }
            ))
            .disabled(locked)
            .accessibilityIdentifier("features.switch.\(feature.rawValue)")
            if feature.hasSettingsPage {
                TFButton(title: L("features.settings.details", feature.title), systemImage: "chevron.right",
                         kind: .plain, size: .small, iconOnly: true) { openDetails(feature) }
            }
        }
    }

    @ViewBuilder
    private func status(_ state: FeatureSettingsModel.State, feature: AppFeature) -> some View {
        switch state {
        case .enabled:
            EmptyView()
        case .starting:
            ProgressView().controlSize(.small).accessibilityLabel(L("features.state.starting"))
            Text(L("features.state.starting")).font(.system(size: 11)).foregroundStyle(.secondary)
        case .failed:
            Text(L("features.state.failed")).font(.system(size: 11)).foregroundStyle(TFColors.danger)
            TFButton(title: L("features.retry"), size: .small) { model.retry(feature) }
        case .waiting, .stopping, .disabled:
            Text(state.label).font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }
}

struct FeatureDisabledBanner: View {
    @EnvironmentObject private var model: FeatureSettingsModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let feature: AppFeature

    var body: some View {
        let state = model.state(for: feature)
        Group {
            if state != .enabled {
                TFFormSection {
                    TFFormRow(title: state.label,
                              valueText: model.isEnabled(feature) ? feature.detail : feature.disabledDetail,
                              icon: feature.symbol) {
                        switch state {
                        case .starting:
                            ProgressView().controlSize(.small)
                        case .failed:
                            TFButton(title: L("features.retry"), size: .small) { model.retry(feature) }
                        case .waiting, .stopping, .disabled:
                            let target: AppFeature = feature == .fileIndex && !model.isEnabled(.launcher)
                                ? .launcher : feature
                            TFButton(title: L("features.enable"), size: .small) { model.setEnabled(true, for: target) }
                        case .enabled:
                            EmptyView()
                        }
                    }
                }
                .transition(reduceMotion ? .identity : .opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: state)
    }
}

extension FeatureSettingsModel.State {
    var label: String {
        switch self {
        case .enabled: ""
        case .starting: L("features.state.starting")
        case .failed: L("features.state.failed")
        case .stopping: L("features.state.stopping")
        case .disabled: L("features.state.disabled")
        case let .waiting(work): L("features.state.\(work.rawValue)")
        }
    }
}

extension AppFeature {
    var hasSettingsPage: Bool { self != .notes && self != .systemMonitor }
}

extension View {
    func featureControlsEnabled(_ enabled: Bool) -> some View {
        disabled(!enabled).opacity(enabled ? 1 : 0.58)
    }
}

extension StudioSection {
    var managedFeature: AppFeature? {
        if isVoiceInput { return .voice }
        switch self {
        case .agent: return .chat
        case .launcher: return .launcher
        case .ring: return .ring
        default: return nil
        }
    }
}

extension LauncherSettingsPane {
    var managedFeature: AppFeature {
        switch self {
        case .translation: .translation
        case .clipboard: .clipboard
        case .capture: .screenshot
        case .window: .windowManagement
        case .basics, .search, .keywords, .workflows: .launcher
        }
    }
}
