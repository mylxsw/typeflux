import CoreGraphics
import Foundation

/// The crop tool's aspect choices.
enum ScreenshotCropAspect: String, CaseIterable, Equatable {
    case free, original, square, fourThree, sixteenNine

    /// Width over height; nil leaves it free. `original` needs the image's size.
    func ratio(for imageSize: CGSize) -> CGFloat? {
        switch self {
        case .free: nil
        case .original: imageSize.height > 0 ? imageSize.width / imageSize.height : nil
        case .square: 1
        case .fourThree: 4 / 3
        case .sixteenNine: 16 / 9
        }
    }
}

/// Pure geometry for cropping an opened image: which handle is under the pointer, and how a drag
/// moves or resizes the box inside the image, keeping an aspect when one is chosen.
enum ScreenshotCropGeometry {
    enum Handle: Equatable, CaseIterable {
        case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left
        case inside
    }

    /// The smallest box, in points.
    static let minimumSide: CGFloat = 16
    /// How far from a handle, in screen points, the pointer still takes it.
    static let handleReach: CGFloat = 8

    static func handlePoints(of rect: CGRect) -> [(Handle, CGPoint)] {
        [(.topLeft, CGPoint(x: rect.minX, y: rect.minY)), (.top, CGPoint(x: rect.midX, y: rect.minY)),
         (.topRight, CGPoint(x: rect.maxX, y: rect.minY)), (.right, CGPoint(x: rect.maxX, y: rect.midY)),
         (.bottomRight, CGPoint(x: rect.maxX, y: rect.maxY)), (.bottom, CGPoint(x: rect.midX, y: rect.maxY)),
         (.bottomLeft, CGPoint(x: rect.minX, y: rect.maxY)), (.left, CGPoint(x: rect.minX, y: rect.midY))]
    }

    /// - Parameter reach: the handle's reach in the rect's units (screen reach divided by the zoom).
    static func hit(_ point: CGPoint, in rect: CGRect, reach: CGFloat) -> Handle? {
        let nearest = handlePoints(of: rect)
            .map { ($0.0, hypot($0.1.x - point.x, $0.1.y - point.y)) }
            .min { $0.1 < $1.1 }
        if let nearest, nearest.1 <= reach { return nearest.0 }
        // The edges themselves resize too, not only their middles.
        if abs(point.x - rect.minX) <= reach, (rect.minY ... rect.maxY).contains(point.y) { return .left }
        if abs(point.x - rect.maxX) <= reach, (rect.minY ... rect.maxY).contains(point.y) { return .right }
        if abs(point.y - rect.minY) <= reach, (rect.minX ... rect.maxX).contains(point.x) { return .top }
        if abs(point.y - rect.maxY) <= reach, (rect.minX ... rect.maxX).contains(point.x) { return .bottom }
        return rect.contains(point) ? .inside : nil
    }

    // swiftlint:disable cyclomatic_complexity
    /// The box after dragging `handle` by `delta` from `start`, inside `bounds`.
    static func drag(_ handle: Handle, from start: CGRect, by delta: CGSize, in bounds: CGRect,
                     ratio: CGFloat?) -> CGRect {
    // swiftlint:enable cyclomatic_complexity
        if handle == .inside {
            var moved = start.offsetBy(dx: delta.width, dy: delta.height)
            moved.origin.x = min(max(moved.minX, bounds.minX), bounds.maxX - moved.width)
            moved.origin.y = min(max(moved.minY, bounds.minY), bounds.maxY - moved.height)
            return moved
        }
        var minX = start.minX, maxX = start.maxX, minY = start.minY, maxY = start.maxY
        switch handle {
        case .topLeft, .left, .bottomLeft: minX = min(start.minX + delta.width, maxX - minimumSide)
        case .topRight, .right, .bottomRight: maxX = max(start.maxX + delta.width, minX + minimumSide)
        default: break
        }
        switch handle {
        case .topLeft, .top, .topRight: minY = min(start.minY + delta.height, maxY - minimumSide)
        case .bottomLeft, .bottom, .bottomRight: maxY = max(start.maxY + delta.height, minY + minimumSide)
        default: break
        }
        minX = max(minX, bounds.minX); maxX = min(maxX, bounds.maxX)
        minY = max(minY, bounds.minY); maxY = min(maxY, bounds.maxY)
        var rect = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        guard let ratio, ratio > 0 else { return rect }
        // Keep the aspect: the dragged side leads, the other follows from the fixed corner or edge.
        let horizontal = [Handle.left, .right].contains(handle)
        let vertical = [Handle.top, .bottom].contains(handle)
        var width = rect.width, height = rect.height
        if horizontal {
            height = width / ratio
        } else if vertical {
            width = height * ratio
        } else if width / height > ratio {
            width = height * ratio
        } else {
            height = width / ratio
        }
        let anchorX: CGFloat = [.topLeft, .left, .bottomLeft].contains(handle) ? start.maxX
            : [.top, .bottom].contains(handle) ? start.midX : start.minX
        let anchorY: CGFloat = [.topLeft, .top, .topRight].contains(handle) ? start.maxY
            : [.left, .right].contains(handle) ? start.midY : start.minY
        rect = fitted(width: width, height: height, anchorX: anchorX, anchorY: anchorY, handle: handle, in: bounds,
                      ratio: ratio)
        return rect
    }

