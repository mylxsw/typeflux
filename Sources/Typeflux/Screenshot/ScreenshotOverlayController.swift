import AppKit

/// A borderless panel above the menu bar and full-screen apps, on every Space.
final class ScreenshotOverlayPanel: NSPanel {
    init(frame: CGRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = true
        backgroundColor = .black
        hasShadow = false
        hidesOnDeactivate = false
        // Keep capture usable above alerts and open/save dialogs without dismissing them.
        worksWhenModal = true
        isReleasedWhenClosed = false
        isMovable = false
        acceptsMouseMovedEvents = true
        animationBehavior = .none
    }

    var onHide: (() -> Void)?
    override func orderOut(_ sender: Any?) { onHide?(); super.orderOut(sender) }
    override func close() { onHide?(); super.close() }

    /// The editor can be restored if delivery fails, so keep its frozen image while offscreen.
    func suspendForExport() { super.orderOut(nil) }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Shows one overlay panel per frozen display. A region stays on one display: dragging
/// on another one moves the selection there. Keys act on the display that has the selection.
@MainActor
final class ScreenshotOverlayController: ScreenshotOverlayPresenting {
    private(set) var panels: [ScreenshotOverlayPanel] = []
    private(set) var views: [ScreenshotOverlayView] = []
    private struct CachedPanel {
        let panel: ScreenshotOverlayPanel
        let frame: CGRect
        let scale: CGFloat
    }
    // Keep native windows, never the previous capture or editor view.
    private var cachedPanels: [CGDirectDisplayID: CachedPanel] = [:]
    private var onEvent: ((ScreenshotOverlayEvent) -> Void)?
    private let primaryDisplayHeight: () -> CGFloat
    private let connectedDisplayIDs: () -> Set<CGDirectDisplayID>
    /// The pointer in global Quartz points.
    private let pointerLocation: () -> CGPoint
    private let modifierFlags: () -> NSEvent.ModifierFlags
    /// Sizes mosaics to the text under them.
    private let textMeasurer: (any ScreenshotTextHeightMeasuring)?
    /// Finds sensitive text to suggest mosaics for.
    private let sensitiveScanner: (any ScreenshotSensitiveInfoScanning)?
    /// Each tool's style, shared by every display and kept for the next screenshot.
    private let analytics: FeatureUsageAnalytics
    private let toolStyles: ScreenshotToolStyleStore
    /// The image hosts the editor's upload menu lists.
    var uploadTargets: () -> [ScreenshotUploadTarget] = { [] }

    init(primaryDisplayHeight: @escaping () -> CGFloat = { NSScreen.screens.first?.frame.height ?? 0 },
         pointerLocation: @escaping () -> CGPoint = {
             CGEvent(source: nil)?.location ?? .zero
         },
         modifierFlags: @escaping () -> NSEvent.ModifierFlags = { NSEvent.modifierFlags },
         textMeasurer: (any ScreenshotTextHeightMeasuring)? = nil,
         sensitiveScanner: (any ScreenshotSensitiveInfoScanning)? = nil,
         toolStyles: ScreenshotToolStyleStore = ScreenshotToolStyleStore(),
         analytics: FeatureUsageAnalytics = FeatureUsageAnalytics(),
         connectedDisplayIDs: @escaping () -> Set<CGDirectDisplayID> = {
             Set(NSScreen.screens.compactMap {
                 ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
             })
         }) {
        self.primaryDisplayHeight = primaryDisplayHeight
        self.connectedDisplayIDs = connectedDisplayIDs
        self.pointerLocation = pointerLocation
        self.modifierFlags = modifierFlags
        self.textMeasurer = textMeasurer
        self.sensitiveScanner = sensitiveScanner
        self.toolStyles = toolStyles
        self.analytics = analytics
    }

    var isPresented: Bool { !panels.isEmpty }

    func prewarm() {
        let displays = NSScreen.screens.compactMap { screen -> ScreenCaptureContent.Display? in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            let id = number.uint32Value
            let mode = CGDisplayCopyDisplayMode(id)
            return .init(id: id, frame: CGDisplayBounds(id),
                         scale: ScreenCaptureGeometry.backingScale(pixelWidth: mode?.pixelWidth ?? 0,
                                                                   pointWidth: mode?.width ?? 0))
        }
        prewarm(displays: displays)
    }

