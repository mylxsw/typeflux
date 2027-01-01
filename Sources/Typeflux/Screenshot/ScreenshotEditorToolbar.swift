// swiftlint:disable file_length
import AppKit
import SwiftUI

/// What the editor toolbar shows and what its buttons ask for. The overlay rebuilds the
/// toolbar from `state` whenever it changes, so its size is known at once for placement.
@MainActor
final class ScreenshotEditorToolbarModel {
    struct State: Equatable {
        var showsBackgroundRemoval = false
        var supportsBackgroundRemoval = ScreenshotBackgroundRemoval.isSupported
        var isRemovingBackground = false
        var hasRemovedBackground = false
        var backgroundNoticeKey: String?
        var tool: ScreenshotAnnotationTool?
        var isBeautified = false
        /// Whose options the second row shows: the selected annotation's tool, else the picked one.
        var optionsTool: ScreenshotAnnotationTool?
        /// The selected annotation's style, else the picked tool's.
        var style = ScreenshotAnnotationStyle()
        /// What the size slider shows: the font size of selected text, the width of a brush, or the style's size.
        var size: CGFloat = ScreenshotAnnotationStyle().size
        var mosaicEffect: ScreenshotMosaic.Effect = .pixelate
        var mosaicStrength: ScreenshotMosaic.Strength = .medium
        var mosaicShape: ScreenshotAnnotationEditor.MosaicShape = .rect
        var mosaicScope: ScreenshotMosaic.Scope = .all
        var mosaicPreparation: ScreenshotMosaicPreparation.State = .idle
        var recentColors: [ScreenshotAnnotationStyle.Color] = []
        /// What the counters count from.
        var counterStart = 1
        var canUndo = false
        var canRedo = false
        /// A tool is picked or an annotation selected: the second row shows its options.
        var showsOptions = false
        var showsMosaicOptions = false
        /// The options bar starts with the color button.
        var showsColor = false
        /// The color button is open: the color panel shows under the options.
        var showsColorPanel = false
        /// The next click on the screenshot picks its color.
        var isPickingColor = false
        /// The scrolling capture button; the long image editor has none.
        var showsScrollCapture = true
        /// Scrolling capture captures the region again, so it is only offered before anything is marked.
        var canScrollCapture = true
        /// Pinning, the toolbar's grip and its placement are for the region overlay only.
        var showsPin = true
        var showsMoreMenu = false
        var prefersToolbarAbove = false
        /// Sensitive information was found, so the More menu can show or hide its panel.
        var canShowSensitivePanel = false
        var showsSensitivePanel = false
        /// The image hosts the upload menu lists; empty when none is set up.
        var uploadTargets: [ScreenshotUploadTarget] = []
        var showsUploadMenu = false
        var uploadPrompt: ScreenshotUploadPrompt?
        /// Opened images: the crop tool, and cropping in progress with its aspect.
        var showsCrop = false
        var isCropping = false
        var cropAspect: ScreenshotCropAspect = .free
        /// Opened from the stitch panel: a back button returns to it.
        var showsBack = false
        /// Opened from a file: Save writes a copy beside it.
        var savesCopy = false
        /// Opened from a file that can be written: the More menu can write over it.
        var canReplaceOriginal = false
        var canAddToStitch = false
        /// Leaving would drop the edits: the card asks first.
        var leavePrompt: ScreenshotLeavePrompt?

        init() {}

        /// The toolbar for an editor's current state.
        init(editor: ScreenshotAnnotationEditor, showsColorPanel: Bool, isPickingColor: Bool,
             showsScrollCapture: Bool = true, canScrollCapture: Bool = true, showsPin: Bool = true,
             showsMoreMenu: Bool = false, canShowSensitivePanel: Bool = false, showsSensitivePanel: Bool = false, mosaicPreparation: ScreenshotMosaicPreparation.State = .idle) {
            let mosaic = editor.selected?.mosaic
            isBeautified = editor.beautification.isEnabled
            tool = editor.tool
            optionsTool = editor.optionsTool
            style = editor.shownStyle ?? editor.style
            size = editor.shownSize ?? style.size
            mosaicEffect = mosaic?.effect ?? editor.mosaicEffect
            mosaicStrength = mosaic?.strength ?? editor.mosaicStrength
            mosaicShape = mosaic.map { mosaic in
                switch mosaic.shape {
                case .rect: .rect
                case .ellipse: .ellipse
                case .brush: .brush
                }
            } ?? editor.mosaicShape
            mosaicScope = editor.mosaicScope
            recentColors = editor.toolStyles.recentColors
            counterStart = editor.counterStart
            canUndo = editor.document.canUndo
            canRedo = editor.document.canRedo
            showsOptions = editor.optionsTool != nil
            showsMosaicOptions = editor.showsMosaicOptions
            showsColor = editor.offersColor
            self.showsColorPanel = showsColorPanel && editor.offersColor
            self.isPickingColor = isPickingColor
            self.showsScrollCapture = showsScrollCapture
            self.canScrollCapture = canScrollCapture
            self.showsPin = showsPin
            self.showsMoreMenu = showsMoreMenu
            prefersToolbarAbove = editor.toolStyles.prefersToolbarAbove
            self.canShowSensitivePanel = canShowSensitivePanel
            self.showsSensitivePanel = showsSensitivePanel
            self.mosaicPreparation = mosaicPreparation
        }
    }

