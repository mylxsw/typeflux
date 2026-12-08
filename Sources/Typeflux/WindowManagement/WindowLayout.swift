import CoreGraphics

enum WindowShortcutRepeat: String, CaseIterable {
    case cycle, display, none

    var title: String { L("window.repeat." + rawValue) }
}

enum WindowLayout {
    struct Screen {
        let id: CGDirectDisplayID
        let frame: CGRect
        let visible: CGRect
    }

    struct History {
        var original: CGRect
        var actual: CGRect
        var screenID: CGDirectDisplayID
        var layout: WindowAction?
        var fractionIndex: Int = 0
        var shortcut: WindowAction?
    }

    enum Decision {
        case unchanged
        case move(CGRect, anchor: CGPoint, history: History?)
    }

    static let fractions: [CGFloat] = [0.5, 2 / 3, 1 / 3]

    struct Options {
        var gap: CGFloat
        var repeatMode: WindowShortcutRepeat
        var fromShortcut: Bool
    }

    static func plan(_ action: WindowAction, frame: CGRect, screens: [Screen],
                     history: History?, options: Options) -> Decision? {
        if action == .restore {
            guard let history else { return nil }
            return .move(history.original, anchor: .zero, history: nil)
        }
        let ordered = screens.sorted(by: precedes)
        guard let index = screenIndex(for: frame, in: ordered) else { return nil }
        let source = ordered[index]
        let snapped = history?.screenID == source.id && history.map { matches(frame, $0.actual) } == true
        var next = (snapped ? history : nil) ?? History(original: frame, actual: frame, screenID: source.id)
        let repeated = options.fromShortcut && next.shortcut == action

        let placement: Placement
        if action == .nextDisplay || action == .previousDisplay {
            guard ordered.count > 1 else { return .unchanged }
            placement = Placement(direction: action == .nextDisplay ? 1 : -1, layout: next.layout,
                                  fractionIndex: next.fractionIndex)
        } else if repeated {
            guard let repeatPlacement = repeatPlacement(for: action, mode: options.repeatMode,
                                                        history: next, screenCount: ordered.count)
            else { return .unchanged }
            placement = repeatPlacement
        } else {
            placement = Placement(layout: action)
        }

        let destination = ordered[(index + placement.direction + ordered.count) % ordered.count]
        let target: CGRect
        let anchor: CGPoint
        if let layout = placement.layout {
            (target, anchor) = Self.placement(layout, visible: destination.visible, current: frame,
                                              fraction: fractions[placement.fractionIndex], gap: options.gap)
        } else {
            target = relativeMove(frame, from: source.visible, to: destination.visible)
            anchor = .zero
        }
        next.screenID = destination.id
        next.layout = placement.layout
        next.fractionIndex = placement.fractionIndex
        next.shortcut = options.fromShortcut ? action : nil
        return .move(target, anchor: anchor, history: next)
    }

    private struct Placement {
        var direction = 0
        var layout: WindowAction?
        var fractionIndex = 0
    }

    private static func repeatPlacement(for action: WindowAction, mode: WindowShortcutRepeat,
                                        history: History, screenCount: Int) -> Placement? {
        switch mode {
        case .cycle:
            guard action.cyclesSize else { return nil }
            return Placement(layout: action, fractionIndex: (history.fractionIndex + 1) % fractions.count)
        case .display:
            guard screenCount > 1, action == .leftHalf || action == .rightHalf else { return nil }
            if history.layout != action { return Placement(layout: action) }
            return Placement(direction: action == .leftHalf ? -1 : 1,
                             layout: action == .leftHalf ? .rightHalf : .leftHalf)
        case .none:
            return nil
        }
    }

    private static func precedes(_ lhs: Screen, _ rhs: Screen) -> Bool {
        if lhs.frame.minX != rhs.frame.minX { return lhs.frame.minX < rhs.frame.minX }
        if lhs.frame.minY != rhs.frame.minY { return lhs.frame.minY < rhs.frame.minY }
        return lhs.id < rhs.id
    }

    private static func screenIndex(for frame: CGRect, in screens: [Screen]) -> Int? {
        let center = CGPoint(x: frame.midX, y: frame.midY)
        return screens.indices.max {
            let lhs = screens[$0].frame
            let rhs = screens[$1].frame
            let lhsArea = area(frame.intersection(lhs))
            let rhsArea = area(frame.intersection(rhs))
            if lhsArea != rhsArea { return lhsArea < rhsArea }
            return distance(from: center, to: lhs) > distance(from: center, to: rhs)
        }
    }

    static func placement(_ action: WindowAction, visible: CGRect, current: CGRect,
                          fraction: CGFloat, gap: CGFloat) -> (CGRect, CGPoint) {
        if action == .center {
            let size = CGSize(width: min(current.width, visible.width), height: min(current.height, visible.height))
            return (CGRect(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2,
                           width: size.width, height: size.height), CGPoint(x: 0.5, y: 0.5))
        }
        if action == .almostMaximize {
            return (visible.insetBy(dx: visible.width * 0.05, dy: visible.height * 0.05), CGPoint(x: 0.5, y: 0.5))
        }
        let region = action.region(fraction: fraction, portrait: visible.height > visible.width)
        let gap = min(max(0, gap), min(visible.width, visible.height) / 5)
        let width = visible.width - gap
        let height = visible.height - gap
        let target = CGRect(x: visible.minX + gap + region.minX * width,
                            y: visible.minY + gap + region.minY * height,
                            width: region.width * width - gap, height: region.height * height - gap)
        return (target, CGPoint(x: anchor(start: region.minX, end: region.maxX),
                                y: anchor(start: region.minY, end: region.maxY)))
    }

    static func alignedOrigin(target: CGRect, actual: CGSize, anchor: CGPoint) -> CGPoint {
        CGPoint(x: target.minX + (target.width - actual.width) * anchor.x,
                y: target.minY + (target.height - actual.height) * anchor.y)
    }

    static func matches(_ first: CGRect, _ second: CGRect) -> Bool {
        zip([first.minX, first.minY, first.width, first.height],
            [second.minX, second.minY, second.width, second.height]).allSatisfy { abs($0 - $1) < 2 }
    }

    private static func relativeMove(_ current: CGRect, from source: CGRect, to target: CGRect) -> CGRect {
        let scale = min(1, target.width / current.width, target.height / current.height)
        let width = current.width * scale
        let height = current.height * scale
        let proposedX = target.minX + (current.minX - source.minX) / source.width * target.width
        let proposedY = target.minY + (current.minY - source.minY) / source.height * target.height
        return CGRect(x: min(max(proposedX, target.minX), target.maxX - width),
                      y: min(max(proposedY, target.minY), target.maxY - height), width: width, height: height)
    }

    private static func anchor(start: CGFloat, end: CGFloat) -> CGFloat {
        if start == 0 { return 0 }
        if end >= 1 - 0.0001 { return 1 }
        return 0.5
    }

    private static func distance(from point: CGPoint, to frame: CGRect) -> CGFloat {
        let deltaX = max(frame.minX - point.x, 0, point.x - frame.maxX)
        let deltaY = max(frame.minY - point.y, 0, point.y - frame.maxY)
        return deltaX * deltaX + deltaY * deltaY
    }

    private static func area(_ frame: CGRect) -> CGFloat {
        frame.isNull ? 0 : frame.width * frame.height
    }
}
