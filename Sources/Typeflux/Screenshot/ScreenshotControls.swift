import SwiftUI

/// The small controls of the screenshot editor's toolbar, shared with the panels that sit beside it
/// (beautify, stitch) so every screenshot surface looks and behaves the same.
enum ScreenshotControls {
    /// Text and thin lines on the panels in classic style: white in the dark, near black in a light window.
    static let ink = StudioTheme.dynamic(light: StudioTheme.rgb(0x16171A), dark: .white)

    /// A word in a segment, accent-tinted while on.
    static func textOption(_ title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: isOn ? .semibold : .regular))
                .lineLimit(1).fixedSize()
                .foregroundStyle(isOn ? AskTheme.accent : Color.secondary)
                .padding(.horizontal, 7)
                .frame(height: 22)
                .background(RoundedRectangle(cornerRadius: 6).fill(isOn ? AskTheme.accentSoft : Color.clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    /// A small switch with its caption.
    static func toggle(_ title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Capsule()
                    .fill(isOn ? AskTheme.accent : AskTheme.pressFill)
                    .frame(width: 24, height: 14)
                    .overlay(Circle().fill(.white).frame(width: 10, height: 10).offset(x: isOn ? 5 : -5))
                Text(title).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1).fixedSize()
            }
            .frame(height: 22)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(isOn ? "1" : "0")
    }

    /// Options side by side on one recessed strip.
    static func segment(@ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 2) { content() }
            .padding(2)
            .background(RoundedRectangle(cornerRadius: 7).fill(AskTheme.pressFill.opacity(0.6)))
    }

    /// The toolbar's 30 pt icon button.
    static func iconButton(_ symbol: String, help: String, isOn: Bool = false, isEnabled: Bool = true,
                           tint: Color? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(tint ?? (isOn ? AskTheme.accent : Color.primary.opacity(0.75)))
                .frame(width: 30, height: 30)
                .background(RoundedRectangle(cornerRadius: 8).fill(isOn ? AskTheme.accentSoft : Color.clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.35)
        .screenshotTooltip(help)
    }

    /// The options row's 22 pt icon button.
    static func optionButton(_ symbol: String, help: String, isOn: Bool, isEnabled: Bool = true,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isOn ? AskTheme.accent : Color.secondary)
                .frame(width: 22, height: 22)
                .background(RoundedRectangle(cornerRadius: 6).fill(isOn ? AskTheme.accentSoft : Color.clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.35)
        .screenshotTooltip(help)
        .accessibilityLabel(help)
    }

    /// A text button in a prompt; the primary one is filled with the accent.
    static func promptButton(_ title: String, primary: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: primary ? .semibold : .regular))
                .foregroundStyle(primary ? Color.white : Color.primary.opacity(0.85))
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(RoundedRectangle(cornerRadius: 6)
                    .fill(primary ? AskTheme.accent : Color.primary.opacity(0.08)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// A row of a short menu: icon, title and its shortcut.
    static func menuRow(_ symbol: String, _ title: String, shortcut: String = "",
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol).font(.system(size: 12, weight: .medium)).frame(width: 16)
                Text(title).font(.system(size: 12.5)).lineLimit(1).fixedSize()
                Spacer(minLength: 12)
                Text(shortcut).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            .foregroundStyle(Color.primary.opacity(0.85))
            .padding(.horizontal, 8)
            .frame(height: 26)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    static func caption(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(.secondary)
    }

    static var separator: some View {
        Rectangle().fill(AskTheme.border).frame(width: 1, height: 18).padding(.horizontal, 4)
    }
}

// MARK: - Panels

/// The beautify panel's background choice: three plain swatches beside the name, then colors and wallpapers.
struct ScreenshotBackgroundPalette: View {
    @Environment(\.interfaceStyle) private var interfaceStyle
    let selected: ScreenshotBeautification.Background
    let customColor: Color?
    let selectCustomColor: ((Color) -> Void)?
    let select: (ScreenshotBeautification.Background) -> Void

    init(selected: ScreenshotBeautification.Background, customColor: Color? = nil,
         selectCustomColor: ((Color) -> Void)? = nil,
         select: @escaping (ScreenshotBeautification.Background) -> Void) {
        self.selected = selected
        self.customColor = customColor
        self.selectCustomColor = selectCustomColor
        self.select = select
    }

    private var textColor: Color { interfaceStyle == .classic ? ScreenshotControls.ink : StudioTheme.textPrimary }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("screenshot.beautify.background")).foregroundStyle(textColor.opacity(0.6))
                        .font(.system(size: 11, weight: .medium))
                    Text(customColor != nil ? L("screenshot.beautify.background.custom")
                                            : L("screenshot.beautify.background.\(selected.rawValue)"))
                        .foregroundStyle(textColor.opacity(0.9)).font(.system(size: 10))
                }
                .lineLimit(1)
                Spacer(minLength: 8)
                HStack(spacing: 4) {
                    ForEach([ScreenshotBeautification.Background.transparent, .white, .charcoal], id: \.self) {
                        swatchButton($0, size: 26, radius: 13)
                    }
                }
            }
            let wallpapers = ScreenshotBeautification.Background.availableCases.filter { $0.wallpaperURL != nil }
            let colors: [ScreenshotBeautification.Background] = [
                .sky, .mint, .sunset, .lavender, .ocean, .peach, .graphite
            ] + wallpapers
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(38), spacing: 7), count: 5),
                      alignment: .leading, spacing: 7) {
                if let selectCustomColor { customSwatchButton(selectCustomColor) }
                ForEach(colors, id: \.self) { swatchButton($0, size: 32, radius: 7) }
            }
        }
    }

    private func customSwatchButton(_ selectCustom: @escaping (Color) -> Void) -> some View {
        let isSelected = customColor != nil
        let fallback = selected.colors.first.map { Color(cgColor: $0) } ?? Color.white
        return ColorPicker("", selection: Binding(get: { customColor ?? fallback }, set: { selectCustom($0) }),
                           supportsOpacity: false)
            .labelsHidden()
            .frame(width: 32, height: 32)
            .padding(3)
            .overlay(RoundedRectangle(cornerRadius: 10)
                .strokeBorder(isSelected ? ScreenshotControls.ink.opacity(0.9) : Color.clear, lineWidth: 1.5))
            .help(L("screenshot.beautify.background.custom"))
            .accessibilityLabel(L("screenshot.beautify.background.custom"))
            .accessibilityValue(isSelected ? "1" : "0")
            .accessibilityIdentifier("screenshot.background.custom")
    }

    private func swatchButton(_ background: ScreenshotBeautification.Background,
                              size: CGFloat, radius: CGFloat) -> some View {
        let isSelected = customColor == nil && selected == background
        return Button { select(background) } label: {
            swatch(background)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: radius))
                .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(ScreenshotControls.ink.opacity(0.2)))
                .overlay {
                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(background == .white || background == .mint ? .black : .white)
                    }
                }
                .padding(3)
                .overlay(RoundedRectangle(cornerRadius: radius + 3)
                    .strokeBorder(isSelected ? ScreenshotControls.ink.opacity(0.9) : .clear, lineWidth: 1.5))
        }
        .buttonStyle(.plain)
        .help(L("screenshot.beautify.background.\(background.rawValue)"))
        .accessibilityLabel(L("screenshot.beautify.background.\(background.rawValue)"))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private func swatch(_ background: ScreenshotBeautification.Background) -> some View {
        if background == .transparent {
            ScreenshotTransparencyGrid()
        } else if let image = ScreenshotBeautificationRenderer.wallpaper(background, maxDimension: 128) {
            Image(decorative: image, scale: 1).resizable().scaledToFill()
        } else {
            LinearGradient(colors: background.colors.map { Color(cgColor: $0) }, startPoint: .topLeading,
                           endPoint: .bottomTrailing)
        }
    }
}