    enum Action: Equatable {
        case beautify
        case beautification(ScreenshotBeautification)
        case tool(ScreenshotAnnotationTool)
        case color(ScreenshotAnnotationStyle.Color)
        case size(CGFloat)
        case opacity(CGFloat)
        case dash(ScreenshotAnnotationStyle.Dash)
        case fill(ScreenshotAnnotationStyle.Fill)
        case cornerRadius(CGFloat)
        /// A slider drag starts (true) or ends (false); a drag undoes in one step.
        case styleChange(began: Bool)
        /// Opens or closes the color panel.
        case toggleColorPanel
        /// The next click on the screenshot picks the color under it.
        case pickColor
        case mosaicEffect(ScreenshotMosaic.Effect)
        case mosaicStrength(ScreenshotMosaic.Strength)
        case mosaicShape(ScreenshotAnnotationEditor.MosaicShape)
        case arrowHead(ScreenshotAnnotationStyle.ArrowHead)
        case arrowPath(ScreenshotAnnotationStyle.ArrowPath)
        case outlined(Bool)
        case smoothed(Bool)
        case highlighterMode(ScreenshotAnnotationStyle.HighlighterMode)
        case highlighterTip(ScreenshotAnnotationStyle.HighlighterTip)
        case font(ScreenshotAnnotationStyle.TextFont)
        case textStyle(ScreenshotAnnotationStyle.TextStyle)
        case counterLabel(ScreenshotAnnotationStyle.CounterLabel)
        case counterShape(ScreenshotAnnotationStyle.CounterShape)
        case counterStart(Int)
        case calloutAnchor(ScreenshotAnnotationStyle.CalloutAnchor)
        case mosaicScope(ScreenshotMosaic.Scope)
        case toggleBackgroundRemoval
        case undo, redo, cancel, save, copy, scrollCapture
        /// Recognize the text, translate it or ask the AI about the image.
        case followUp(ScreenshotFollowUp)
        /// Keep the screenshot above other windows.
        case pin
        case copyAndSave
        case record
        case toggleMoreMenu
        case toggleSensitivePanel
        /// Upload to this host, or to the default host when nil.
        case upload(UUID?)
        case toggleUploadMenu
        /// Answers the sensitive-information question: mosaic what is uncovered first, or upload as is.
        case confirmUpload(redact: Bool)
        case dismissUploadPrompt
        case openImageHostSettings
        case toggleToolbarPlacement
        case resetStyles
        /// The grip is dragged by `translation` since the drag began; `ended` when it is let go.
        case dragToolbar(CGSize, ended: Bool)
        /// Starts or leaves cropping.
        case crop
        case cropAspect(ScreenshotCropAspect)
        case applyCrop
        /// Back to the whole image.
        case resetCrop
        /// Back to the stitch panel the image came from.
        case back
        case replaceOriginal
        case addToStitch
        /// The leave card's "Keep editing".
        case dismissLeavePrompt
        /// The leave card's "Back to stitch" or "Discard".
        case confirmLeave

        var keepsTextEditing: Bool {
            switch self {
            case .size, .font, .textStyle, .color, .opacity, .styleChange, .toggleColorPanel: true
            default: false
            }
        }
    }

    var state = State()
    var onAction: ((Action) -> Void)?

    func perform(_ action: Action) {
        onAction?(action)
    }

    static func symbol(for tool: ScreenshotAnnotationTool) -> String {
        switch tool {
        case .rect: "rectangle"
        case .ellipse: "circle"
        case .line: "line.diagonal"
        case .arrow: "arrow.up.right"
        case .pen: "scribble"
        case .highlighter: "highlighter"
        case .text: "textformat"
        case .counter: "1.circle"
        case .callout: "text.bubble"
        case .mosaic: "checkerboard.rectangle"
        }
    }

    static func symbol(for effect: ScreenshotMosaic.Effect) -> String {
        switch effect {
        case .pixelate: "square.grid.3x3.fill"
        case .blur: "drop.fill"
        case .solid: "square.fill"
        }
    }

    static func symbol(for shape: ScreenshotAnnotationEditor.MosaicShape) -> String {
        switch shape {
        case .rect: "rectangle.dashed"
        case .ellipse: "circle.dashed"
        case .brush: "paintbrush.pointed"
        }
    }

    static func symbol(for fill: ScreenshotAnnotationStyle.Fill) -> String {
        switch fill {
        case .stroke: "square"
        case .soft: "square.lefthalf.filled"
        case .solid: "square.fill"
        }
    }

    static func symbol(for dash: ScreenshotAnnotationStyle.Dash) -> String {
        switch dash {
        case .solid: "minus"
        case .dashed: "ellipsis"
        }
    }

    static func symbol(for head: ScreenshotAnnotationStyle.ArrowHead) -> String {
        switch head {
        case .open: "arrow.right"
        case .filled: "arrowtriangle.right.fill"
        case .double: "arrow.left.and.right"
        }
    }

    static func symbol(for path: ScreenshotAnnotationStyle.ArrowPath) -> String {
        switch path {
        case .straight: "line.diagonal"
        case .curve: "arrow.turn.up.right"
        case .elbow: "arrow.turn.right.up"
        }
    }

    static func symbol(for anchor: ScreenshotAnnotationStyle.CalloutAnchor) -> String {
        switch anchor {
        case .dot: "smallcircle.filled.circle"
        case .arrow: "arrow.up.left"
        case .plain: "line.diagonal"
        }
    }

    static func symbol(for shape: ScreenshotAnnotationStyle.CounterShape) -> String {
        switch shape {
        case .circle: "circle.fill"
        case .bubble: "bubble.left.fill"
        }
    }

    /// How a counter labelled this way reads: "1 2 3" or "A B C".
    static func sample(for label: ScreenshotAnnotationStyle.CounterLabel) -> String {
        (1 ... 3).map { ScreenshotAnnotation.counterLabel($0, as: label) }.joined(separator: " ")
    }

    /// "Rectangle  R"
    static func help(for tool: ScreenshotAnnotationTool) -> String {
        "\(L("screenshot.tool.\(tool.rawValue)"))  \(tool.shortcut)"
    }

    /// "Red  1" for a preset, the hex value for a picked color.
    static func help(for color: ScreenshotAnnotationStyle.Color) -> String {
        guard let name = color.presetName,
              let index = ScreenshotAnnotationStyle.Color.presets.firstIndex(of: color) else { return color.hex }
        return "\(L("screenshot.color.\(name)"))  \((index + 1) % 10)"
    }

