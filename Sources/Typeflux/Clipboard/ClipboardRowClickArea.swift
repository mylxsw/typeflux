import AppKit
import SwiftUI

/// Selects on mouse-down and performs clicks on release, leaving time to start a drag, and
/// drags the entry into other apps once the pointer moves past `ClipboardEntryDrag.threshold`.
/// Context clicks pass through to the row's SwiftUI context menu; scrolling keeps its responder chain.
struct ClipboardRowClickArea: NSViewRepresentable {
    var onClick: (Int) -> Void
    var onPress: () -> Void = {}
    /// ⌘-click: picks the entry instead of selecting it; nil treats it as a plain click.
    var onCommandClick: (() -> Void)?
    /// Built when a drag starts; empty means the entry cannot be dragged.
    var dragItems: () -> [NSPasteboardWriting] = { [] }
    /// Whether another app accepted the drop.
    var onDragEnded: (Bool) -> Void = { _ in }

    func makeNSView(context: Context) -> Control {
        let view = Control()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: Control, context: Context) {
        view.onPress = onPress
        view.onClick = onClick
        view.onCommandClick = onCommandClick
        view.dragItems = dragItems
        view.onDragEnded = onDragEnded
        view.enabled = context.environment.isEnabled
    }

    final class Control: NSView, NSDraggingSource {
        var onClick: (Int) -> Void = { _ in }
        var dragItems: () -> [NSPasteboardWriting] = { [] }
        var onDragEnded: (Bool) -> Void = { _ in }
        var onPress: () -> Void = {}
        var onCommandClick: (() -> Void)?
        var enabled = true
        private var mouseDownLocation: NSPoint?
        private var pendingClickCount: Int?
        private(set) var isDragging = false
        /// Starts the AppKit drag session; tests capture the items instead.
        var startDrag: (Control, [NSDraggingItem], NSEvent) -> Void = { control, items, event in
            let session = control.beginDraggingSession(with: items, event: event, source: control)
            session.animatesToStartingPositionsOnCancelOrFail = true
        }
        /// Synthetic test events do not set NSApplication.currentEvent.
        var currentEvent: () -> NSEvent? = { NSApp.currentEvent }

        override var acceptsFirstResponder: Bool { false }
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard enabled, let event = currentEvent(),
                  event.windowNumber == window?.windowNumber,
                  event.type == .leftMouseDown || event.type == .leftMouseUp,
                  !event.modifierFlags.contains(.control) else { return nil }
            return super.hitTest(point)
        }

        override func mouseDown(with event: NSEvent) {
            guard enabled, !event.modifierFlags.contains(.control) else { return }
            mouseDownLocation = event.locationInWindow
            pendingClickCount = event.clickCount
            // A ⌘-click picks without moving the selection.
            if onCommandClick == nil || !event.modifierFlags.contains(.command) { onPress() }
        }

        override func mouseDragged(with event: NSEvent) {
            guard enabled, !isDragging, let start = mouseDownLocation,
                  ClipboardEntryDrag.beginsDrag(from: start, to: event.locationInWindow) else { return }
            let writers = dragItems()
            guard !writers.isEmpty else { return }
            isDragging = true
            pendingClickCount = nil
            let image = snapshot()
            let items = writers.enumerated().map { offset, writer in
                let item = NSDraggingItem(pasteboardWriter: writer)
                // Several files fan out slightly behind the card's image.
                let step = CGFloat(min(offset, 3)) * 6
                item.setDraggingFrame(bounds.offsetBy(dx: step, dy: -step), contents: offset == 0 ? image : nil)
                return item
            }
            startDrag(self, items, event)
        }

        override func mouseUp(with event: NSEvent) {
            let clickCount = pendingClickCount
            pendingClickCount = nil
            mouseDownLocation = nil
            guard enabled, !isDragging, let clickCount,
                  !event.modifierFlags.contains(.control),
                  bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
            if let onCommandClick, event.modifierFlags.contains(.command) {
                onCommandClick()
                return
            }
            onClick(clickCount)
        }

        func draggingSession(
            _: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
        ) -> NSDragOperation {
            Self.operationMask(for: context)
        }

        func draggingSession(_: NSDraggingSession, endedAt _: NSPoint, operation: NSDragOperation) {
            finishDrag(operation: operation)
        }

        /// Dropping back onto the panel does nothing; other apps receive a copy.
        static func operationMask(for context: NSDraggingContext) -> NSDragOperation {
            context == .outsideApplication ? .copy : []
        }

        func finishDrag(operation: NSDragOperation) {
            isDragging = false
            pendingClickCount = nil
            mouseDownLocation = nil
            onDragEnded(operation != [])
        }

        /// The row or card as drawn under this overlay, used as the drag image.
        private func snapshot() -> NSImage? {
            guard let content = window?.contentView, bounds.width > 0, bounds.height > 0 else { return nil }
            let rect = convert(bounds, to: content)
            guard let rep = content.bitmapImageRepForCachingDisplay(in: rect) else { return nil }
            content.cacheDisplay(in: rect, to: rep)
            let image = NSImage(size: bounds.size)
            image.addRepresentation(rep)
            return image
        }
    }
}
