import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The stitch panel. First the images are picked (`ScreenshotStitchPickView`); then a sidebar with the images and
/// the options is on the left, and the preview with the buttons under it on the right. Its controls are the editor
/// toolbar's.
struct ScreenshotStitchView: View { // swiftlint:disable:this type_body_length
    enum Action: Equatable {
        case copy, save, annotate, capture, addFiles, cancel
        /// "+": pick images again, with those in the strip picked.
        case pick
        /// Picks an image of the list, or takes it out.
        case togglePick(String)
        /// Joins the picked images.
        case stitch
        case drop([URL])
    }

    static let size = CGSize(width: 1200, height: 800)
    static let minimumSize = CGSize(width: 860, height: 600)
    static func size(for availableSize: CGSize) -> CGSize {
        CGSize(width: min(size.width, max(minimumSize.width, availableSize.width - 48)),
               height: min(size.height, max(minimumSize.height, availableSize.height - 72)))
    }

    /// The sidebar's width: four thumbnails a row, and the arrangement segment in every language.
    static let sidebarWidth: CGFloat = 292
    static let sidebarPadding: CGFloat = 16
    static let thumbnailSide: CGFloat = 56
    static let thumbnailSpacing: CGFloat = 8
    static let thumbnailColumns = 4

    @Environment(\.interfaceStyle) private var interfaceStyle
    @ObservedObject var model: ScreenshotStitchModel
    @ObservedObject var picker: ScreenshotStitchPicker
    /// Fixed size for snapshots; `nil` fills the resizable panel.
    var panelSize: CGSize? = Self.size
    let perform: (Action) -> Void

    @State private var isDropTargeted = false
    @FocusState private var canvasField: ScreenshotStitchCanvasFields.Field?

    /// The window's own background in classic style.
    static let classicBackground = StudioTheme.dynamic(light: StudioTheme.rgb(0xF6F7FA),
                                                       dark: NSColor(white: 0.075, alpha: 1))

    private var textColor: Color { interfaceStyle == .classic ? ScreenshotControls.ink : StudioTheme.textPrimary }
    private var settings: ScreenshotStitchSettings { model.settings }

