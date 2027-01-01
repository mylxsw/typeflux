import SwiftUI
import UniformTypeIdentifiers

/// The stitch window. First the images are picked (`ScreenshotStitchPickView`), then joined: both stages have the
/// images on the left, a large picture in the middle and the actions below, and joining adds the options on the
/// right.
struct ScreenshotStitchView: View {
    enum Action: Equatable {
        case copy, save, capture, addFiles, cancel
        /// "Add Images": pick images again, with those in the strip picked.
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

    @Environment(\.interfaceStyle) private var interfaceStyle
    @ObservedObject var model: ScreenshotStitchModel
    @ObservedObject var picker: ScreenshotStitchPicker
    @ObservedObject private var markup: ScreenshotStitchAnnotationSession
    /// Fixed size for snapshots; `nil` fills the resizable panel.
    var panelSize: CGSize? = Self.size
    let perform: (Action) -> Void

    @State private var isDropTargeted = false
    @State private var showsMore = false
    @State private var availability = FeatureAvailability(defaults: .standard)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(model: ScreenshotStitchModel, picker: ScreenshotStitchPicker, panelSize: CGSize? = Self.size,
         perform: @escaping (Action) -> Void) {
        self.model = model
        self.picker = picker
        self.panelSize = panelSize
        self.perform = perform
        markup = model.markup
    }
    @FocusState private var canvasField: ScreenshotStitchCanvasFields.Field?

    /// The window's own background in classic style.
    static let classicBackground = StudioTheme.dynamic(light: StudioTheme.rgb(0xF6F7FA),
                                                       dark: NSColor(white: 0.075, alpha: 1))

    var body: some View {
        GeometryReader { geometry in
            let metrics = ScreenshotStitchMetrics(windowWidth: geometry.size.width)
            VStack(spacing: 0) {
                header(metrics)
                if picker.isActive {
                    ScreenshotStitchPickView(picker: picker, metrics: metrics, perform: perform)
                } else {
                    workspace(metrics)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .featureAvailabilityDidChange)) { _ in
            availability = FeatureAvailability(defaults: .standard)
        }
        // Nothing under the quick look takes the mouse.
        .allowsHitTesting(!picker.isQuickLooking && !markup.asksToClose)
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
                RoundedRectangle(cornerRadius: TFMetrics.cardCornerRadius)
                    .strokeBorder(TFColors.accent, lineWidth: 2).padding(6)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            Self.loadURLs(from: providers) { perform(.drop($0)) }
            return true
        }
        .foregroundStyle(TFColors.textPrimary)
        .background(shortcuts)
        .overlay(alignment: .topTrailing) {
            if !picker.isActive, let state = markup.sensitivePanel {
                ScreenshotSensitiveInfoPanel(state: state, perform: markup.performSensitive)
                    .padding(.top, ScreenshotStitchMetrics.headerHeight + 8)
                    .padding(.trailing, 8)
            }
        }
        .overlay {
            if markup.asksToClose {
                ZStack {
                    Color.black.opacity(0.28)
                    VStack(spacing: 10) {
                        Text(L("screenshot.leave.close.title")).font(.system(size: 13, weight: .semibold))
                            .accessibilityAddTraits(.isHeader)
                        Text(L("screenshot.leave.close.detail")).font(.system(size: 12))
                            .foregroundStyle(TFColors.textSecondary)
                            .multilineTextAlignment(.center)
                        HStack(spacing: 8) {
                            ScreenshotControls.promptButton(L("screenshot.leave.discard")) {
                                markup.answerClose(discard: true)
                            }
                            .accessibilityIdentifier("screenshot.leave.confirm")
                            ScreenshotControls.promptButton(L("screenshot.leave.keepEditing"), primary: true) {
                                markup.answerClose(discard: false)
                            }
                            .accessibilityIdentifier("screenshot.leave.keepEditing")
                        }
                        .padding(.top, 4)
                    }
                    .padding(16)
                    .frame(width: 324)
                    .screenshotSurface(corner: 14)
                    .accessibilityElement(children: .contain)
                }
            }
        }
        .onChange(of: model.preview.map { ObjectIdentifier($0.image) }) { _ in
            if let preview = model.preview { markup.updatePreview(preview) }
        }
        .onChange(of: model.isEmpty) { empty in
            if empty { markup.leaveEmptyCanvas() }
        }
        .onChange(of: markup.isAnnotating) { _ in
            canvasField = nil
        }
        // Selecting an image ends typing, so ⌫ takes out the image.
        .onChange(of: model.selection) { _ in canvasField = nil }
    }