    /// The caption of the size slider: font size for text, size for counters, line width for the rest.
    static func sizeCaption(for tool: ScreenshotAnnotationTool) -> String {
        switch tool {
        case .text, .callout: L("screenshot.edit.fontSize")
        case .counter: L("screenshot.edit.counterSize")
        default: L("screenshot.edit.size")
        }
    }
}

/// Hosts the toolbar with room around it for its shadow; presses on that margin fall
/// through to the overlay, so the region's handles next to the toolbar still work.
final class ScreenshotToolbarHostingView: NSHostingView<AnyView> {
    var hitInset: CGFloat = 0
    /// The state the root view was built from.
    var shownState: ScreenshotEditorToolbarModel.State?

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = superview.map { convert(point, from: $0) } ?? point
        guard bounds.insetBy(dx: hitInset, dy: hitInset).contains(local) else { return nil }
        return super.hitTest(point)
    }
}

/// The editing toolbar under the region, styled like the launcher's glass controls.
// swiftlint:disable:next type_body_length
struct ScreenshotEditorToolbar: View {
    let state: ScreenshotEditorToolbarModel.State
    let perform: (ScreenshotEditorToolbarModel.Action) -> Void
    var isStitch = false
    @State private var showsShortcutHints = false
    @State private var availability = FeatureAvailability(defaults: .standard)

    private var followUps: [ScreenshotFollowUp] {
        ScreenshotFollowUp.allCases.filter { availability.screenshotDestination(for: $0) != nil }
    }

    static let barHeight: CGFloat = 38
    static let rowSpacing: CGFloat = 6
    static let sliderWidth: CGFloat = 96

    var body: some View {
        toolbar.onReceive(NotificationCenter.default.publisher(for: .featureAvailabilityDidChange)) { _ in
            availability = FeatureAvailability(defaults: .standard)
        }
    }

