import AppKit
import SwiftUI

/// Keeps a document smaller than the visible area in its middle instead of its corner.
final class ScreenshotCenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        guard let document = documentView?.frame else { return rect }
        if rect.width > document.width { rect.origin.x = (document.width - rect.width) / 2 }
        if rect.height > document.height { rect.origin.y = (document.height - rect.height) / 2 }
        return rect
    }
}

/// The long image editor on one display: the image fitted to the width in a scroll view that
/// zooms (⌘+ / ⌘− / ⌘0), a minimap beside it that jumps on click, the size and zoom above it and
/// the annotation toolbar below it.
@MainActor
final class ScreenshotLongImageEditorView: NSView {
    static let sideMargin: CGFloat = 48
    static let topMargin: CGFloat = 28
    static let gap: CGFloat = 12
    static let infoHeight: CGFloat = 20
    /// Room for the toolbar's two rows under the image.
    static let toolbarRoom: CGFloat = 96
    static let maxMagnification: CGFloat = 4
    static let zoomFactor: CGFloat = 1.25

    let canvas: ScreenshotLongImageCanvas
    let scrollView = TFOverlayScrollView()
    let minimap = ScreenshotLongImageMinimapView()
    private let info = NSTextField(labelWithString: "")
    private(set) var toolbar: ScreenshotToolbarHostingView?
    private var hasFitted = false