    // swiftlint:disable:next function_parameter_count
    private static func fitted(width: CGFloat, height: CGFloat, anchorX: CGFloat, anchorY: CGFloat, handle: Handle,
                               in bounds: CGRect, ratio: CGFloat) -> CGRect {
        var width = max(width, minimumSide), height = max(height, minimumSide)
        func origin() -> CGPoint {
            let left: CGFloat = [.topLeft, .left, .bottomLeft].contains(handle) ? anchorX - width
                : [.top, .bottom].contains(handle) ? anchorX - width / 2 : anchorX
            let top: CGFloat = [.topLeft, .top, .topRight].contains(handle) ? anchorY - height
                : [.left, .right].contains(handle) ? anchorY - height / 2 : anchorY
            return CGPoint(x: left, y: top)
        }
        var rect = CGRect(origin: origin(), size: CGSize(width: width, height: height))
        // Too big for the image: shrink, keeping the aspect, until it fits.
        let overflowX = max(0, bounds.minX - rect.minX) + max(0, rect.maxX - bounds.maxX)
        let overflowY = max(0, bounds.minY - rect.minY) + max(0, rect.maxY - bounds.maxY)
        if overflowX > 0 || overflowY > 0 {
            let shrink = max(overflowX / max(width, 1), overflowY / max(height, 1))
            width *= max(0, 1 - shrink)
            height = width / ratio
            rect = CGRect(origin: origin(), size: CGSize(width: width, height: height))
        }
        return rect.intersection(bounds)
    }

    /// The largest box of `ratio` centered in `bounds`, for when an aspect is chosen.
    static func centered(ratio: CGFloat?, in bounds: CGRect, around current: CGRect) -> CGRect {
        guard let ratio, ratio > 0 else { return current }
        var width = current.width, height = current.height
        if width / height > ratio { width = height * ratio } else { height = width / ratio }
        var rect = CGRect(x: current.midX - width / 2, y: current.midY - height / 2, width: width, height: height)
        rect.origin.x = min(max(rect.minX, bounds.minX), bounds.maxX - rect.width)
        rect.origin.y = min(max(rect.minY, bounds.minY), bounds.maxY - rect.height)
        return rect
    }

    /// A box dragged out from `start` to `end`, inside `bounds`.
    static func box(from start: CGPoint, to end: CGPoint, in bounds: CGRect, ratio: CGFloat?) -> CGRect {
        var width = abs(end.x - start.x), height = abs(end.y - start.y)
        if let ratio, ratio > 0 {
            if width / max(height, 0.001) > ratio { height = width / ratio } else { width = height * ratio }
        }
        let left = end.x >= start.x ? start.x : start.x - width
        let top = end.y >= start.y ? start.y : start.y - height
        return CGRect(x: left, y: top, width: width, height: height).intersection(bounds)
    }

    /// Whole pixels: the box snapped outward to the image's pixel grid, in points.
    static func snapped(_ rect: CGRect, scale: CGFloat, in bounds: CGRect) -> CGRect {
        let scale = max(scale, 1)
        let minX = (rect.minX * scale).rounded() / scale, minY = (rect.minY * scale).rounded() / scale
        let maxX = (rect.maxX * scale).rounded() / scale, maxY = (rect.maxY * scale).rounded() / scale
        return CGRect(x: minX, y: minY, width: max(maxX - minX, 1 / scale), height: max(maxY - minY, 1 / scale))
            .intersection(bounds)
    }
}
