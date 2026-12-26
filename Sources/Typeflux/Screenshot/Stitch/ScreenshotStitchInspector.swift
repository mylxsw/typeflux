import AppKit
import SwiftUI

/// The options on the right: how the images are arranged, the background, and the gap's style. Three groups parted
/// by hairlines, which fit the smallest window without scrolling.
struct ScreenshotStitchInspector: View {
    @ObservedObject var model: ScreenshotStitchModel
    let metrics: ScreenshotStitchMetrics

    private var settings: ScreenshotStitchSettings { model.settings }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) { content }
    }

    var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            section(L("screenshot.stitch.layoutSection")) { layout }
            ScreenshotStitchSeparator()
            section(L("screenshot.beautify.background"), detail: ScreenshotBackgroundPalette.name(
                of: settings.backgroundPreset, customColor: customBackgroundColor
            )) { palette }
            if settings.mode == .gap {
                ScreenshotStitchSeparator()
                section(L("screenshot.stitch.styleSection")) { style }
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(TFColors.textPrimary)
    }

    private func section(_ title: String, detail: String? = nil,
                         @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(title).font(.system(size: 11, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if let detail { Text(detail).font(.system(size: 11)).lineLimit(1) }
            }
            .foregroundStyle(TFColors.textTertiary)
            .frame(height: 14)
            content()
        }
        .padding(.horizontal, ScreenshotStitchMetrics.inspectorPadding)
        .padding(.vertical, 14)
    }

    // MARK: Layout

    private var layout: some View {
        VStack(alignment: .leading, spacing: 0) {
            TFSegmentedControl(
                options: ScreenshotStitchSettings.Mode.allCases.map {
                    TFOption($0, L("screenshot.stitch.mode.\($0.rawValue)"))
                },
                selection: Binding(get: { settings.mode }, set: { mode in model.update { $0.mode = mode } }),
                fillsWidth: true, tightPadding: 6, identifier: { "screenshot.stitch.mode.\($0.rawValue)" }
            )
            .accessibilityLabel(L("screenshot.stitch.mode"))
            .padding(.bottom, 8)
            TFSegmentedControl(
                options: ScreenshotStitchSettings.Arrangement.allCases.map {
                    TFOption($0, L("screenshot.stitch.arrangement.\($0.rawValue)"))
                },
                selection: Binding(get: { settings.arrangement },
                                   set: { arrangement in model.update { $0.arrangement = arrangement } }),
                fillsWidth: true, tightPadding: 6, identifier: { "screenshot.stitch.arrangement.\($0.rawValue)" }
            )
            .accessibilityLabel(L("screenshot.stitch.arrangement"))
            .padding(.bottom, 8)
            if settings.arrangement == .grid { columns }
            toggle(L(settings.arrangement == .horizontal ? "screenshot.stitch.uniformHeight"
                       : "screenshot.stitch.uniformWidth"), isOn: settings.uniformSize) {
                model.update { $0.uniformSize.toggle() }
            }
            .accessibilityIdentifier("screenshot.stitch.uniform")
            if settings.mode == .seamless { overlap }
        }
    }

    private var columns: some View {
        HStack(spacing: 6) {
            Text(L("screenshot.stitch.columnsLabel"))
            Spacer(minLength: 0)
            step("minus", by: -1, isEnabled: settings.columns > ScreenshotStitchSettings.columnRange.lowerBound)
            Text(verbatim: "\(settings.columns)")
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .frame(minWidth: 18)
                .accessibilityLabel(L("screenshot.stitch.columnsValue", settings.columns))
                .accessibilityIdentifier("screenshot.stitch.columns")
            step("plus", by: 1, isEnabled: settings.columns < ScreenshotStitchSettings.columnRange.upperBound)
        }
        .frame(height: 28)
    }

    private func step(_ symbol: String, by change: Int, isEnabled: Bool) -> some View {
        TFButton(title: L("screenshot.stitch.columns"), systemImage: symbol, size: .small, iconOnly: true) {
            model.update { $0.columns += change }
        }
        .disabled(!isEnabled)
        .accessibilityIdentifier("screenshot.stitch.columns.\(symbol)")
    }

    private func toggle(_ title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                ScreenshotControls.toggleSwitch(isOn: isOn)
            }
            .frame(minHeight: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(isOn ? "1" : "0")
    }

    private var overlap: some View {
        VStack(alignment: .leading, spacing: 4) {
            toggle(L("screenshot.stitch.removeOverlap"), isOn: settings.removesOverlap && settings.canRemoveOverlap) {
                model.update { $0.removesOverlap.toggle() }
            }
            .disabled(!settings.canRemoveOverlap)
            .opacity(settings.canRemoveOverlap ? 1 : TFMetrics.disabledOpacity)
            .accessibilityIdentifier("screenshot.stitch.removeOverlap")
            Text(overlapNote)
                .font(.system(size: 11)).foregroundStyle(TFColors.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("screenshot.stitch.overlapNote")
        }
    }

    private var overlapNote: String {
        switch model.overlapSummary {
        case nil: L("screenshot.stitch.overlap.verticalOnly")
        case .off: L("screenshot.stitch.overlap.off")
        case .checking: L("screenshot.stitch.overlap.checking")
        case let .removed(seams, rows): L("screenshot.stitch.overlap.removed", seams, rows)
        case .noRepeats: L("screenshot.stitch.overlap.none")
        }
    }

    // MARK: Background

    private var palette: some View {
        ScreenshotBackgroundPalette(
            selected: settings.backgroundPreset, customColor: customBackgroundColor,
            selectCustomColor: selectCustomBackground, grid: .init(width: metrics.inspectorContentWidth)
        ) { background in
            model.update(label: "screenshot.beautify.background") { $0.setBackgroundPreset(background) }
        }
    }

    private var customBackgroundColor: Color? {
        settings.backgroundCustomColor.map {
            Color(.sRGB, red: $0.red, green: $0.green, blue: $0.blue, opacity: $0.alpha)
        }
    }

    private func selectCustomBackground(_ color: Color) {
        guard let converted = NSColor(color).usingColorSpace(.sRGB) else { return }
        let custom = ScreenshotStitchSettings.CustomColor(
            red: Double(converted.redComponent), green: Double(converted.greenComponent),
            blue: Double(converted.blueComponent), alpha: Double(converted.alphaComponent))
        model.update(key: "customBackground", label: "screenshot.beautify.background") { $0.setCustomBackground(custom) }
    }

    // MARK: Style

    private var style: some View {
        VStack(spacing: 0) {
            slider("screenshot.stitch.spacing", key: "spacing", value: \.spacing,
                   range: ScreenshotStitchSettings.spacingRange)
            // The margin sets the automatic size; a size chosen by hand replaces it.
            slider("screenshot.beautify.padding", key: "padding", value: \.frame.padding, range: 0 ... 160)
                .disabled(model.canvas != nil)
                .opacity(model.canvas == nil ? 1 : TFMetrics.disabledOpacity)
                .help(model.canvas == nil ? "" : L("screenshot.stitch.paddingOff"))
            slider("screenshot.beautify.radius", key: "radius", value: \.frame.cornerRadius, range: 0 ... 80)
            slider("screenshot.beautify.shadow", key: "shadow", value: \.frame.shadow, range: 0 ... 1, isShare: true)
        }
    }

    private func slider(_ title: String, key: String, value: WritableKeyPath<ScreenshotStitchSettings, CGFloat>,
                        range: ClosedRange<CGFloat>, isShare: Bool = false) -> some View {
        ScreenshotStitchSlider(title: L(title), value: Binding(
            get: { model.settings[keyPath: value] },
            set: { newValue in
                // Whole points, or whole percent for a share.
                let rounded = isShare ? (newValue * 100).rounded() / 100 : newValue.rounded()
                model.update(key: key, label: title) { $0[keyPath: value] = rounded }
            }
        ), range: range, isShare: isShare, editingChanged: { _ in model.endCoalescingChanges() })
        .accessibilityIdentifier("screenshot.stitch.slider.\(key)")
    }
}

/// A slider between its name and its value.
struct ScreenshotStitchSlider: View {
    let title: String
    @Binding var value: CGFloat
    let range: ClosedRange<CGFloat>
    var isShare = false
    var editingChanged: (Bool) -> Void = { _ in }

    static func text(_ value: CGFloat, isShare: Bool) -> String {
        isShare ? "\(Int((value * 100).rounded()))%" : "\(Int(value.rounded()))"
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(title).lineLimit(1).frame(width: 52, alignment: .leading)
            Slider(value: $value, in: range, onEditingChanged: editingChanged)
                .controlSize(.small)
                .tint(TFColors.accent)
                .accessibilityLabel(title)
            Text(Self.text(value, isShare: isShare))
                .monospacedDigit()
                .foregroundStyle(TFColors.textTertiary)
                .frame(width: 32, alignment: .trailing)
                .accessibilityHidden(true)
        }
        .frame(height: 28)
    }
}
