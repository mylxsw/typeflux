import SwiftUI

struct OnboardingRoutePage: View {
    static let artHeight: CGFloat = 138
    @ObservedObject var viewModel: OnboardingViewModel
    @ObservedObject var model: OnboardingRouteModel
    @Environment(\.colorScheme) private var colorScheme
    private func text(_ key: String) -> String {
        OnboardingStrings.text(key, table: "OnboardingRoute")
    }

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            OnboardingEditorialHeader(eyebrow: text("eyebrow"), title: text("title"),
                                      subtitle: text("subtitle"),
                                      pill: OnboardingStep.route.pill(in: viewModel.visibleSteps), centered: true)
                .padding(.bottom, 24)
            // Two model routes lead; the tools route sits one visual tier below as a full-width row.
            VStack(spacing: 14) {
                HStack(spacing: 18) {
                    card(.cloud, title: "Typeflux Cloud", detail: text("cloudDetail")) { cloudArt }
                    card(.custom, title: text("customTitle"), detail: text("customDetail")) { ownArt }
                }
                toolsRow
            }.frame(maxWidth: 800)
            Spacer(minLength: 0)
        }.padding(.horizontal, 34)
    }

    private func card(_ route: OnboardingViewModel.ServiceRoute, title: String, detail: String,
                      @ViewBuilder art: () -> some View) -> some View {
        let selected = viewModel.serviceRoute == route
        return Button { select(route) } label: {
            VStack(spacing: 0) {
                art().frame(height: Self.artHeight).clipShape(RoundedRectangle(cornerRadius: 13))
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 8) {
                            Text(title).font(.system(size: 16, weight: .bold))
                            if route == .cloud {
                                Text(text("recommended").uppercased()).font(.system(size: 9, weight: .bold))
                                    .tracking(0.8)
                                    .foregroundStyle(Color.accentColor).padding(.horizontal, 8).padding(.vertical, 5)
                                    .background(Color.accentColor.opacity(0.1), in: Capsule())
                            }
                        }
                        Text(detail).font(.system(size: 12.5)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    OnboardingSelectionIndicator(selected: selected).padding(.top, 2)
                }.padding(.horizontal, 8).padding(.top, 16).padding(.bottom, 8)
            }
            .padding(10)
            .modifier(OnboardingSelectionSurface(selected: selected))
        }
        .buttonStyle(.plain)
        .simultaneousGesture(TapGesture(count: 2).onEnded { select(route, continueImmediately: true) })
        .accessibilityElement(children: .ignore).accessibilityLabel(title)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { select(route) }
    }

    private var toolsRow: some View {
        let selected = viewModel.serviceRoute == .launcherOnly
        let title = text("toolsTitle")
        return Button { select(.launcherOnly) } label: {
            HStack(spacing: 14) {
                HStack(spacing: -8) {
                    ForEach(["magnifyingglass", "circle.circle", "crop"], id: \.self) { symbol in
                        Image(systemName: symbol).font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(colorScheme == .dark ? color(0x7EE2B0) : color(0x1E7A55))
                            .frame(width: 32, height: 32)
                            .background(toolTileFill, in: RoundedRectangle(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10)
                                .stroke(colorScheme == .dark ? color(0x1B1B20) : .white, lineWidth: 2))
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(title).font(.system(size: 14, weight: .bold))
                        Text(text("noSignIn")).font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(colorScheme == .dark ? color(0x4ADE80) : color(0x1E9E44))
                            .padding(.horizontal, 7).padding(.vertical, 4)
                            .background(Color.green.opacity(colorScheme == .dark ? 0.18 : 0.13), in: Capsule())
                    }
                    Text(text("toolsDetail")).font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                OnboardingSelectionIndicator(selected: selected)
            }
            .padding(.leading, 12).padding(.trailing, 18).padding(.vertical, 12)
            .modifier(OnboardingSelectionSurface(selected: selected))
        }
        .buttonStyle(.plain)
        .simultaneousGesture(TapGesture(count: 2).onEnded { select(.launcherOnly, continueImmediately: true) })
        .accessibilityElement(children: .ignore).accessibilityLabel(title)
        .accessibilityValue(text("noSignIn"))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { select(.launcherOnly) }
        .accessibilityIdentifier("onboarding.route.tools")
    }

    private var toolTileFill: LinearGradient {
        let colors: [UInt32] = colorScheme == .dark ? [0x1E4A3B, 0x183A2E] : [0xDFF5EA, 0xCBEBDC]
        return LinearGradient(colors: colors.map(color), startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    private func select(_ route: OnboardingViewModel.ServiceRoute, continueImmediately: Bool = false) {
        guard viewModel.currentStep == .route else { return }
        viewModel.chooseRoute(route)
        if continueImmediately {
            viewModel.advance()
        }
    }

    private var cloudArt: some View {
        ZStack {
            artBackground(cloud: true)
            ForEach([118.0, 186.0], id: \.self) { size in
                Circle().stroke(colorScheme == .dark ? .white.opacity(0.12) : color(0x503CA0).opacity(0.14))
                    .frame(width: size, height: size)
            }
            Image(nsImage: HelpAppIcon.image).resizable().frame(width: 58, height: 58)
                .shadow(color: Color.accentColor.opacity(0.35), radius: 15, y: 10)
        }
        .frame(height: Self.artHeight)
        .overlay(alignment: .topLeading) {
            chip(text("speech"), symbol: "waveform").padding(.leading, 30).padding(.top, 30)
        }
        .overlay(alignment: .topTrailing) {
            chip(text("rewrite"), symbol: "sparkles").padding(.trailing, 26).padding(.top, 48)
        }
        .overlay(alignment: .bottomLeading) {
            chip("Agent", symbol: "bubble.left").padding(.leading, 58).padding(.bottom, 24)
        }
    }

    private func chip(_ title: String, symbol: String) -> some View {
        Label(title, systemImage: symbol).font(.system(size: 11, weight: .semibold))
            .padding(.horizontal, 9).padding(.vertical, 5)
            .background(.regularMaterial, in: Capsule())
    }

    private var ownArt: some View {
        let providers: [StudioModelProviderID] = [.openAI, .anthropic, .deepSeek, .gemini, .ollama, .qwen,
                                                  .openRouter, .doubaoRealtime]
        return ZStack {
            artBackground(cloud: false)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(38), spacing: 12), count: 4), spacing: 12) {
                ForEach(Array(providers.enumerated()), id: \.offset) { index, provider in
                    if let image = ModelProviderIcon.image(for: provider) {
                        Image(nsImage: image).resizable().scaledToFit().padding(6)
                            .frame(width: 38, height: 38).background(.white, in: RoundedRectangle(cornerRadius: 11))
                            .overlay(RoundedRectangle(cornerRadius: 11).stroke(.black.opacity(0.08)))
                            .shadow(color: .black.opacity(0.25), radius: 8, y: 6)
                            .offset(y: index.isMultiple(of: 2) ? -6 : 0)
                    }
                }
            }
        }
    }

    private func artBackground(cloud: Bool) -> some View {
        let palette: [UInt32] = if cloud {
            colorScheme == .dark ? [0x4B3A8C, 0x2A2350, 0x16151D] : [0xDCD2FF, 0xECE7FB, 0xF7F6FB]
        } else {
            colorScheme == .dark ? [0x203A4D, 0x1B2330, 0x141519] : [0xD6E8F5, 0xEAF1F7, 0xF6F7F9]
        }
        let midpoint: CGFloat = cloud && colorScheme == .dark ? 0.45 : 0.5
        let stops = zip(palette, [0, midpoint, 1]).map { Gradient.Stop(color: color($0.0), location: $0.1) }
        return EllipticalGradient(gradient: Gradient(stops: stops), center: UnitPoint(x: cloud ? 0.3 : 0.7, y: 0),
                                  endRadiusFraction: 1.2)
    }

    private func color(_ rgb: UInt32) -> Color {
        Color(red: Double((rgb >> 16) & 255) / 255, green: Double((rgb >> 8) & 255) / 255,
              blue: Double(rgb & 255) / 255)
    }
}