    init(frame: CGRect, canvas: ScreenshotLongImageCanvas) {
        self.canvas = canvas
        super.init(frame: frame)
        let clip = ScreenshotCenteringClipView()
        clip.drawsBackground = false
        clip.postsBoundsChangedNotifications = true
        scrollView.contentView = clip
        scrollView.documentView = canvas
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.allowsMagnification = true
        scrollView.maxMagnification = Self.maxMagnification
        addSubview(scrollView)
        minimap.setImage(canvas.image, pointSize: canvas.bounds.size)
        minimap.onJump = { [weak self] point in self?.show(centeredAt: point) }
        addSubview(minimap)
        info.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        info.textColor = NSColor.white.withAlphaComponent(0.8)
        addSubview(info)
        NotificationCenter.default.addObserver(self, selector: #selector(visibleAreaChanged),
                                               name: NSView.boundsDidChangeNotification, object: clip)
        canvas.onChange = { [weak self] in self?.refreshToolbar() }
        if canvas.options.canReplaceOriginal {
            canvas.installCounterNotes(in: self) { [weak self] in self?.layoutCounterNotes() }
        }
        refreshToolbar()
        layOut()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { canvas.isExportInProgress }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return canvas.isExportInProgress ? self : hit
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        !canvas.isExportInProgress && super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if !canvas.isExportInProgress { super.keyDown(with: event) }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.62).setFill()
        dirtyRect.fill()
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        layOut()
    }

    // MARK: Layout

    /// Where the scroll view goes: under the size line, left of the minimap (and of the sensitive
    /// information panel, `sidePanel` wide, when it shows), above the toolbar.
    static func scrollFrame(in bounds: CGRect, sidePanel: CGFloat = 0) -> CGRect {
        let top = bounds.minY + topMargin + infoHeight + 6
        let bottom = bounds.maxY - toolbarRoom
        let side = sidePanel > 0 ? sidePanel + gap : 0
        let width = bounds.width - sideMargin * 2 - ScreenshotLongImageMinimapView.width - gap - side
        return CGRect(x: bounds.minX + sideMargin, y: top, width: max(width, 1), height: max(bottom - top, 1))
    }

    /// The sensitive information panel's width while it shows.
    private var sidePanelWidth: CGFloat {
        canvas.sensitiveInfo.host?.isHidden == false ? ScreenshotSensitiveInfoPanel.width : 0
    }

    private func layOut() {
        let frame = Self.scrollFrame(in: bounds, sidePanel: sidePanelWidth)
        scrollView.frame = frame
        minimap.frame = CGRect(x: frame.maxX + Self.gap, y: frame.minY, width: ScreenshotLongImageMinimapView.width,
                               height: frame.height)
        info.frame = CGRect(x: frame.minX, y: bounds.minY + Self.topMargin, width: frame.width, height: Self.infoHeight)
        if !hasFitted, frame.width > 1 {
            hasFitted = true
            zoom(0)
            canvas.scroll(.zero)
        }
        placeToolbar()
        placeSensitiveInfo()
        visibleAreaChanged()
    }

    /// Right of the minimap, level with the image. Showing or hiding it narrows or widens the
    /// image, which stays fitted to the width if it was.
    private func placeSensitiveInfo() {
        let wasShowing = sidePanelWidth > 0
        canvas.sensitiveInfo.layout(in: self, crop: nil) { [minimap, bounds] size in
            CGRect(x: min(minimap.frame.maxX + Self.gap, bounds.maxX - size.width), y: minimap.frame.minY,
                   width: size.width, height: size.height)
        }
        guard wasShowing != (sidePanelWidth > 0) else { return }
        let fitted = abs(scrollView.magnification - fittingMagnification) < 0.001
        layOut()
        if fitted { zoom(0) }
    }

    // MARK: Zoom

    /// As wide as the visible area, but never enlarged.
    var fittingMagnification: CGFloat {
        let width = scrollView.contentSize.width
        guard canvas.bounds.width > 0, width > 0 else { return 1 }
        return min(1, width / canvas.bounds.width)
    }

    /// Small enough to see the whole image, but not below 5%.
    var minimumMagnification: CGFloat {
        let size = scrollView.contentSize
        guard canvas.bounds.height > 0, size.height > 0 else { return fittingMagnification }
        return max(0.05, min(fittingMagnification, size.height / canvas.bounds.height))
    }

    /// One step in (positive) or out (negative), or back to the width (zero), around the middle of the view.
    func zoom(_ step: Int) {
        scrollView.minMagnification = minimumMagnification
        let target = step == 0 ? fittingMagnification
            : scrollView.magnification * pow(Self.zoomFactor, CGFloat(step))
        let clamped = min(max(target, scrollView.minMagnification), Self.maxMagnification)
        let visible = canvas.visibleRect
        let center = visible.isEmpty ? CGPoint(x: canvas.bounds.midX, y: 0)
            : CGPoint(x: visible.midX, y: visible.midY)
        scrollView.setMagnification(clamped, centeredAt: center)
        visibleAreaChanged()
    }

    /// Scrolls so `point` (in the image's points) is in the middle of the view.
    func show(centeredAt point: CGPoint) {
        let visible = canvas.visibleRect
        canvas.scroll(CGPoint(x: point.x - visible.width / 2, y: point.y - visible.height / 2))
        visibleAreaChanged()
    }

    @objc private func visibleAreaChanged() {
        minimap.viewport = canvas.visibleRect
        info.stringValue = Self.infoText(options: canvas.options, kept: canvas.keptRect, scale: canvas.scale,
                                         isCropped: canvas.crop != nil, zoom: scrollView.magnification)
        layoutCounterNotes()
    }

    private func layoutCounterNotes() {
        guard let controls = canvas.counterNotes, let toolbar else { return }
        guard !canvas.isCropping else { controls.hidePreview(); return }
        let kept = canvas.keptRect
        let visibleCrop = canvas.convert(kept, to: self).intersection(scrollView.frame)
        let crop = visibleCrop.isEmpty ? scrollView.frame : visibleCrop
        let notes = ScreenshotCounterNote.entries(
            in: canvas.editor.document.annotations, crop: kept, editingID: controls.editingID,
            draft: controls.draft, placeholder: L("screenshot.counterNote.emptyPreview")
        )
        if !notes.isEmpty {
            let source = ScreenSnapshot.Display(id: 0, frame: canvas.bounds, scale: canvas.scale, image: canvas.image)
            controls.sampleBackground(from: source, crop: kept)
        }
        let selected = canvas.editor.selected.flatMap { counter -> ScreenshotAnnotation? in
            guard !canvas.editor.isDragging, counter.tool == .counter, kept.intersects(counter.frame),
                  controls.editingID != nil || canvas.visibleRect.intersects(counter.frame) else { return nil }
            let origin = canvas.convert(CGPoint.zero, to: self)
            let zoom = scrollView.magnification
            return counter.mapped(by: CGAffineTransform(a: zoom, b: 0, c: 0, d: zoom, tx: origin.x, ty: origin.y))
        }
        let toolbarFrame = toolbar.frame.insetBy(dx: toolbar.hitInset, dy: toolbar.hitInset)
        _ = controls.layout(notes: notes, crop: crop, selected: selected, avoidingToolbar: { _ in toolbarFrame })
    }

    /// "name · 1170 × 2532 px · 50%": what the image is, the size it will have, and the zoom.
    static func infoText(options: ScreenshotLongImageOptions, kept: CGRect, scale: CGFloat, isCropped: Bool,
                         zoom: CGFloat) -> String {
        let width = Int((kept.width * scale).rounded()), height = Int((kept.height * scale).rounded())
        var parts = [options.title, options.detail].compactMap { $0?.isEmpty == false ? $0 : nil }
        let size = "\(width) × \(height) px"
        parts.append(isCropped ? L("screenshot.crop.size", size) : size)
        parts.append("\(Int((zoom * 100).rounded()))%")
        return parts.joined(separator: " · ")
    }

    // MARK: Toolbar

    private func refreshToolbar() {
        placeSensitiveInfo()
        let state = canvas.toolbarState
        let host: ScreenshotToolbarHostingView
        if let toolbar {
            host = toolbar
            if host.shownState != state { host.rootView = toolbarView(state) }
        } else {
            host = ScreenshotToolbarHostingView(rootView: toolbarView(state))
            host.hitInset = ScreenshotOverlayView.toolbarShadowInset
            addSubview(host)
            toolbar = host
        }
        host.shownState = state
        placeToolbar()
        visibleAreaChanged()
    }

    private func placeToolbar() {
        guard let toolbar else { return }
        toolbar.frame = Self.toolbarFrame(size: toolbar.fittingSize,
                                          under: Self.scrollFrame(in: bounds, sidePanel: sidePanelWidth), in: bounds)
    }

    /// Centered under the image; when its menus or prompts would run past the bottom of the display, it moves up
    /// just enough to show them, as the capture toolbar does. `size` includes the shadow inset.
    static func toolbarFrame(size: CGSize, under image: CGRect, in bounds: CGRect) -> CGRect {
        let inset = ScreenshotOverlayView.toolbarShadowInset
        let top = min(image.maxY + gap - inset, bounds.maxY - size.height)
        return CGRect(x: bounds.minX + (bounds.width - size.width) / 2, y: max(top, bounds.minY),
                      width: size.width, height: size.height)
    }

    private func toolbarView(_ state: ScreenshotEditorToolbarModel.State) -> AnyView {
        AnyView(ScreenshotEditorToolbar(state: state) { [weak self] in self?.canvas.perform($0) }
            .padding(ScreenshotOverlayView.toolbarShadowInset).screenshotAppearance())
    }

    func releaseImage() {
        canvas.releaseImage()
        minimap.releaseImage()
        NotificationCenter.default.removeObserver(self)
    }
}