    @discardableResult
    func prewarm(displays: [ScreenCaptureContent.Display]) -> [ScreenshotOverlayPanel] {
        guard !isPresented else { return [] }
        retireDisconnectedPanels(keeping: Set(displays.map(\.id)))
        let primaryHeight = primaryDisplayHeight()
        return displays.map { display in
            let panel = cachedPanel(id: display.id, frame: ScreenCaptureGeometry.flipped(display.frame,
                primaryDisplayHeight: primaryHeight), scale: display.scale)
            panel.contentView = nil
            return panel
        }
    }

    private func retireDisconnectedPanels(keeping displayIDs: Set<CGDirectDisplayID>) {
        for id in Array(cachedPanels.keys) where !displayIDs.contains(id) {
            cachedPanels.removeValue(forKey: id)?.panel.close()
        }
    }

    private func cachedPanel(id: CGDirectDisplayID, frame: CGRect, scale: CGFloat,
                             itemIndex: Int? = nil, itemCount: Int? = nil) -> ScreenshotOverlayPanel {
        if let cached = cachedPanels[id], cached.frame == frame, cached.panel.frame == frame,
           cached.scale == scale {
            ShortcutLatency.record(.windowCached, itemIndex: itemIndex, itemCount: itemCount)
            return cached.panel
        }
        ShortcutLatency.record(.windowUncached, itemIndex: itemIndex, itemCount: itemCount)
        cachedPanels.removeValue(forKey: id)?.panel.close()
        let panel = ScreenshotOverlayPanel(frame: frame)
        cachedPanels[id] = CachedPanel(panel: panel, frame: frame, scale: scale)
        return panel
    }

    func present(_ snapshot: ScreenSnapshot, onEvent: @escaping (ScreenshotOverlayEvent) -> Void) {
        ShortcutLatency.record(.overlayStarted, itemCount: snapshot.displays.count)
        dismiss()
        ShortcutLatency.record(.oldOverlayRetired)
        self.onEvent = onEvent
        retireDisconnectedPanels(keeping: connectedDisplayIDs().union(snapshot.displays.map(\.id)))
        append(snapshot)
        if let view = viewUnderPointer() {
            // Show the loupe at once, before the pointer moves.
            let pointer = pointerLocation()
            ShortcutLatency.record(.pointerUpdateStarted)
            view.pointerMoved(to: CGPoint(x: pointer.x - view.display.frame.minX,
                                          y: pointer.y - view.display.frame.minY))
            ShortcutLatency.record(.pointerUpdateFinished)
        }
        ShortcutPanelPresentation.display(panels)
        if let view = viewUnderPointer() {
            ShortcutLatency.measure(.focusStarted, .focusFinished) { focus(view) }
        }
        ShortcutLatency.record(.overlayFinished, itemCount: snapshot.displays.count)
        ShortcutLatency.windowOrdered(panels.first)
    }

    /// Adds late monitors without dismissing the active selection or changing keyboard focus.
    func append(_ snapshot: ScreenSnapshot) {
        let primaryHeight = primaryDisplayHeight()
        let initialModifierFlags = modifierFlags()
        for (index, display) in snapshot.displays.enumerated() where !views.contains(where: { $0.display.id == display.id }) {
            ShortcutLatency.record(.displayViewStarted, itemIndex: index + 1, itemCount: snapshot.displays.count)
            let view = ScreenshotOverlayView(display: display, windows: snapshot.windows,
                                             initialModifierFlags: initialModifierFlags, textMeasurer: textMeasurer,
                                             sensitiveScanner: sensitiveScanner, toolStyles: toolStyles)
            ShortcutLatency.record(.displayViewFinished, itemIndex: index + 1, itemCount: snapshot.displays.count)
            view.onOperation = { [analytics] in analytics.count($0) }
            view.onActivate = { [weak self] view, transfer in
                self?.activate(view, transferSelection: transfer) ?? .active
            }
            view.onEvent = { [weak self] view, event in self?.forward(event, from: view) }
            view.uploadTargets = { [weak self] in self?.uploadTargets() ?? [] }
            ShortcutLatency.record(.displayPanelStarted, itemIndex: index + 1, itemCount: snapshot.displays.count)
            let frame = ScreenCaptureGeometry.flipped(display.frame, primaryDisplayHeight: primaryHeight)
            let panel = cachedPanel(id: display.id, frame: frame, scale: display.scale,
                                    itemIndex: index + 1, itemCount: snapshot.displays.count)
            panel.onHide = { [weak view] in view?.releaseImage() }
            panel.contentView = view
            ShortcutLatency.record(.displayPanelFinished, itemIndex: index + 1, itemCount: snapshot.displays.count)
            ShortcutLatency.record(.displayShowStarted, itemIndex: index + 1, itemCount: snapshot.displays.count)
            panel.orderFrontRegardless()
            ShortcutLatency.record(.displayShowFinished, itemIndex: index + 1, itemCount: snapshot.displays.count)
            panels.append(panel)
            views.append(view)
        }
    }

