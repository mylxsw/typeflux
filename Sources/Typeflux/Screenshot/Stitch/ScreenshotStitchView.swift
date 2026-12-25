import SwiftUI
import UniformTypeIdentifiers

/// The stitch window. First the images are picked (`ScreenshotStitchPickView`), then joined: both stages have the
/// images on the left, a large picture in the middle and the actions below, and joining adds the options on the
/// right.
struct ScreenshotStitchView: View {
    enum Action: Equatable {
        case copy, save, annotate, capture, addFiles, cancel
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
    /// Fixed size for snapshots; `nil` fills the resizable panel.
    var panelSize: CGSize? = Self.size
    let perform: (Action) -> Void

    @State private var isDropTargeted = false
    @FocusState private var canvasField: ScreenshotStitchCanvasFields.Field?

    /// The window's own background in classic style.
    static let classicBackground = StudioTheme.dynamic(light: StudioTheme.rgb(0xF6F7FA),
                                                       dark: NSColor(white: 0.075, alpha: 1))

    var body: some View {
        GeometryReader { geometry in
            let metrics = ScreenshotStitchMetrics(windowWidth: geometry.size.width)
            VStack(spacing: 0) {
                header
                if picker.isActive {
                    ScreenshotStitchPickView(picker: picker, metrics: metrics, perform: perform)
                } else {
                    workspace(metrics)
                }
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
        // Selecting an image ends typing, so ⌫ takes out the image.
        .onChange(of: model.selection) { _ in canvasField = nil }
    }

    private func workspace(_ metrics: ScreenshotStitchMetrics) -> some View {
        ScreenshotStitchSkeleton(metrics: metrics) {
            ScreenshotStitchStrip(model: model, metrics: metrics) { perform(.pick) }
        } center: {
            ScreenshotStitchPreview(model: model, focus: $canvasField) { perform(.pick) }
        } inspector: {
            ScreenshotStitchInspector(model: model, metrics: metrics)
        } footer: {
            actions
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            Text(L("screenshot.stitch.title")).font(.system(size: 13, weight: .semibold))
            let count = picker.isActive ? picker.picked.count : model.items.count
            if count > 0 {
                Text(L("screenshot.stitch.count", count))
                    .font(.system(size: 13)).foregroundStyle(TFColors.textTertiary)
                    .accessibilityIdentifier("screenshot.stitch.count")
            }
            Spacer()
            if !picker.isActive {
                TFButton(title: "\(L("screenshot.edit.undo"))  ⌘Z", systemImage: "arrow.uturn.backward", kind: .plain,
                         iconOnly: true) { model.undo() }
                    .disabled(!model.canUndo)
                    .accessibilityIdentifier("screenshot.stitch.undo")
                TFButton(title: "\(L("screenshot.edit.redo"))  ⇧⌘Z", systemImage: "arrow.uturn.forward", kind: .plain,
                         iconOnly: true) { model.redo() }
                    .disabled(!model.canRedo)
                    .accessibilityIdentifier("screenshot.stitch.redo")
            }
        }
        .lineLimit(1)
        .padding(.leading, ScreenshotStitchMetrics.titleInset)
        .padding(.trailing, 14)
        .frame(height: ScreenshotStitchMetrics.headerHeight)
        // Its empty space moves the panel; the buttons on it still take clicks.
        .background(AskWindowDragArea(handlers: AskWindowDragHandlers()))
        .overlay(alignment: .bottom) { ScreenshotStitchSeparator() }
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
        TFButton(title: L("screenshot.stitch.annotate"), systemImage: "pencil", shortcutHint: "⌘E") {
            perform(.annotate)
        }
        .keyboardShortcut("e", modifiers: .command)
        .disabled(!model.canExport)
        .accessibilityIdentifier("screenshot.stitch.annotate")
        TFButton(title: L("screenshot.stitch.save"), systemImage: "arrow.down.to.line", shortcutHint: "⌘S") {
            perform(.save)
        }
        .keyboardShortcut("s", modifiers: .command)
        .disabled(!model.canExport)
        .accessibilityIdentifier("screenshot.stitch.save")
        TFButton(title: L("screenshot.stitch.copy"), systemImage: "checkmark", kind: .primary, shortcutHint: "⌘C") {
            perform(.copy)
        }
        .keyboardShortcut(canvasField == nil ? .defaultAction : nil)
        .disabled(!model.canExport)
        .accessibilityIdentifier("screenshot.stitch.copy")
    }

    /// Keys without a visible button: ⌘C copies, ⌫ takes out the selected image, esc lets go of it and then leaves,
    /// ⌘N captures, ⌘O adds files. While a size is typed, the editing keys belong to its field.
    private var shortcuts: some View {
        ZStack {
            if !picker.isActive, canvasField == nil {
                Button("") { perform(.copy) }.keyboardShortcut("c", modifiers: .command).disabled(!model.canExport)
                Button("") { model.removeSelected() }.keyboardShortcut(.delete, modifiers: [])
                Button("") { model.undo() }.keyboardShortcut("z", modifiers: .command)
                Button("") { model.redo() }.keyboardShortcut("z", modifiers: [.command, .shift])
                Button("") {
                    if model.selection != nil { model.selection = nil } else { perform(.cancel) }
                }
                .keyboardShortcut(.cancelAction)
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