    private func workspace(_ metrics: ScreenshotStitchMetrics) -> some View {
        ScreenshotStitchSkeleton(metrics: metrics) {
            ScreenshotStitchStrip(model: model, metrics: metrics) { perform(.pick) }
        } center: {
            Group {
                if markup.isAnnotating || markup.isCropping {
                    ScreenshotStitchMarkupPreview(model: model, markup: markup)
                } else {
                    ScreenshotStitchPreview(model: model, focus: $canvasField) { perform(.pick) }
                }
            }
            .transition(.opacity)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.14), value: markup.isAnnotating)
        } inspector: {
            ScreenshotStitchMarkupInspector(model: model, markup: markup, metrics: metrics)
        } footer: {
            actions
        }
    }

    // MARK: Header

    private func header(_ metrics: ScreenshotStitchMetrics) -> some View {
        HStack(spacing: 8) {
            Text(L("screenshot.stitch.title")).font(.system(size: 13, weight: .semibold))
            let count = picker.isActive ? picker.picked.count : model.items.count
            if count > 0 {
                Text(L("screenshot.stitch.count", count))
                    .font(.system(size: 13)).foregroundStyle(TFColors.textTertiary)
                    .accessibilityIdentifier("screenshot.stitch.count")
                    .layoutPriority(-1)
            }
            Spacer(minLength: 4)
            if !picker.isActive {
                if metrics.isNarrow { annotationTools }
                historyButton(redo: false)
                historyButton(redo: true)
            }
        }
        .lineLimit(1)
        .padding(.leading, ScreenshotStitchMetrics.titleInset)
        .padding(.trailing, 14)
        .frame(height: ScreenshotStitchMetrics.headerHeight)
        .background(AskWindowDragArea(handlers: AskWindowDragHandlers(doubleClick: { window in
            window.performZoom(nil)
        })))
        .overlay {
            if !picker.isActive, !metrics.isNarrow { annotationTools }
        }
        .overlay(alignment: .bottom) { ScreenshotStitchSeparator() }
    }

    private var annotationTools: some View {
        HStack(spacing: 2) {
            ScreenshotEditorToolbar(state: markup.state, perform: markup.perform, isStitch: true).annotationToolButtons
            ScreenshotStitchSeparator(axis: .vertical).frame(height: 18).padding(.horizontal, 5)
            ScreenshotControls.iconButton("crop", help: "\(L("screenshot.edit.crop"))  X", isOn: markup.isCropping, iconSize: 16) {
                markup.perform(.crop)
            }
            .accessibilityLabel("\(L("screenshot.edit.crop"))  X")
            .accessibilityIdentifier("screenshot.crop")
            .accessibilityAddTraits(markup.isCropping ? .isSelected : [])
        }
        .disabled(model.isEmpty)
    }

    private func historyButton(redo: Bool) -> some View {
        let label = redo ? model.redoLabel : model.undoLabel
        let title = L(redo ? "screenshot.edit.redo" : "screenshot.edit.undo")
        let help = label.map { "\(title) \(L($0))" } ?? title
        return ScreenshotControls.iconButton(redo ? "arrow.uturn.forward" : "arrow.uturn.backward",
                                             help: "\(help)  \(redo ? "⇧⌘Z" : "⌘Z")",
                                             isEnabled: label != nil && !markup.isCropping, iconSize: 16) {
            markup.perform(redo ? .redo : .undo)
        }
        .accessibilityLabel(help)
        .accessibilityIdentifier(redo ? "screenshot.stitch.redo" : "screenshot.stitch.undo")
    }

    // MARK: Actions

    @ViewBuilder
    private var actions: some View {
        TFButton(title: L("screenshot.beautify.reset"), systemImage: "arrow.counterclockwise", kind: .plain) {
            model.reset()
        }
        .padding(.leading, -6)
        .accessibilityIdentifier("screenshot.stitch.reset")
        Spacer()
        TFButton(title: L("screenshot.edit.more"), systemImage: "ellipsis", iconOnly: true) { showsMore.toggle() }
            .accessibilityIdentifier("screenshot.stitch.more")
            .disabled(model.isEmpty)
            .popover(isPresented: $showsMore, arrowEdge: .top) { moreMenu }
            .popover(isPresented: Binding(get: { markup.state.showsUploadMenu || markup.state.uploadPrompt != nil },
                                          set: { if !$0 { markup.perform(.dismissUploadPrompt) } }), arrowEdge: .top) {
                ScreenshotEditorToolbar(state: markup.state, perform: markup.perform, isStitch: true).stitchUploadPanel
                    .padding(4)
            }
        TFButton(title: L("screenshot.stitch.save"), systemImage: "arrow.down.to.line", shortcutHint: "⌘S") {
            perform(.save)
        }
        .keyboardShortcut("s", modifiers: .command)
        .disabled(!model.canExport)
        .accessibilityIdentifier("screenshot.stitch.save")
        TFButton(title: L("screenshot.stitch.copy"), systemImage: "checkmark", kind: .primary, shortcutHint: markup.isAnnotating && markup.editor.selectedID != nil ? "↩" : "⌘C") {
            perform(.copy)
        }
        .disabled(!model.canExport)
        .accessibilityIdentifier("screenshot.stitch.copy")
    }

    private var moreMenu: some View {
        VStack(spacing: 1) {
            moreRow("square.and.arrow.up", L("screenshot.upload.title"), action: .toggleUploadMenu)
            moreRow("square.and.arrow.down.on.square", L("screenshot.more.copyAndSave"), action: .copyAndSave)
            let followUps = ScreenshotFollowUp.allCases.filter { availability.screenshotDestination(for: $0) != nil }
            ForEach(followUps, id: \.rawValue) { followUp in
                moreRow(followUp.symbol, followUp.title, action: .followUp(followUp))
            }
            moreRow("checkmark.shield", L("screenshot.more.sensitive"), action: .toggleSensitivePanel)
            moreRow("arrow.counterclockwise", L("screenshot.more.resetStyles"), action: .resetStyles)
        }
        .frame(minWidth: 208)
        .padding(5)
    }

    private func moreRow(_ icon: String, _ title: String, action: ScreenshotEditorToolbarModel.Action) -> some View {
        ScreenshotControls.menuRow(icon, title) {
            showsMore = false
            markup.perform(action)
        }
    }

    private var shortcuts: some View {
        ZStack {
            if !picker.isActive, canvasField == nil, !markup.isAnnotating, !markup.isCropping {
                Button("") { model.removeSelected() }.keyboardShortcut(.delete, modifiers: [])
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