/// What the editor shows about an opened image and what it offers beyond a scrolling capture's.
struct ScreenshotLongImageOptions: Equatable {
    /// The file name, or what the image is ("Stitched").
    var title: String?
    /// More about it, after the title ("3 images · With gaps").
    var detail: String?
    var allowsCrop = false
    /// Opened from the stitch panel: ‹ and esc go back to it, ✕ closes both.
    var showsBack = false
    /// An opened file: Save writes a copy beside it.
    var savesCopy = false
    /// An opened file the edits can be written over.
    var canReplaceOriginal = false
    var canAddToStitch = false
}

/// What the card asks before leaving drops the edits.
enum ScreenshotLeavePrompt: Equatable {
    /// Back to the stitch panel: the annotations stay behind, the stitch is unchanged.
    case back
    /// Closing an opened image; the primary button saves a copy (files) or copies it.
    case close(savesCopy: Bool)

    var key: String {
        switch self {
        case .back: "back"
        case .close: "close"
        }
    }
}

/// The long image editor that `ScreenshotCoordinator` opens after a scrolling capture, and for
/// any image opened to be edited.
@MainActor
protocol ScreenshotLongImagePresenting: AnyObject {
    /// - Parameters:
    ///   - image: the long image as a display whose frame is the image in its own points.
    ///   - screen: where to show the editor, a display frame in global Quartz points.
    func present(_ image: ScreenSnapshot.Display, on screen: CGRect, options: ScreenshotLongImageOptions,
                 onEvent: @escaping (ScreenshotOverlayEvent) -> Void)
    var hasCounterNoteHistory: Bool { get }
    func setExportInProgress(_ inProgress: Bool, hideWindow: Bool)
    func dismiss()
}

extension ScreenshotLongImagePresenting {
    var hasCounterNoteHistory: Bool { false }
    func setExportInProgress(_ inProgress: Bool, hideWindow: Bool) {}

