import SwiftUI

/// Shared by service settings and both translation result surfaces.
@MainActor
struct AskTranslationServiceIcon: View {
    let service: AskTranslationService
    let defaults: UserDefaults
    @AppStorage(AskLauncherFeatureIcons.preferenceKey) private var style: AskLauncherFeatureIcons.Style = .sculpted

    private static let side: CGFloat = 20
    private let shape = RoundedRectangle(cornerRadius: side * 0.28, style: .continuous)

    var body: some View {
        // A single opaque surface defines the silhouette, even for transparent provider artwork.
        Color.white
            .frame(width: Self.side, height: Self.side)
            .overlay { content }
            .compositingGroup()
            .clipShape(shape)
            .overlay { shape.strokeBorder(.black.opacity(0.14), lineWidth: 0.5) }
            .frame(width: 21, height: 21)
            .accessibilityHidden(true)
    }

    @ViewBuilder private var content: some View {
        switch service.kind {
        case .device: artwork("translate", fallback: "laptopcomputer")
        case let .ai(reference):
            let provider = provider(for: reference)
            if provider.usesTypefluxBranding {
                TypefluxLogoBadge(size: Self.side, symbolSize: 11, backgroundShape: .roundedMark)
            } else {
                // Monochrome model assets need dark ink on the white tile in either appearance.
                ModelProviderIcon(provider: provider, size: 21).environment(\.colorScheme, .light)
            }
        case let .provider(provider): badge(provider)
        }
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

    private func artwork(_ name: String, fallback: String) -> some View {
        Color.blue.overlay {
            if let image = AskLauncherFeatureIcons.image(for: name, style: style) {
                // Launcher tiles include a transparent margin and shadow outside the artwork.
                Image(nsImage: image).resizable().interpolation(.high).scaledToFit().scaleEffect(1.34)
            } else {
                Image(systemName: fallback).font(.system(size: 12)).foregroundStyle(.white)
            }
        }
    }

    private static let volcano = Bundle.appResources.url(forResource: "volcengine-color", withExtension: "png")
        .flatMap(NSImage.init(contentsOf:))

    @ViewBuilder
    private func badge(_ provider: AskTranslationProvider) -> some View {
        switch provider {
        case .google: ModelProviderIcon(provider: .googleCloud, size: 20)
        case .baidu: artwork("web-baidu", fallback: "pawprint.fill")
        case .volcengine:
            if let image = Self.volcano {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFit().padding(2)
            } else {
                Image(systemName: "flame.fill").foregroundStyle(.blue)
            }
        case .microsoft:
            VStack(spacing: 1) {
                HStack(spacing: 1) { Color(red: 0.95, green: 0.31, blue: 0.13); Color(red: 0.5, green: 0.73, blue: 0) }
                HStack(spacing: 1) { Color(red: 0, green: 0.64, blue: 0.94); Color(red: 1, green: 0.73, blue: 0) }
            }.frame(width: 13, height: 13)
        case .deepl:
            glyph("point.3.connected.trianglepath.dotted", width: 13,
                  color: Color(red: 0.06, green: 0.21, blue: 0.33))
        case .youdao:
            glyph("book.fill", width: 13, color: .red)
        case .tencent:
            glyph("cloud.fill", width: 15, color: .blue)
        }
    }

    private func glyph(_ symbol: String, width: CGFloat, color: Color) -> some View {
        Rectangle().fill(color.gradient).overlay {
            Image(systemName: symbol).resizable().scaledToFit()
                .frame(width: width, height: 14).foregroundStyle(.white)
        }
    }
}
