import AppKit
import Testing
@testable import Typeflux

@MainActor
@Suite(.exclusiveUIState)
struct ClipboardMarqueeSelectAreaTests {
    @Test func onlyShiftLeftDownReachesTheOverlay() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.orderOut(nil); window.close() }
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        window.contentView = container
        let control = ClipboardMarqueeSelectArea.Control(frame: container.bounds)
        container.addSubview(control)
        let point = NSPoint(x: 40, y: 60)
        let containerPoint = control.convert(point, to: container)

        #expect(control.isFlipped)
        #expect(!control.acceptsFirstResponder)
        #expect(!control.mouseDownCanMoveWindow)
        #expect(control.acceptsFirstMouse(for: nil))

        let plain = try event(.leftMouseDown, at: point, window: window, control: control)
        control.currentEvent = { plain }
        #expect(control.hitTest(containerPoint) == nil)

        let controlClick = try event(.leftMouseDown, at: point, window: window, control: control,
                                     flags: [.shift, .control])
        control.currentEvent = { controlClick }
        #expect(control.hitTest(containerPoint) == nil)

        let up = try event(.leftMouseUp, at: point, window: window, control: control, flags: [.shift])
        control.currentEvent = { up }
        #expect(control.hitTest(containerPoint) == nil)

        let otherWindow = try event(.leftMouseDown, at: point, window: window, control: control,
                                    flags: [.shift], windowNumber: window.windowNumber + 1)
        control.currentEvent = { otherWindow }
        #expect(control.hitTest(containerPoint) == nil)

        control.currentEvent = { nil }
        #expect(control.hitTest(containerPoint) == nil)

        let shiftDown = try event(.leftMouseDown, at: point, window: window, control: control, flags: [.shift])
        control.currentEvent = { shiftDown }
        #expect(control.hitTest(containerPoint) === control)
        #expect(control.hitTest(NSPoint(x: -100, y: -100)) == nil)

        control.isHidden = true
        #expect(control.hitTest(containerPoint) == nil)
    }

    @Test func shiftClickReportsThePressedPointWithoutDragging() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.orderOut(nil); window.close() }
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        window.contentView = container
        let control = ClipboardMarqueeSelectArea.Control(frame: container.bounds)
        container.addSubview(control)
        var clicks: [CGPoint] = []
        var marquees: [CGRect] = []
        control.onShiftClick = { clicks.append($0) }
        control.onMarquee = { marquees.append($0) }

        let down = try event(.leftMouseDown, at: CGPoint(x: 30, y: 40), window: window, control: control,
                             flags: [.shift])
        control.mouseDown(with: down)
        let up = try event(.leftMouseUp, at: CGPoint(x: 32, y: 42), window: window, control: control,
                           flags: [.shift])
        control.mouseUp(with: up)
        #expect(clicks == [CGPoint(x: 30, y: 40)])
        #expect(marquees.isEmpty)
        #expect(control.marquee == nil)

        // Events without ⇧ are ignored by the mouse handlers as well.
        let plainDown = try event(.leftMouseDown, at: CGPoint(x: 30, y: 40), window: window, control: control)
        control.mouseDown(with: plainDown)
        control.mouseUp(with: plainDown)
        #expect(clicks.count == 1)
        #expect(marquees.isEmpty)
    }

    @Test func shiftDragReportsTheMarqueeOnlyPastTheThreshold() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.orderOut(nil); window.close() }
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        window.contentView = container
        let control = ClipboardMarqueeSelectArea.Control(frame: container.bounds)
        container.addSubview(control)
        var clicks: [CGPoint] = []
        var marquees: [CGRect] = []
        control.onShiftClick = { clicks.append($0) }
        control.onMarquee = { marquees.append($0) }

        let down = try event(.leftMouseDown, at: CGPoint(x: 100, y: 80), window: window, control: control,
                             flags: [.shift])
        control.mouseDown(with: down)

        let below = try event(.leftMouseDragged, at: CGPoint(x: 103, y: 80), window: window, control: control,
                              flags: [.shift])
        control.mouseDragged(with: below)
        #expect(control.marquee == nil)
        #expect(marquees.isEmpty)
        #expect(clicks.isEmpty)

        let rect = CGRect(x: 20, y: 80, width: 80, height: 50)
        let dragged = try event(.leftMouseDragged, at: CGPoint(x: 20, y: 130), window: window, control: control,
                                flags: [.shift])
        control.mouseDragged(with: dragged)
        #expect(control.marquee == rect)
        #expect(marquees == [rect])

        let up = try event(.leftMouseUp, at: CGPoint(x: 10, y: 140), window: window, control: control,
                           flags: [.shift])
        control.mouseUp(with: up)
        #expect(marquees == [rect, rect])
        #expect(clicks.isEmpty)
        #expect(control.marquee == nil)
        #expect(ClipboardMarqueeSelectArea.Control.rect(from: CGPoint(x: 20, y: 130),
                                                        to: CGPoint(x: 100, y: 80)) == rect)
    }

    private func event(_ type: NSEvent.EventType, at point: CGPoint, window: NSWindow, control: NSView,
                       flags: NSEvent.ModifierFlags = [],
                       windowNumber: Int? = nil) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: type, location: control.convert(point, to: nil), modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: windowNumber ?? window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1
        ))
    }
}