    func present(_ image: ScreenSnapshot.Display, on screen: CGRect,
                 onEvent: @escaping (ScreenshotOverlayEvent) -> Void) {
        present(image, on: screen, options: ScreenshotLongImageOptions(), onEvent: onEvent)
    }
}

@MainActor
final class ScreenshotLongImageEditorController: ScreenshotLongImagePresenting {
    private(set) var panel: ScreenshotFloatingPanel?
    private(set) var editorView: ScreenshotLongImageEditorView?
    private let primaryDisplayHeight: () -> CGFloat
    private let textMeasurer: (any ScreenshotTextHeightMeasuring)?
    private let sensitiveScanner: (any ScreenshotSensitiveInfoScanning)?
    private let analytics: FeatureUsageAnalytics
    private let toolStyles: ScreenshotToolStyleStore
    /// The image hosts the editor's upload menu lists.
    var uploadTargets: () -> [ScreenshotUploadTarget] = { [] }

    init(primaryDisplayHeight: @escaping () -> CGFloat = { NSScreen.screens.first?.frame.height ?? 0 },
         textMeasurer: (any ScreenshotTextHeightMeasuring)? = nil,
         sensitiveScanner: (any ScreenshotSensitiveInfoScanning)? = nil,
         toolStyles: ScreenshotToolStyleStore = ScreenshotToolStyleStore(),
         analytics: FeatureUsageAnalytics = FeatureUsageAnalytics()) {
        self.primaryDisplayHeight = primaryDisplayHeight
        self.textMeasurer = textMeasurer
        self.sensitiveScanner = sensitiveScanner
        self.toolStyles = toolStyles
        self.analytics = analytics
    }

    var isPresented: Bool { panel != nil }

    var hasCounterNoteHistory: Bool {
        editorView?.canvas.editor.document.hasCounterNoteHistory == true
    }

    func setExportInProgress(_ inProgress: Bool, hideWindow: Bool) {
        guard let editorView, let panel else { return }
        editorView.canvas.isExportInProgress = inProgress
        if inProgress {
            panel.makeFirstResponder(editorView)
            if hideWindow { panel.suspendForExport() }
        } else {
            if !panel.isVisible {
                panel.orderFrontRegardless()
                panel.makeKey()
            }
            panel.makeFirstResponder(editorView.canvas)
        }
    }

    func present(_ image: ScreenSnapshot.Display, on screen: CGRect, options: ScreenshotLongImageOptions,
                 onEvent: @escaping (ScreenshotOverlayEvent) -> Void) {
        dismiss()
        let canvas = ScreenshotLongImageCanvas(image: image.image, scale: image.scale, textMeasurer: textMeasurer,
                                               sensitiveScanner: sensitiveScanner, toolStyles: toolStyles)
        canvas.options = options
        canvas.onOperation = { [analytics] in analytics.count($0) }
        canvas.uploadTargets = { [weak self] in self?.uploadTargets() ?? [] }
        let view = ScreenshotLongImageEditorView(frame: CGRect(origin: .zero, size: screen.size), canvas: canvas)
        canvas.onEvent = { [weak view] event in
            switch event {
            case let .finish(action, annotations):
                // The crop is in the image's points, which are the display's from its origin.
                let kept = view?.canvas.keptRect ?? CGRect(origin: .zero, size: image.frame.size)
                onEvent(.finish(action, displayID: image.id, rect: kept.offsetBy(dx: image.frame.minX, dy: image.frame.minY),
                                annotations: annotations,
                                beautification: view?.canvas.editor.beautification ?? .init()))
            case .cancelled:
                onEvent(.cancelled)
            case .back:
                onEvent(.back)
            case .openImageHostSettings:
                onEvent(.openImageHostSettings)
            case let .zoom(step):
                view?.zoom(step)
            }
        }
        let panel = ScreenshotFloatingPanel(
            frame: ScreenCaptureGeometry.flipped(screen, primaryDisplayHeight: primaryDisplayHeight()),
            becomesKey: true
        )
        panel.onHide = { [weak view] in view?.releaseImage() }
        panel.contentView = view
        panel.orderFrontRegardless()
        panel.makeKey()
        panel.makeFirstResponder(canvas)
        canvas.scanForSensitiveInfo()
        self.panel = panel
        editorView = view
    }

    func dismiss() {
        editorView?.releaseImage()
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        editorView = nil
    }
}
