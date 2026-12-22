import AppKit
import SwiftUI

/// A transparent overlay for the image pick: a ⇧-click extends the pick to the entry under the
/// pointer, and a ⇧-drag picks every image the marquee touches while `onMarquee` reports its rect
/// in the viewport's flipped coordinates. Every other event passes through to the rows below.
struct ClipboardMarqueeSelectArea: NSViewRepresentable {
    var onShiftClick: (CGPoint) -> Void = { _ in }
    var onMarquee: (CGRect) -> Void = { _ in }

    func makeNSView(context: Context) -> Control {
        let view = Control()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: Control, context _: Context) {
        view.onShiftClick = onShiftClick
        view.onMarquee = onMarquee
    }

    final class Control: NSView {
        var onShiftClick: (CGPoint) -> Void = { _ in }
        var onMarquee: (CGRect) -> Void = { _ in }
        /// The marquee being dragged, in this view's coordinates; nil outside a ⇧-drag.
        private(set) var marquee: CGRect?
        private var startPoint: CGPoint?
        private var didDrag = false
        /// Synthetic test events do not set NSApplication.currentEvent.
        var currentEvent: () -> NSEvent? = { NSApp.currentEvent }

        override var isFlipped: Bool {
            true
        }

        override var acceptsFirstResponder: Bool {
            false
        }

        override var mouseDownCanMoveWindow: Bool {
            false
        }

        override func acceptsFirstMouse(for _: NSEvent?) -> Bool {
            true
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard !isHidden, let event = currentEvent(),
                  event.windowNumber == window?.windowNumber,
                  event.type == .leftMouseDown,
                  event.modifierFlags.contains(.shift),
                  !event.modifierFlags.contains(.control) else { return nil }
            return super.hitTest(point)
        }

        override func mouseDown(with event: NSEvent) {
            guard event.modifierFlags.contains(.shift), !event.modifierFlags.contains(.control) else { return }
            startPoint = convert(event.locationInWindow, from: nil)
            didDrag = false
            marquee = nil
            needsDisplay = true
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start = startPoint else { return }
            let point = convert(event.locationInWindow, from: nil)
            if !didDrag {
                guard ClipboardEntryDrag.beginsDrag(from: start, to: point) else { return }
                didDrag = true
            }
            let rect = Self.rect(from: start, to: point)
            marquee = rect
            needsDisplay = true
            onMarquee(rect)
        }

        override func mouseUp(with _: NSEvent) {
            guard let start = startPoint else { return }
            let wasDrag = didDrag
            let rect = marquee
            startPoint = nil
            didDrag = false
            marquee = nil
            needsDisplay = true
            if wasDrag {
                if let rect { onMarquee(rect) }
            } else {
                onShiftClick(start)
            }
        }

        override func draw(_ dirtyRect: NSRect) {
            super.draw(dirtyRect)
            guard let marquee else { return }
            let path = NSBezierPath(rect: marquee)
            NSColor.controlAccentColor.withAlphaComponent(0.12).setFill()
            path.fill()
            NSColor.controlAccentColor.withAlphaComponent(0.85).setStroke()
            path.lineWidth = 1
            path.stroke()
        }

        static func rect(from start: CGPoint, to point: CGPoint) -> CGRect {
            CGRect(x: min(start.x, point.x), y: min(start.y, point.y),
                   width: abs(point.x - start.x), height: abs(point.y - start.y))
        }
    }
}