/// A labelled slider row of the beautify panel: icon, name, slider and the value in a small well.
struct ScreenshotPanelSlider: View {
    @Environment(\.interfaceStyle) private var interfaceStyle
    let title: String
    let symbol: String
    @Binding var value: CGFloat
    let range: ClosedRange<CGFloat>
    let suffix: String
    var isEnabled = true

    private var textColor: Color { interfaceStyle == .classic ? ScreenshotControls.ink : StudioTheme.textPrimary }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).frame(width: 14).foregroundStyle(textColor.opacity(0.4))
                .accessibilityHidden(true)
            Text(title)
                .frame(width: 64, alignment: .leading).lineLimit(1)
                .foregroundStyle(textColor.opacity(0.75))
            Slider(value: $value, in: range)
                .controlSize(.mini)
                .accessibilityLabel(title)
            Text("\(Int((value * (suffix == "%" ? 100 : 1)).rounded())) \(suffix)")
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(textColor.opacity(0.6))
                .frame(width: 48, height: 24)
                .background(ScreenshotControls.ink.opacity(0.05), in: RoundedRectangle(cornerRadius: 5))
                .accessibilityHidden(true)
        }
        .font(.system(size: 11))
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.4)
    }
}

/// The beautify panel's footer buttons: a quiet one, a plain one and the bright default one.
enum ScreenshotPanelButtons {
    static func quiet(_ title: String, symbol: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: symbol) }
            .buttonStyle(.plain).foregroundStyle(color)
            .padding(.vertical, 6).contentShape(Rectangle())
    }

    static func plain(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain).padding(.horizontal, 12).padding(.vertical, 8)
            .contentShape(Rectangle())
    }

    static func primary(_ title: String, symbol: String, isEnabled: Bool = true,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .fontWeight(.semibold)
                .padding(.horizontal, 16).padding(.vertical, 8)
                .foregroundStyle(StudioTheme.dynamic(light: .white, dark: NSColor(white: 0.1, alpha: 1)))
                .background(ScreenshotControls.ink.opacity(isEnabled ? 0.95 : 0.3),
                            in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain).disabled(!isEnabled)
    }
}

