import SwiftUI

struct FeatureSettingsView: View {
    @EnvironmentObject private var model: FeatureSettingsModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let openDetails: (AppFeature) -> Void

    private let rowHeight: CGFloat = 48
    private let rowInset: CGFloat = 16
    private let iconSize: CGFloat = 18
    private let labelSpacing: CGFloat = 14

    var body: some View {
        VStack(spacing: 14) {
            ForEach(AppFeature.settingsGroups.indices, id: \.self) { index in
                TFCard {
                    let features = AppFeature.settingsGroups[index]
                    ForEach(features, id: \.self) { feature in
                        if feature != features.first && feature != .fileIndex {
                            TFDivider(inset: rowInset + iconSize + labelSpacing)
                        }
                        row(feature)
                    }
                }
            }
        }
    }

    private func row(_ feature: AppFeature) -> some View {
        let locked = feature == .fileIndex && !model.isEnabled(.launcher)
        let state = model.state(for: feature)
        let dimmed = state == .disabled || state == .stopping
        return HStack(spacing: 0) {
            HStack(spacing: labelSpacing) {
                Image(systemName: feature.symbol)
                    .font(.system(size: iconSize))
                    .frame(width: iconSize)
                    .accessibilityHidden(true)
                Text(feature.title)
                    .font(.system(size: 13, weight: .medium))
                    .accessibilityHidden(feature.hasSettingsPage)
            }
            .foregroundStyle(dimmed ? TFColors.textTertiary : TFColors.textPrimary)
            .padding(.leading, rowInset + (feature == .fileIndex ? 32 : 0))
            .allowsHitTesting(false)

            Spacer(minLength: 8)
            status(state, feature: feature)
                .transition(.opacity)
            featureSwitch(feature, locked: locked)
            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(locked ? TFColors.textTertiary : TFColors.textSecondary)
                .opacity(feature.hasSettingsPage ? 1 : 0)
                .frame(width: 16)
                .padding(.trailing, 12)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .frame(minHeight: rowHeight)
        .background {
            if feature.hasSettingsPage {
                Button { openDetails(feature) } label: {
                    Color.clear.contentShape(Rectangle())
                }
                .buttonStyle(TFRowHoverStyle())
                .accessibilityLabel(L("features.settings.details", feature.title))
                .accessibilitySortPriority(1)
            }
        }
        .accessibilityElement(children: .contain)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: state)
    }

    private func featureSwitch(_ feature: AppFeature, locked: Bool) -> some View {
        TFSwitch(title: feature.title, isOn: Binding(
            get: { model.isEnabled(feature) },
            set: { model.setEnabled($0, for: feature) }
        ))
        .disabled(locked)
        .accessibilityIdentifier("features.switch.\(feature.rawValue)")
        .frame(width: 44, height: rowHeight)
        .background {
            // Keep the space around the native switch inside its hit target.
            Color.clear.contentShape(Rectangle())
                .onTapGesture {
                    if !locked { model.setEnabled(!model.isEnabled(feature), for: feature) }
                }
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func status(_ state: FeatureSettingsModel.State, feature: AppFeature) -> some View {
        switch state {
        case .starting, .stopping:
            ProgressView().controlSize(.small)
                .accessibilityLabel(state.label)
                .allowsHitTesting(false)
        case .failed:
            HStack(spacing: 6) {
                Text(state.label).font(.system(size: 11)).foregroundStyle(TFColors.danger)
                    .allowsHitTesting(false)
                TFButton(title: L("features.retry"), size: .small) { model.retry(feature) }
            }
        case .waiting:
            Text(state.label).font(.system(size: 11)).foregroundStyle(TFColors.textSecondary)
                .allowsHitTesting(false)
        case .enabled, .disabled:
            EmptyView()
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