    private var toolbar: some View {
        VStack(alignment: .leading, spacing: Self.rowSpacing) {
            if let notice = state.backgroundNoticeKey {
                Label(L(notice), systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 11)
                    .frame(minWidth: 360, alignment: .leading)
                    .background(Color.red.opacity(0.92), in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.35)))
            }
            mainBar
            if state.isRemovingBackground {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(L("screenshot.background.processing"))
                        .font(.system(size: 12))
                }
                .padding(8)
                .background(glass(cornerRadius: 10))
            }
            if state.isCropping {
                cropBar
            } else if state.showsOptions {
                optionsBar
            }
            if state.showsOptions, state.showsColorPanel, !state.isCropping {
                colorPanel
            }
            if state.showsUploadMenu {
                uploadMenu
                    .fixedSize()
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            if let prompt = state.uploadPrompt {
                uploadPrompt(prompt)
                    .fixedSize()
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            if let prompt = state.leavePrompt {
                leavePrompt(prompt)
                    .fixedSize()
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            if state.showsMoreMenu {
                // As wide as its rows, under the More button at the right end.
                moreMenu
                    .fixedSize()
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .fixedSize()
        .background(AskLauncherCommandMonitor { showsShortcutHints = $0 })
    }

    var annotationToolButtons: some View {
        ForEach(ScreenshotAnnotationTool.allCases, id: \.self) { tool in
            let selected = state.tool == tool && !state.isCropping
            iconButton(ScreenshotEditorToolbarModel.symbol(for: tool),
                       help: ScreenshotEditorToolbarModel.help(for: tool),
                       shortcut: tool.shortcut, isOn: selected) { perform(.tool(tool)) }
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("screenshot.tool.\(tool.rawValue)")
        }
    }

    private var mainBar: some View {
        HStack(spacing: 2) {
            if state.showsBack {
                iconButton("chevron.left", help: "\(L("screenshot.edit.backToStitch"))  esc", shortcut: "esc") {
                    perform(.back)
                }
                .accessibilityIdentifier("screenshot.back")
                separator
            }
            if state.showsScrollCapture {
                iconButton("rectangle.expand.vertical", help: "\(L("screenshot.tool.scroll"))  S", shortcut: "S",
                           isEnabled: state.canScrollCapture) { perform(.scrollCapture) }
                iconButton("record.circle", help: L("recording.title"),
                           isEnabled: state.canScrollCapture) { perform(.record) }
                    .accessibilityLabel(L("recording.title"))
                    .accessibilityIdentifier("screenshot.record")
                separator
            }
            annotationToolButtons
            if state.showsCrop {
                iconButton("crop", help: "\(L("screenshot.edit.crop"))  X", shortcut: "X", isOn: state.isCropping) {
                    perform(.crop)
                }
                .accessibilityIdentifier("screenshot.crop")
            }
            separator
            iconButton("arrow.uturn.backward", help: "\(L("screenshot.edit.undo"))  ⌘Z", shortcut: "⌘Z",
                       isEnabled: state.canUndo) {
                perform(.undo)
            }
            iconButton("arrow.uturn.forward", help: "\(L("screenshot.edit.redo"))  ⇧⌘Z", shortcut: "⇧⌘Z",
                       isEnabled: state.canRedo) {
                perform(.redo)
            }
            separator
            if state.showsBackgroundRemoval {
                iconButton("wand.and.stars",
                           help: L(!state.supportsBackgroundRemoval ? "screenshot.background.unsupported" :
                                   state.isRemovingBackground ? "screenshot.background.cancel" :
                                   state.hasRemovedBackground ? "screenshot.background.restore" : "screenshot.background.remove"),
                           isOn: state.hasRemovedBackground || state.isRemovingBackground,
                           isEnabled: state.supportsBackgroundRemoval) { perform(.toggleBackgroundRemoval) }
                    .accessibilityLabel(L(state.hasRemovedBackground ? "screenshot.background.restore" : "screenshot.background.remove"))
                    .accessibilityIdentifier("screenshot.removeBackground")
            }
            iconButton("slider.horizontal.3", help: L("screenshot.beautify.title"), isOn: state.isBeautified) {
                perform(.beautify)
            }
            .accessibilityLabel(L("screenshot.beautify.title"))
            .accessibilityIdentifier("screenshot.beautify")
            if !followUps.isEmpty {
                separator
                ForEach(followUps, id: \.self) { followUp in
                    followUpButton(followUp)
                }
            }
            separator
            if state.showsPin {
                iconButton("pin", help: "\(L("screenshot.tool.pin"))  F", shortcut: "F") { perform(.pin) }
                    .accessibilityIdentifier("screenshot.pin")
            }
            iconButton("square.and.arrow.down",
                       help: "\(L(state.savesCopy ? "screenshot.edit.saveCopy" : "screenshot.edit.save"))  \(L("screenshot.key.space")) / ⌘S",
                       shortcut: "⌘S") { perform(.save) }
            uploadButton
            separator
            iconButton("ellipsis", help: L("screenshot.edit.more"), isOn: state.showsMoreMenu) {
                perform(.toggleMoreMenu)
            }
            .accessibilityIdentifier("screenshot.more")
            separator
            iconButton("xmark", help: state.showsBack ? "\(L("screenshot.edit.closeStitch"))  ⌘W"
                           : "\(L("screenshot.edit.cancel"))  esc",
                       shortcut: state.showsBack ? "⌘W" : "esc", tint: .red) {
                perform(.cancel)
            }
                .accessibilityLabel(L("screenshot.edit.cancel"))
                .accessibilityIdentifier("screenshot.cancel")
            iconButton("checkmark", help: "\(L("screenshot.edit.copy"))  ↩", shortcut: "↩", tint: .green) {
                perform(.copy)
            }
                .accessibilityLabel(L("screenshot.edit.copy"))
                .accessibilityIdentifier("screenshot.copy")
            if state.showsPin {
                grip
            }
        }
        .padding(4)
        .background(glass(cornerRadius: 12))
    }

    /// Drags the toolbar out of the way; the drag is measured on screen, so it holds while the toolbar moves.
    private var grip: some View {
        Image(systemName: "line.3.horizontal")
            .rotationEffect(.degrees(90))
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
            .frame(width: 16, height: 30)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { perform(.dragToolbar($0.translation, ended: false)) }
                .onEnded { perform(.dragToolbar($0.translation, ended: true)) })
            .screenshotTooltip(L("screenshot.edit.dragToolbar"))
            .accessibilityLabel(L("screenshot.edit.dragToolbar"))
    }

    /// Upload, with a narrow chevron beside it that lists the hosts.
    private var uploadButton: some View {
        HStack(spacing: 0) {
            iconButton("icloud.and.arrow.up", help: uploadHelp, shortcut: "U",
                       isOn: state.uploadPrompt != nil) { perform(.upload(nil)) }
                .accessibilityIdentifier("screenshot.upload")
            Button { perform(.toggleUploadMenu) } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(state.showsUploadMenu ? AskTheme.accent : Color.primary.opacity(0.6))
                    .frame(width: 14, height: 30)
                    .background(RoundedRectangle(cornerRadius: 6)
                        .fill(state.showsUploadMenu ? AskTheme.accentSoft : Color.clear))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .screenshotTooltip("\(L("screenshot.upload.choose"))  ⇧U")
            .accessibilityLabel(L("screenshot.upload.choose"))
            .accessibilityIdentifier("screenshot.uploadMenu")
        }
    }

    private var uploadHelp: String {
        guard let host = state.uploadTargets.first(where: \.isDefault) else {
            return "\(L("screenshot.upload.title"))  U"
        }
        return "\(L("screenshot.upload.to", host.name))  U"
    }

    /// The hosts, numbered 1–9, then a way to manage them.
    private var uploadMenu: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(L("screenshot.upload.menuTitle"))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.top, 3)
                .padding(.bottom, 2)
            ForEach(Array(state.uploadTargets.enumerated()), id: \.element.id) { index, target in
                Button { perform(.upload(target.id)) } label: {
                    HStack(spacing: 8) {
                        ImageHostProviderBadge(provider: target.provider, size: 18)
                        Text(target.name).font(.system(size: 12.5)).lineLimit(1).fixedSize()
                        if target.isDefault {
                            Text(L("screenshot.upload.default"))
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(AskTheme.accent)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(AskTheme.accentSoft))
                        }
                        Spacer(minLength: 12)
                        if index < 9 {
                            Text(verbatim: "\(index + 1)").font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                    }
                    .foregroundStyle(Color.primary.opacity(0.85))
                    .padding(.horizontal, 8)
                    .frame(height: 28)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("screenshot.upload.host.\(index + 1)")
            }
            Divider().padding(.vertical, 3)
            menuRow("gearshape", L("screenshot.upload.manage")) { perform(.openImageHostSettings) }
        }
        .padding(5)
        .frame(minWidth: 240, alignment: .leading)
        .background(glass(cornerRadius: 10))
    }

    /// Asked before an upload: add a host first, or mosaic what is still readable.
    private func uploadPrompt(_ prompt: ScreenshotUploadPrompt) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            switch prompt {
            case .noHost:
                Label(L("screenshot.upload.noHost.title"), systemImage: "icloud.and.arrow.up")
                    .font(.system(size: 13, weight: .semibold))
                Text(L("screenshot.upload.noHost.detail"))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .frame(width: 280, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Spacer()
                    promptButton(L("screenshot.upload.cancel")) { perform(.dismissUploadPrompt) }
                    promptButton(L("screenshot.upload.noHost.add"), primary: true) { perform(.openImageHostSettings) }
                        .accessibilityIdentifier("screenshot.upload.addHost")
                }
            case let .sensitive(count, _):
                Label(L("screenshot.upload.sensitive.title", count), systemImage: "exclamationmark.shield")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.orange)
                Text(L("screenshot.upload.sensitive.detail"))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .frame(width: 300, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    promptButton(L("screenshot.upload.cancel")) { perform(.dismissUploadPrompt) }
                    Spacer()
                    promptButton(L("screenshot.upload.sensitive.anyway")) { perform(.confirmUpload(redact: false)) }
                        .accessibilityIdentifier("screenshot.upload.anyway")
                    promptButton(L("screenshot.upload.sensitive.redact"), primary: true) {
                        perform(.confirmUpload(redact: true))
                    }
                    .accessibilityIdentifier("screenshot.upload.redact")
                }
            }
        }
        .padding(12)
        .background(glass(cornerRadius: 10))
    }

    /// Asked before leaving would drop the edits: going back to the stitch panel, or closing an opened image.
    private func leavePrompt(_ prompt: ScreenshotLeavePrompt) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(L("screenshot.leave.\(prompt.key).title"), systemImage: prompt == .back ? "chevron.left" : "xmark")
                .font(.system(size: 13, weight: .semibold))
            Text(L("screenshot.leave.\(prompt.key).detail"))
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .frame(width: 300, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                promptButton(L("screenshot.leave.keepEditing")) { perform(.dismissLeavePrompt) }
                    .accessibilityIdentifier("screenshot.leave.keepEditing")
                Spacer()
                switch prompt {
                case .back:
                    promptButton(L("screenshot.edit.copy")) { perform(.copy) }
                    promptButton(L("screenshot.edit.backToStitch"), primary: true) { perform(.confirmLeave) }
                        .accessibilityIdentifier("screenshot.leave.confirm")
                case let .close(savesCopy):
                    promptButton(L("screenshot.leave.discard")) { perform(.confirmLeave) }
                        .accessibilityIdentifier("screenshot.leave.confirm")
                    promptButton(L(savesCopy ? "screenshot.edit.saveCopy" : "screenshot.edit.copy"), primary: true) {
                        perform(savesCopy ? .save : .copy)
                    }
                }
            }
        }
        .padding(12)
        .background(glass(cornerRadius: 10))
    }

    private func promptButton(_ title: String, primary: Bool = false, action: @escaping () -> Void) -> some View {
        ScreenshotControls.promptButton(title, primary: primary, action: action)
    }

    /// Less used actions, as a short list under the toolbar.
    private var moreMenu: some View {
        VStack(alignment: .leading, spacing: 1) {
            if state.canReplaceOriginal {
                menuRow("arrow.triangle.2.circlepath", L("screenshot.more.replaceOriginal"), shortcut: "⌥⌘S") {
                    perform(.replaceOriginal)
                }
                .accessibilityIdentifier("screenshot.more.replaceOriginal")
            }
            menuRow("square.and.arrow.down.on.square", L("screenshot.more.copyAndSave"), shortcut: "⌥↩") {
                perform(.copyAndSave)
            }
            if state.canAddToStitch {
                menuRow("square.split.1x2", L("screenshot.more.addToStitch"), shortcut: "⌘J") {
                    perform(.addToStitch)
                }
                .accessibilityIdentifier("screenshot.more.addToStitch")
            }
            if state.canShowSensitivePanel {
                menuRow("checkmark.shield", L("screenshot.more.sensitive"),
                        shortcut: state.showsSensitivePanel ? "✓" : "") { perform(.toggleSensitivePanel) }
            }
            if state.showsPin {
                menuRow(state.prefersToolbarAbove ? "dock.arrow.down.rectangle" : "dock.arrow.up.rectangle",
                        L(state.prefersToolbarAbove ? "screenshot.more.toolbarBelow" : "screenshot.more.toolbarAbove"))
                {
                    perform(.toggleToolbarPlacement)
                }
            }
            menuRow("arrow.counterclockwise", L("screenshot.more.resetStyles")) { perform(.resetStyles) }
        }
        .padding(5)
        .frame(minWidth: 220, alignment: .leading)
        .background(glass(cornerRadius: 10))
    }

    private func menuRow(_ symbol: String, _ title: String, shortcut: String = "",
                         action: @escaping () -> Void) -> some View {
        ScreenshotControls.menuRow(symbol, title, shortcut: shortcut, action: action)
    }

    /// The crop tool's row: the aspect, a way back to the whole image, and how to finish.
    var cropBar: some View {
        HStack(spacing: 6) {
            segment {
                ForEach(ScreenshotCropAspect.allCases, id: \.self) { aspect in
                    textOption(L("screenshot.crop.aspect.\(aspect.rawValue)"), isOn: state.cropAspect == aspect) {
                        perform(.cropAspect(aspect))
                    }
                }
            }
            separator
            textOption(L("screenshot.crop.reset"), isOn: false) { perform(.resetCrop) }
            separator
            caption(L("screenshot.crop.hint"))
            promptButton(L("screenshot.crop.apply"), primary: true) { perform(.applyCrop) }
                .accessibilityIdentifier("screenshot.crop.apply")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(minHeight: Self.barHeight)
        .background(glass(cornerRadius: 10))
    }

    var optionsBar: some View {
        HStack(spacing: 6) {
            if state.showsColor {
                colorButton
                separator
            }
            styleOptions
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(glass(cornerRadius: 10))
    }

    @ViewBuilder
    private var styleOptions: some View {
        if state.showsMosaicOptions {
            mosaicOptions
            if let key = state.mosaicPreparation.noticeKey {
                Text(L(key)).font(.system(size: 10)).foregroundStyle(.secondary)
                    .frame(maxWidth: 150).fixedSize(horizontal: false, vertical: true)
            }
        } else if let tool = state.optionsTool {
            shapeOptions(for: tool)
            toolOptions(for: tool)
            sizeSlider(for: tool)
            if tool == .rect {
                slider(value: state.style.cornerRadius, in: ScreenshotAnnotationStyle.cornerRadiusRange,
                       caption: L("screenshot.edit.cornerRadius")) { perform(.cornerRadius($0.rounded())) }
            }
        }
    }

    var inspectorOptions: some View {
        VStack(alignment: .leading, spacing: 12) {
            if state.showsColor {
                caption(L("screenshot.edit.color"))
                Grid(horizontalSpacing: 8, verticalSpacing: 7) {
                    let palette = ScreenshotAnnotationStyle.Color.presets
                    ForEach(0..<2, id: \.self) { row in
                        GridRow {
                            ForEach(palette.dropFirst(row * 5).prefix(5), id: \.self) { swatch($0, diameter: 24) }
                        }
                    }
                }
                HStack(spacing: 4) {
                    ColorPicker(L("screenshot.edit.color"), selection: Binding(get: {
                        Color(cgColor: state.style.color.cgColor())
                    }, set: { color in
                        guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return }
                        perform(.color(.init(red: rgb.redComponent, green: rgb.greenComponent, blue: rgb.blueComponent)))
                    }), supportsOpacity: false)
                    .labelsHidden()
                    iconButton("eyedropper", help: L("screenshot.color.pick"), isOn: state.isPickingColor) {
                        perform(.pickColor)
                    }
                }
                if !state.recentColors.isEmpty {
                    caption(L("screenshot.color.recent"))
                    TFFlowLayout(spacing: 4) {
                        ForEach(state.recentColors, id: \.self) { swatch($0, diameter: 18) }
                    }
                }
                slider(value: state.style.opacity, in: ScreenshotAnnotationStyle.opacityRange,
                       step: 0.05, caption: L("screenshot.edit.opacity"),
                       label: "\(Int((state.style.opacity * 100).rounded()))%") { perform(.opacity($0)) }
            }
            TFFlowLayout(spacing: 6) { styleOptions }
        }
    }

    @ViewBuilder
    var stitchUploadPanel: some View {
        if let prompt = state.uploadPrompt {
            uploadPrompt(prompt)
        } else if state.showsUploadMenu {
            uploadMenu
        }
    }

    /// Fill and dash for shapes, dash for lines; nothing for the other tools.
    @ViewBuilder
    private func shapeOptions(for tool: ScreenshotAnnotationTool) -> some View {
        if tool == .rect || tool == .ellipse {
            segment {
                ForEach(ScreenshotAnnotationStyle.Fill.allCases, id: \.self) { fill in
                    optionButton(ScreenshotEditorToolbarModel.symbol(for: fill),
                                 help: L("screenshot.fill.\(fill.rawValue)"),
                                 isOn: state.style.fill == fill) { perform(.fill(fill)) }
                }
            }
        }
        if tool == .rect || tool == .ellipse || tool == .line {
            segment {
                ForEach(ScreenshotAnnotationStyle.Dash.allCases, id: \.self) { dash in
                    optionButton(ScreenshotEditorToolbarModel.symbol(for: dash),
                                 help: L("screenshot.dash.\(dash.rawValue)"),
                                 isOn: state.style.dash == dash) { perform(.dash(dash)) }
                }
            }
            separator
        }
    }

    /// Arrow heads and paths, pen smoothing, highlighter strokes, text fonts and counter labels.
    @ViewBuilder
    private func toolOptions(for tool: ScreenshotAnnotationTool) -> some View {
        let style = state.style
        switch tool {
        case .arrow:
            segment {
                ForEach(ScreenshotAnnotationStyle.ArrowHead.allCases, id: \.self) { head in
                    optionButton(ScreenshotEditorToolbarModel.symbol(for: head),
                                 help: L("screenshot.arrow.head.\(head.rawValue)"),
                                 isOn: style.arrowHead == head) { perform(.arrowHead(head)) }
                }
            }
            segment {
                ForEach(ScreenshotAnnotationStyle.ArrowPath.allCases, id: \.self) { path in
                    optionButton(ScreenshotEditorToolbarModel.symbol(for: path),
                                 help: L("screenshot.arrow.path.\(path.rawValue)"),
                                 isOn: style.arrowPath == path) { perform(.arrowPath(path)) }
                }
            }
            toggle(L("screenshot.arrow.outline"), isOn: style.outlined) { perform(.outlined(!style.outlined)) }
            separator
        case .pen:
            segment {
                textOption(L("screenshot.pen.smooth"), isOn: style.smoothed) { perform(.smoothed(true)) }
                textOption(L("screenshot.pen.raw"), isOn: !style.smoothed) { perform(.smoothed(false)) }
            }
            separator
        case .highlighter:
            segment {
                ForEach(ScreenshotAnnotationStyle.HighlighterMode.allCases, id: \.self) { mode in
                    textOption(L("screenshot.highlighter.\(mode.rawValue)"), isOn: style.highlighterMode == mode) {
                        perform(.highlighterMode(mode))
                    }
                }
            }
            segment {
                ForEach(ScreenshotAnnotationStyle.HighlighterTip.allCases, id: \.self) { tip in
                    textOption(L("screenshot.highlighter.tip.\(tip.rawValue)"), isOn: style.highlighterTip == tip) {
                        perform(.highlighterTip(tip))
                    }
                }
            }
            separator
        case .callout:
            caption(L("screenshot.callout.anchor"))
            segment {
                ForEach(ScreenshotAnnotationStyle.CalloutAnchor.allCases, id: \.self) { anchor in
                    optionButton(ScreenshotEditorToolbarModel.symbol(for: anchor),
                                 help: L("screenshot.callout.anchor.\(anchor.rawValue)"),
                                 isOn: style.calloutAnchor == anchor) { perform(.calloutAnchor(anchor)) }
                }
            }
            segment {
                ForEach(ScreenshotAnnotationStyle.TextStyle.allCases, id: \.self) { textStyle in
                    textStyleButton(textStyle, isOn: style.textStyle == textStyle)
                }
            }
            separator
        case .text:
            segment {
                ForEach(ScreenshotAnnotationStyle.TextFont.allCases, id: \.self) { font in
                    fontButton(font, isOn: style.font == font)
                }
            }
            segment {
                ForEach(ScreenshotAnnotationStyle.TextStyle.allCases, id: \.self) { textStyle in
                    textStyleButton(textStyle, isOn: style.textStyle == textStyle)
                }
            }
            separator
        case .counter:
            segment {
                ForEach(ScreenshotAnnotationStyle.CounterLabel.allCases, id: \.self) { label in
                    textOption(ScreenshotEditorToolbarModel.sample(for: label), isOn: style.counterLabel == label) {
                        perform(.counterLabel(label))
                    }
                }
            }
            segment {
                ForEach(ScreenshotAnnotationStyle.CounterShape.allCases, id: \.self) { shape in
                    optionButton(ScreenshotEditorToolbarModel.symbol(for: shape),
                                 help: L("screenshot.counter.shape.\(shape.rawValue)"),
                                 isOn: style.counterShape == shape) { perform(.counterShape(shape)) }
                }
            }
            counterStepper
            separator
        default:
            EmptyView()
        }
    }

    /// The first counter's number (or letter), one up or down.
    private var counterStepper: some View {
        let range = ScreenshotAnnotationStyle.counterStartRange
        return HStack(spacing: 2) {
            caption(L("screenshot.counter.start"))
            optionButton("minus", help: L("screenshot.counter.start"), isOn: false) {
                perform(.counterStart(state.counterStart - 1))
            }
            .disabled(state.counterStart <= range.lowerBound)
            Text(ScreenshotAnnotation.counterLabel(state.counterStart, as: state.style.counterLabel))
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .frame(minWidth: 20)
            optionButton("plus", help: L("screenshot.counter.start"), isOn: false) {
                perform(.counterStart(state.counterStart + 1))
            }
            .disabled(state.counterStart >= range.upperBound)
        }
    }

    private func fontButton(_ font: ScreenshotAnnotationStyle.TextFont, isOn: Bool) -> some View {
        Button { perform(.font(font)) } label: {
            Text("Aa")
                .font(Font(ScreenshotAnnotation.font(size: 12, family: font) as CTFont))
                .foregroundStyle(isOn ? AskTheme.accent : Color.secondary)
                .frame(width: 26, height: 22)
                .background(RoundedRectangle(cornerRadius: 6).fill(isOn ? AskTheme.accentSoft : Color.clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .screenshotTooltip(L("screenshot.text.font.\(font.rawValue)"))
        .accessibilityLabel(L("screenshot.text.font.\(font.rawValue)"))
    }

    private func textStyleButton(_ textStyle: ScreenshotAnnotationStyle.TextStyle, isOn: Bool) -> some View {
        Button { perform(.textStyle(textStyle)) } label: {
            Group {
                switch textStyle {
                case .plain:
                    Text("Aa").foregroundStyle(isOn ? AskTheme.accent : Color.secondary)
                case .background:
                    Text("Aa").foregroundStyle(Color(nsColor: .windowBackgroundColor))
                        .padding(.horizontal, 3)
                        .background(RoundedRectangle(cornerRadius: 3).fill(isOn ? AskTheme.accent : Color.secondary))
                case .outline:
                    Text("Aa").foregroundStyle(isOn ? AskTheme.accent : Color.secondary)
                        .padding(.horizontal, 2)
                        .overlay(RoundedRectangle(cornerRadius: 3)
                            .strokeBorder(isOn ? AskTheme.accent : Color.secondary, lineWidth: 1))
                }
            }
            .font(.system(size: 11, weight: .bold))
            .frame(width: 28, height: 22)
            .background(RoundedRectangle(cornerRadius: 6).fill(isOn ? AskTheme.accentSoft : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .screenshotTooltip(L("screenshot.text.style.\(textStyle.rawValue)"))
        .accessibilityLabel(L("screenshot.text.style.\(textStyle.rawValue)"))
    }

    private func textOption(_ title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        ScreenshotControls.textOption(title, isOn: isOn, action: action)
    }

    private func toggle(_ title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        ScreenshotControls.toggle(title, isOn: isOn, action: action)
    }

    @ViewBuilder
    private var mosaicOptions: some View {
        ForEach(ScreenshotAnnotationEditor.MosaicShape.allCases, id: \.self) { shape in
            optionButton(ScreenshotEditorToolbarModel.symbol(for: shape),
                         help: L("screenshot.mosaic.shape.\(shape.rawValue)"),
                         isOn: state.mosaicShape == shape) { perform(.mosaicShape(shape)) }
        }
        if state.mosaicShape != .brush {
            caption(L("screenshot.mosaic.scope"))
            segment {
                ForEach(ScreenshotMosaic.Scope.allCases, id: \.self) { scope in
                    textOption(L("screenshot.mosaic.scope.\(scope.rawValue)"), isOn: state.mosaicScope == scope) {
                        perform(.mosaicScope(scope))
                    }
                }
            }
        }
        separator
        ForEach(ScreenshotMosaic.Effect.allCases, id: \.self) { effect in
            optionButton(ScreenshotEditorToolbarModel.symbol(for: effect),
                         help: L("screenshot.mosaic.effect.\(effect.rawValue)"),
                         isOn: state.mosaicEffect == effect) { perform(.mosaicEffect(effect)) }
        }
        separator
        caption(L("screenshot.mosaic.strength"))
        ForEach(ScreenshotMosaic.Strength.allCases, id: \.self) { strength in
            strengthButton(strength)
        }
        if state.mosaicShape == .brush {
            separator
            sizeSlider(for: .mosaic)
        }
    }

    private func sizeSlider(for tool: ScreenshotAnnotationTool) -> some View {
        slider(value: state.size, in: tool.sizeRange,
               caption: ScreenshotEditorToolbarModel.sizeCaption(for: tool)) { perform(.size($0.rounded())) }
    }

    /// The color button: the current color, with a ring while the panel is open.
    private var colorButton: some View {
        let isOn = state.showsColorPanel
        return Button { perform(.toggleColorPanel) } label: {
            Circle()
                .fill(Color(cgColor: state.style.color.cgColor()))
                .overlay(Circle().strokeBorder(Color.black.opacity(0.2), lineWidth: 1))
                .frame(width: 18, height: 18)
                .padding(2)
                .overlay(Circle().strokeBorder(isOn ? AskTheme.accent : Color.primary.opacity(0.25), lineWidth: 2))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .screenshotTooltip(L("screenshot.edit.color"))
        .accessibilityLabel(L("screenshot.edit.color"))
        .accessibilityIdentifier("screenshot.color.button")
    }

    /// The presets (1–0), the colors used lately, the eyedropper and the opacity.
    private var colorPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                ForEach(Array(ScreenshotAnnotationStyle.Color.presets.enumerated()), id: \.offset) { _, color in
                    swatch(color, diameter: 18)
                }
            }
            HStack(spacing: 6) {
                caption(L("screenshot.color.recent"))
                if state.recentColors.isEmpty {
                    caption("—")
                }
                ForEach(Array(state.recentColors.enumerated()), id: \.offset) { _, color in
                    swatch(color, diameter: 14)
                }
                Spacer(minLength: 8)
                Button { perform(.pickColor) } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "eyedropper").font(.system(size: 11, weight: .medium))
                        Text(L("screenshot.color.pick")).font(.system(size: 12)).lineLimit(1).fixedSize()
                    }
                    .foregroundStyle(state.isPickingColor ? AskTheme.accent : Color.primary.opacity(0.75))
                    .padding(.horizontal, 7)
                    .frame(height: 22)
                    .background(RoundedRectangle(cornerRadius: 6)
                        .fill(state.isPickingColor ? AskTheme.accentSoft : AskTheme.pressFill))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("screenshot.color.pick")
            }
            slider(value: state.style.opacity, in: ScreenshotAnnotationStyle.opacityRange,
                   step: 0.05, caption: L("screenshot.edit.opacity"), label: "\(Int((state.style.opacity * 100).rounded()))%") {
                perform(.opacity(($0 * 20).rounded() / 20))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(glass(cornerRadius: 10))
    }

    private func swatch(_ color: ScreenshotAnnotationStyle.Color, diameter: CGFloat) -> some View {
        let isOn = state.style.color == color
        return Button { perform(.color(color)) } label: {
            let shape = RoundedRectangle(cornerRadius: isStitch ? 5 : diameter / 2)
            shape.fill(Color(cgColor: color.cgColor()))
                .overlay(shape.strokeBorder(Color.black.opacity(0.2), lineWidth: 1))
                .overlay {
                    if isStitch, isOn {
                        Image(systemName: "checkmark").font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Color(cgColor: color.contrastingTextColor))
                    }
                }
                .frame(width: diameter, height: diameter)
                .padding(2)
                .overlay(shape.strokeBorder(isOn ? Color.primary : Color.clear, lineWidth: 2))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .screenshotTooltip(ScreenshotEditorToolbarModel.help(for: color))
        .modifier(EditorShortcutHint(key: ScreenshotAnnotationStyle.Color.presets.firstIndex(of: color)
            .map { String(($0 + 1) % 10) }, visible: showsShortcutHints))
        .accessibilityLabel(ScreenshotEditorToolbarModel.help(for: color))
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    /// A compact slider with its caption and value; a drag reports its start and end, so it undoes in one step.
    private func slider(value: CGFloat, in range: ClosedRange<CGFloat>, step: Double = 1,
                        caption text: String, label: String? = nil,
                        set: @escaping (CGFloat) -> Void) -> some View {
        HStack(spacing: 5) {
            caption(text)
            Slider(value: Binding(get: { Double(value) }, set: { set(CGFloat($0)) }),
                   in: Double(range.lowerBound) ... Double(range.upperBound), step: step) { editing in
                perform(.styleChange(began: editing))
            }
            .accessibilityLabel(text)
            .controlSize(.mini)
            .frame(width: Self.sliderWidth)
            Text(label ?? "\(Int(value.rounded()))")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 24, alignment: .leading)
        }
    }

    private func segment(@ViewBuilder _ content: () -> some View) -> some View {
        ScreenshotControls.segment(content)
    }

    private func strengthButton(_ strength: ScreenshotMosaic.Strength) -> some View {
        let isOn = state.mosaicStrength == strength
        return Button { perform(.mosaicStrength(strength)) } label: {
            Text(L("screenshot.mosaic.strength.\(["low", "medium", "high"][strength.rawValue])"))
                .font(.system(size: 12, weight: isOn ? .semibold : .regular))
                .lineLimit(1).fixedSize()
                .foregroundStyle(isOn ? AskTheme.accent : Color.secondary)
                .padding(.horizontal, 7)
                .frame(height: 22)
                .background(RoundedRectangle(cornerRadius: 6).fill(isOn ? AskTheme.accentSoft : Color.clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func iconButton(_ symbol: String, help: String, shortcut: String? = nil,
                            isOn: Bool = false, isEnabled: Bool = true,
                            tint: Color? = nil,
                            action: @escaping () -> Void) -> some View {
        ScreenshotControls.iconButton(symbol, help: help, isOn: isOn, isEnabled: isEnabled, tint: tint,
                                      iconSize: isStitch ? 16 : 14, action: action)
            .modifier(EditorShortcutHint(key: isEnabled ? shortcut : nil, visible: showsShortcutHints))
            .accessibilityLabel(help)
    }

    /// All follow-ups use compact icons; their localized names remain available to assistive technology.
    private func followUpButton(_ followUp: ScreenshotFollowUp) -> some View {
        iconButton(followUp.symbol, help: followUp.title,
                   tint: followUp == .askAI ? StudioTheme.aiIcon : nil) { perform(.followUp(followUp)) }
            .accessibilityLabel(followUp.title)
            .accessibilityIdentifier("screenshot.followUp.\(followUp.rawValue)")
    }

    private func optionButton(_ symbol: String, help: String, isOn: Bool,
                              action: @escaping () -> Void) -> some View {
        ScreenshotControls.optionButton(symbol, help: help, isOn: isOn, action: action)
    }

    private func caption(_ text: String) -> some View {
        ScreenshotControls.caption(text)
    }

    @ViewBuilder
    private var separator: some View {
        if !isStitch { ScreenshotControls.separator }
    }

    private func glass(cornerRadius: CGFloat) -> some View {
        Color.clear.screenshotSurface(corner: cornerRadius)
    }
}