extension View {
    /// The beautify panel's card under the preview.
    func screenshotPanelCard() -> some View {
        screenshotSurface(corner: 16, elevation: nil,
                          classicFill: StudioTheme.dynamic(light: .white, dark: NSColor(white: 0.13, alpha: 1)))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(ScreenshotControls.ink.opacity(0.09)))
            // The content casts it too, which shows as smudges on a white card unless it is faint.
            .shadow(color: StudioTheme.dynamic(light: NSColor(white: 0, alpha: 0.04),
                                               dark: NSColor(white: 0, alpha: 0.2)), radius: 16, y: 6)
    }
}

/// A divider inside a panel card.
struct ScreenshotPanelDivider: View {
    var vertical = false

    var body: some View {
        if vertical {
            Rectangle().fill(ScreenshotControls.ink.opacity(0.08)).frame(width: 1)
        } else {
            Rectangle().fill(ScreenshotControls.ink.opacity(0.08)).frame(height: 1)
        }
    }
}

/// Transparency is a preview affordance only; the compositor preserves the exported alpha.
struct ScreenshotTransparencyGrid: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)),
                         with: .color(Color(white: colorScheme == .dark ? 0.22 : 0.96)))
            let side: CGFloat = 8
            for row in 0 ..< Int(ceil(size.height / side)) {
                for column in 0 ..< Int(ceil(size.width / side)) where (row + column).isMultiple(of: 2) {
                    let rect = CGRect(x: CGFloat(column) * side, y: CGFloat(row) * side, width: side, height: side)
                    context.fill(Path(rect), with: .color(Color(white: colorScheme == .dark ? 0.3 : 0.84)))
                }
            }
        }
        .accessibilityHidden(true)
    }
}