    var body: some View {
        VStack(spacing: 0) {
            header
            if picker.isActive {
                ScreenshotStitchPickView(picker: picker, textColor: textColor, perform: perform)
            } else {
                workspace
            }
        }
        // Nothing under the quick look takes the mouse.
        .allowsHitTesting(!picker.isQuickLooking)
        .overlay {
            if picker.isQuickLooking, let current = picker.current {
                ScreenshotStitchQuickLook(picker: picker, candidate: current)
            }
        }
        .frame(width: panelSize?.width, height: panelSize?.height)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            if interfaceStyle.usesGlass { AskWindowBackdrop() } else { Self.classicBackground }
        }
        // The content runs under the transparent title bar, so the panel has no see-through strip at the top.
        .ignoresSafeArea()
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12).strokeBorder(AskTheme.accent, lineWidth: 2).padding(6)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            Self.loadURLs(from: providers) { perform(.drop($0)) }
            return true
        }
        .foregroundStyle(textColor.opacity(0.9))
        .background(shortcuts)
        // Selecting an image ends typing, so ⌫ takes out the image.
        .onChange(of: model.selection) { _ in canvasField = nil }
    }

    private var workspace: some View {
        HStack(alignment: .top, spacing: 0) {
            sidebar
                .screenshotStitchSidebar()
            VStack(spacing: 0) {
                ScreenshotStitchPreview(model: model, textColor: textColor)
                    .padding(.horizontal, 24)
                    .padding(.top, 8)
                    .padding(.bottom, 10)
                actions
                    .padding(.horizontal, 24)
                    .padding(.bottom, 16)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "square.split.1x2")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(textColor.opacity(0.6))
            Text(L("screenshot.stitch.title")).font(.system(size: 14, weight: .semibold))
            let count = picker.isActive ? picker.picked.count : model.items.count
            if count > 0 {
                Text(L("screenshot.stitch.count", count))
                    .font(.system(size: 12)).foregroundStyle(textColor.opacity(0.5))
                    .accessibilityIdentifier("screenshot.stitch.count")
            }
            Spacer()
            if !picker.isActive {
                ScreenshotControls.iconButton("arrow.uturn.backward", help: "\(L("screenshot.edit.undo"))  ⌘Z",
                                              isEnabled: model.canUndo) { model.undo() }
                    .accessibilityIdentifier("screenshot.stitch.undo")
                ScreenshotControls.iconButton("arrow.uturn.forward", help: "\(L("screenshot.edit.redo"))  ⇧⌘Z",
                                              isEnabled: model.canRedo) { model.redo() }
                    .accessibilityIdentifier("screenshot.stitch.redo")
            }
        }
        .padding(.leading, 80) // Clear of the window buttons.
        .padding(.trailing, 20)
        .padding(.top, 8)
        .frame(height: 40)
        // Its empty space moves the panel; the buttons on it still take clicks.
        .background(AskWindowDragArea(handlers: AskWindowDragHandlers()))
    }

    // MARK: Sidebar

    /// Images, then how they join, then the gap or overlap options; it scrolls when the panel is short.
    private var sidebar: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                images
                    .padding(Self.sidebarPadding)
                ScreenshotPanelDivider()
                layoutOptions
                    .padding(Self.sidebarPadding)
                ScreenshotPanelDivider()
                modeOptions
                    .padding(Self.sidebarPadding)
            }
            .frame(width: Self.sidebarWidth, alignment: .leading)
        }
    }

    private var images: some View {
        VStack(alignment: .leading, spacing: 10) {
            ScreenshotStitchThumbnailGrid(model: model, textColor: textColor) { addButton }
            if let selected = model.selection, model.items.contains(where: { $0.id == selected }) {
                ScreenshotControls.caption(L("screenshot.stitch.trimHint"))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var addButton: some View {
        Button { perform(.pick) } label: {
            Image(systemName: "plus")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(textColor.opacity(0.7))
                .frame(width: Self.thumbnailSide, height: Self.thumbnailSide)
                .background(RoundedRectangle(cornerRadius: 8).strokeBorder(
                    textColor.opacity(0.25), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.remainingCapacity == 0)
        .opacity(model.remainingCapacity == 0 ? 0.4 : 1)
        .screenshotTooltip(L("screenshot.stitch.add"))
        .accessibilityLabel(L("screenshot.stitch.add"))
        .accessibilityIdentifier("screenshot.stitch.add")
    }

    // MARK: Options

    private var layoutOptions: some View {
        VStack(alignment: .leading, spacing: 12) {
            labelled(L("screenshot.stitch.mode")) {
                ScreenshotControls.segment {
                    ForEach(ScreenshotStitchSettings.Mode.allCases, id: \.self) { mode in
                        ScreenshotControls.textOption(L("screenshot.stitch.mode.\(mode.rawValue)"),
                                                      isOn: settings.mode == mode) {
                            model.update { $0.mode = mode }
                        }
                        .accessibilityIdentifier("screenshot.stitch.mode.\(mode.rawValue)")
                    }
                }
            }
            labelled(L("screenshot.stitch.arrangement")) {
                ScreenshotControls.segment {
                    ForEach(ScreenshotStitchSettings.Arrangement.allCases, id: \.self) { arrangement in
                        ScreenshotControls.textOption(
                            L("screenshot.stitch.arrangement.\(arrangement.rawValue)"),
                            isOn: settings.arrangement == arrangement
                        ) { model.update { $0.arrangement = arrangement } }
                        .accessibilityIdentifier("screenshot.stitch.arrangement.\(arrangement.rawValue)")
                    }
                }
            }
            if settings.arrangement == .grid {
                labelled(L("screenshot.stitch.columnsLabel")) { columnsStepper }
            }
            labelled(L("screenshot.stitch.canvas")) {
                ScreenshotStitchCanvasFields(model: model, focus: $canvasField)
            }
            ScreenshotControls.toggle(L(settings.arrangement == .horizontal ? "screenshot.stitch.uniformHeight"
                                            : "screenshot.stitch.uniformWidth"),
                                      isOn: settings.uniformSize) { model.update { $0.uniformSize.toggle() } }
                .accessibilityIdentifier("screenshot.stitch.uniform")
        }
    }

    @ViewBuilder
    private var modeOptions: some View {
        VStack(alignment: .leading, spacing: 16) {
            ScreenshotBackgroundPalette(
                selected: settings.backgroundPreset,
                customColor: customBackgroundColor,
                selectCustomColor: selectCustomBackground
            ) { background in
                model.update { $0.setBackgroundPreset(background) }
            }
            switch settings.mode {
            case .gap:
                VStack(spacing: 10) {
                    slider("screenshot.stitch.spacing", symbol: "arrow.up.and.down", key: "spacing",
                           value: \.spacing, range: ScreenshotStitchSettings.spacingRange, suffix: "pt")
                    slider("screenshot.beautify.padding", symbol: "arrow.up.left.and.arrow.down.right",
                           key: "padding", value: \.frame.padding, range: 0 ... 160, suffix: "pt",
                           // The margin sets the automatic size; a size chosen by hand replaces it.
                           isEnabled: model.canvas == nil)
                    slider("screenshot.beautify.radius", symbol: "app", key: "radius", value: \.frame.cornerRadius,
                           range: 0 ... 80, suffix: "pt")
                    slider("screenshot.beautify.shadow", symbol: "square.3.layers.3d", key: "shadow",
                           value: \.frame.shadow, range: 0 ... 1, suffix: "%")
                }
            case .seamless:
                overlapOptions
            }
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
        model.update(key: "customBackground") { $0.setCustomBackground(custom) }
    }

    private func labelled(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(textColor.opacity(0.6))
                .frame(width: 52, alignment: .leading).lineLimit(1)
            content()
        }
    }

    private var columnsStepper: some View {
        HStack(spacing: 2) {
            ScreenshotControls.optionButton("minus", help: L("screenshot.stitch.columns"), isOn: false,
                                            isEnabled: settings.columns > ScreenshotStitchSettings.columnRange
                                                .lowerBound) { model.update { $0.columns -= 1 } }
            Text(L("screenshot.stitch.columnsValue", settings.columns))
                .font(.system(size: 12).monospacedDigit()).foregroundStyle(.secondary)
                .frame(minWidth: 44)
                .accessibilityIdentifier("screenshot.stitch.columns")
            ScreenshotControls.optionButton("plus", help: L("screenshot.stitch.columns"), isOn: false,
                                            isEnabled: settings.columns < ScreenshotStitchSettings.columnRange
                                                .upperBound) { model.update { $0.columns += 1 } }
        }
    }

    private var overlapOptions: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScreenshotControls.toggle(L("screenshot.stitch.removeOverlap"), isOn: settings.removesOverlap) {
                model.update { $0.removesOverlap.toggle() }
            }
            .disabled(!settings.canRemoveOverlap)
            .opacity(settings.canRemoveOverlap ? 1 : 0.4)
            .accessibilityIdentifier("screenshot.stitch.removeOverlap")
            Text(overlapNote)
                .font(.system(size: 11)).foregroundStyle(textColor.opacity(0.55))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("screenshot.stitch.overlapNote")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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

    // swiftlint:disable:next function_parameter_count
    private func slider(_ key: String, symbol: String, key changeKey: String,
                        value: WritableKeyPath<ScreenshotStitchSettings, CGFloat>,
                        range: ClosedRange<CGFloat>, suffix: String, isEnabled: Bool = true) -> some View {
        ScreenshotPanelSlider(title: L(key), symbol: symbol, value: Binding(
            get: { model.settings[keyPath: value] },
            set: { newValue in model.update(key: changeKey) { $0[keyPath: value] = newValue.rounded(toStep: suffix) } }
        ), range: range, suffix: suffix, isEnabled: isEnabled)
    }

    // MARK: Actions

    private var actions: some View {
        HStack(spacing: 10) {
            ScreenshotPanelButtons.quiet(L("screenshot.beautify.reset"), symbol: "arrow.counterclockwise",
                                         color: textColor.opacity(0.6)) { model.reset() }
                .accessibilityIdentifier("screenshot.stitch.reset")
            Spacer()
            ScreenshotPanelButtons.plain(L("screenshot.beautify.cancel")) { perform(.cancel) }
                .keyboardShortcut(canvasField == nil ? .cancelAction : nil)
            ScreenshotPanelButtons.plain("\(L("screenshot.stitch.annotate"))  ⌘E") { perform(.annotate) }
                .keyboardShortcut("e", modifiers: .command)
                .disabled(!model.canExport)
                .accessibilityIdentifier("screenshot.stitch.annotate")
            ScreenshotPanelButtons.plain("\(L("screenshot.stitch.save"))  ⌘S") { perform(.save) }
                .keyboardShortcut("s", modifiers: .command)
                .disabled(!model.canExport)
                .accessibilityIdentifier("screenshot.stitch.save")
            ScreenshotPanelButtons.primary(L("screenshot.stitch.copy"), symbol: "checkmark",
                                           isEnabled: model.canExport) { perform(.copy) }
                .keyboardShortcut(canvasField == nil ? .defaultAction : nil)
                .accessibilityIdentifier("screenshot.stitch.copy")
        }
        .font(.system(size: 12))
    }

    /// Keys without a visible button: ⌘C copies, ⌫ takes out the selected image, ⌘N captures, ⌘O adds files.
    /// While a size is typed, the editing keys belong to its field.
    private var shortcuts: some View {
        ZStack {
            if !picker.isActive, canvasField == nil {
                Button("") { perform(.copy) }.keyboardShortcut("c", modifiers: .command).disabled(!model.canExport)
                Button("") { model.removeSelected() }.keyboardShortcut(.delete, modifiers: [])
                Button("") { model.undo() }.keyboardShortcut("z", modifiers: .command)
                Button("") { model.redo() }.keyboardShortcut("z", modifiers: [.command, .shift])
            }
            Button("") { perform(.capture) }.keyboardShortcut("n", modifiers: .command)
            Button("") { perform(.addFiles) }.keyboardShortcut("o", modifiers: .command)
        }
        .screenshotHiddenShortcuts()
    }

    /// Reads dropped file URLs; calls back on the main thread with those found.
    static func loadURLs(from providers: [NSItemProvider], completion: @escaping ([URL]) -> Void) {
        let group = DispatchGroup()
        let lock = NSLock()
        var urls: [(Int, URL)] = []
        for (index, provider) in providers.enumerated() {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url {
                    lock.lock()
                    urls.append((index, url))
                    lock.unlock()
                }
                group.leave()
            }
        }
        group.notify(queue: .main) { completion(urls.sorted { $0.0 < $1.0 }.map(\.1)) }
    }
}

private extension CGFloat {
    /// Whole points, or whole percent for a share.
    func rounded(toStep suffix: String) -> CGFloat {
        suffix == "%" ? (self * 100).rounded() / 100 : rounded()
    }
}
