import SwiftUI

@MainActor
struct FeatureProcessDiagnosticsView: View {
    let settingsStore: SettingsStore
    @State private var samples: [FeatureProcessDiagnostic] = []
    @State private var availability = FeatureAvailability()

    private static let processes: [AppFeature] = [.voice, .screenshot, .chat, .fileIndex]

    var body: some View {
        TFFormSection(title: L("features.diagnostics.title"), footnote: L("features.diagnostics.footnote")) {
            ForEach(Self.processes, id: \.self) { feature in
                if feature != Self.processes.first { TFDivider.form }
                let sample = samples.first { $0.role == feature.separateProcess }
                TFFormRow(title: feature.title, icon: feature.symbol) {
                    if let state = sample?.state {
                        Label {
                            Text(L("features.diagnostics.state." + state.rawValue))
                        } icon: {
                            Circle().fill(tint(for: state)).frame(width: 6, height: 6)
                        }
                        .font(.callout)
                        .foregroundStyle(TFColors.textSecondary)
                    }
                    Text(sample?.resource?.footprintBytes.map {
                        String(format: "%.1f MiB", Double($0) / 1_048_576)
                    } ?? "—")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(TFColors.textSecondary)
                    .frame(minWidth: 72, alignment: .trailing)
                }
            }
            TFDivider.form
            TFFormRow(title: L("features.diagnostics.host"), valueText: hostDetails, icon: "server.rack") {
                EmptyView()
            }
        }
        .task {
            while !Task.isCancelled {
                availability = settingsStore.featureAvailability
                let next = await FeatureProcess.supervisor?.featureDiagnostics() ?? []
                guard !Task.isCancelled else { return }
                samples = next
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .featureAvailabilityDidChange)) { _ in
            availability = settingsStore.featureAvailability
        }
        .accessibilityIdentifier("settings.featureProcessDiagnostics")
    }

    private var hostDetails: String {
        let disabled = AppFeature.topLevel.filter { $0.separateProcess == nil && !availability.isEnabled($0) }
        guard !disabled.isEmpty else { return L("features.diagnostics.hostDetail") }
        let names = disabled.map(\.title)
        let formatter = ListFormatter()
        formatter.locale = AppLocalization.shared.locale
        return L("features.diagnostics.hostDisabled", formatter.string(from: names) ?? names.joined(separator: ", "))
    }

    private func tint(for state: FeatureProcessState) -> Color {
        switch state {
        case .running: TFColors.success
        case .failed, .starting, .retiring: TFColors.warning
        default: TFColors.textSecondary
        }
    }
}