    func selectFullScreen(displayID: CGDirectDisplayID) {
        views.first { $0.display.id == displayID }?.selectAll()
    }

    func startScrollCapture() {
        views.first { $0.selection.rect != nil }?.startScrollCapture()
    }

    func finish(_ action: ScreenshotOutputAction) {
        views.first { $0.selection.rect != nil }?.finish(action)
    }

    func setExportInProgress(_ inProgress: Bool) {
        if inProgress {
            for panel in panels { panel.suspendForExport() }
        } else {
            for panel in panels { panel.orderFrontRegardless() }
            ShortcutPanelPresentation.display(panels)
            if let selected = views.first(where: { $0.selection.rect != nil }) {
                focus(selected)
            }
        }
    }

    func hasCounterNoteHistory(displayID: CGDirectDisplayID) -> Bool {
        views.first { $0.display.id == displayID }?.editor.document.hasCounterNoteHistory == true
    }

    func backgroundRemovedImage(displayID: CGDirectDisplayID, rect: CGRect) -> CGImage? {
        guard let view = views.first(where: { $0.display.id == displayID }),
              view.backgroundRemoval.region?.offsetBy(dx: view.display.frame.minX, dy: view.display.frame.minY) == rect
        else { return nil }
        return view.backgroundRemoval.image
    }

    func dismiss() {
        for panel in panels {
            panel.orderOut(nil)
            panel.contentView = nil
            panel.onHide = nil
        }
        views.forEach {
            $0.onActivate = nil
            $0.onEvent = nil
            $0.releaseImage()
        }
        panels = []
        views = []
        onEvent = nil
    }

    /// The view whose display holds the pointer, or the first one.
    func viewUnderPointer() -> ScreenshotOverlayView? {
        let pointer = pointerLocation()
        return views.first { $0.display.frame.contains(pointer) } ?? views.first
    }

    private func activate(_ view: ScreenshotOverlayView, transferSelection: Bool) -> ScreenshotOverlayView.Activation {
        if views.contains(where: { $0 !== view && $0.isAnnotating }) { return .blocked }
        for other in views where other !== view && other.selection.rect != nil {
            guard transferSelection else {
                focus(other)
                return .selectionOnAnotherDisplay
            }
            other.clearSelection()
        }
        view.adoptStoredStyles()
        focus(view)
        return .active
    }

    private func focus(_ view: ScreenshotOverlayView) {
        guard let panel = view.window else { return }
        ShortcutLatency.measure(.windowKeyStarted, .windowKeyFinished) { panel.makeKey() }
        panel.makeFirstResponder(view)
    }

    private func forward(_ event: ScreenshotOverlayView.LocalEvent, from view: ScreenshotOverlayView) {
        let origin = view.display.frame.origin
        switch event {
        case .committed:
            onEvent?(.committed)
        case let .finish(action, rect, annotations):
            onEvent?(.finish(action, displayID: view.display.id, rect: rect.offsetBy(dx: origin.x, dy: origin.y),
                             annotations: annotations.map { $0.offsetBy(dx: origin.x, dy: origin.y) },
                             beautification: view.editor.beautification))
        case let .scroll(rect):
            onEvent?(.scroll(displayID: view.display.id, rect: rect.offsetBy(dx: origin.x, dy: origin.y)))
        case let .colorPicked(hex):
            onEvent?(.colorPicked(hex))
        case .cancelled:
            onEvent?(.cancelled)
        case .openImageHostSettings:
            onEvent?(.openImageHostSettings)
        }
    }
}
