import SwiftUI

/// Shared by service settings and both translation result surfaces.
@MainActor
struct AskTranslationServiceIcon: View {
    let service: AskTranslationService
    let defaults: UserDefaults
    @AppStorage(AskLauncherFeatureIcons.preferenceKey) private var style: AskLauncherFeatureIcons.Style = .sculpted

    var body: some View {
        Group {
            switch service.kind {
            case .device: artwork("translate", fallback: "laptopcomputer")
            case let .ai(reference):
                ModelProviderIcon(provider: provider(for: reference), size: 21)
            case let .provider(provider): badge(provider)
            }
        }
        .frame(width: 21, height: 21)
        .accessibilityHidden(true)
    }

    /// Resolve identity without loading credentials or relying on the localized result title.
    private func provider(for reference: String) -> StudioModelProviderID {
        let model = reference.isEmpty ? defaults.string(forKey: "llm.profile.reference") ?? "" : reference
        if model.hasPrefix("cloud:") {
            return .typefluxCloud
        }
        if !model.isEmpty {
            return ModelRegistry.read(defaults)?.resolve(model)?.0.studioProviderID ?? .customLLM
        }
        if defaults.string(forKey: "llm.provider") == LLMProvider.ollama.rawValue {
            return .ollama
        }
        return (defaults.string(forKey: "llm.remote.provider").flatMap(LLMRemoteProvider.init(rawValue:))
            ?? LLMRemoteProvider.defaultProvider).studioProviderID
    }

    @ViewBuilder
    private func artwork(_ name: String, fallback: String) -> some View {
        if let image = AskLauncherFeatureIcons.image(for: name, style: style) {
            Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
        } else {
            Image(systemName: fallback)
        }
    }

    private static let volcano = Bundle.appResources.url(forResource: "volcengine-color", withExtension: "png")
        .flatMap(NSImage.init(contentsOf:))

    @ViewBuilder
    private func badge(_ provider: AskTranslationProvider) -> some View {
        switch provider {
        case .google: ModelProviderIcon(provider: .googleCloud, size: 23)
        case .baidu: artwork("web-baidu", fallback: "pawprint.fill")
        case .volcengine:
            if let image = Self.volcano {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFit().padding(1)
            } else {
                Image(systemName: "flame.fill").foregroundStyle(.blue)
            }
        case .microsoft:
            VStack(spacing: 1) {
                HStack(spacing: 1) { Color(red: 0.95, green: 0.31, blue: 0.13); Color(red: 0.5, green: 0.73, blue: 0) }
                HStack(spacing: 1) { Color(red: 0, green: 0.64, blue: 0.94); Color(red: 1, green: 0.73, blue: 0) }
            }.frame(width: 17, height: 17)
        case .deepl:
            Image(systemName: "point.3.connected.trianglepath.dotted")
                .font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                .frame(width: 19, height: 19)
                .background(Color(red: 0.06, green: 0.21, blue: 0.33).gradient, in: RoundedRectangle(cornerRadius: 6))
        case .youdao:
            Image(systemName: "book.fill")
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 19, height: 19).background(.red.gradient, in: RoundedRectangle(cornerRadius: 6))
        case .tencent:
            Image(systemName: "cloud.fill")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.linearGradient(
                    colors: [.cyan, .blue],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ))
        }
    }
}
