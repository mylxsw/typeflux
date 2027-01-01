import SwiftUI

struct OnboardingFeaturesPage: View {
    @ObservedObject var viewModel: OnboardingViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let columns = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            OnboardingEditorialHeader(
                eyebrow: L("settings.features"), title: L("features.onboarding.title"),
                subtitle: L("features.onboarding.subtitle"),
                pill: OnboardingStep.features.pill(in: viewModel.visibleSteps)
            )
            HStack {
                preset("all", features: Set(AppFeature.topLevel))
                preset("voice", features: [.voice])
                preset("launcher", features: [.launcher])
                Spacer()
                Text(L("features.onboarding.count", viewModel.selectedFeatures.count, AppFeature.topLevel.count))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            ScrollView {
                LazyVGrid(columns: columns, spacing: 8) {
                    ForEach(AppFeature.topLevel, id: \.self, content: card)
                }
                .padding(1)
            }
        }
        .padding(.horizontal, 34).padding(.top, 6)
    }

    private func preset(_ key: String, features: Set<AppFeature>) -> some View {
        let isSelected = viewModel.selectedFeatures == features
        return TFButton(title: L("features.onboarding.preset.\(key)"),
                        kind: isSelected ? .secondary : .plain, size: .small) {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                viewModel.selectedFeatures = features
            }
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("onboarding.features.preset.\(key)")
    }

    private func card(_ feature: AppFeature) -> some View {
        let selected = viewModel.selectedFeatures.contains(feature)
        let resources = feature.resourceLabels
        let footprint = resources.isEmpty ? L("features.resources.none") : resources.joined(separator: " · ")
        return Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                if selected {
                    viewModel.selectedFeatures.remove(feature)
                } else {
                    viewModel.selectedFeatures.insert(feature)
                }
            }
        } label: {
            HStack(spacing: 10) {
                TFIconTile(systemImage: feature.symbol, style: .neutral)
                VStack(alignment: .leading, spacing: 3) {
                    Text(feature.title).font(.system(size: 13, weight: .semibold))
                    Text(feature.detail).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(footprint)
                    .font(.system(size: 10)).foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 120, alignment: .trailing)
                OnboardingSelectionIndicator(selected: selected)
            }
            .lineLimit(2)
            .padding(.horizontal, 12)
            .frame(minHeight: 54)
            .contentShape(Rectangle())
            .modifier(OnboardingSelectionSurface(selected: selected))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("onboarding.features.\(feature.rawValue)")
    }
}
