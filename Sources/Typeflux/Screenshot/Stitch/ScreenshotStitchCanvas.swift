import CoreGraphics
import Foundation

/// A canvas size chosen by hand, replacing the one that fits the images. The images keep their size: a larger
/// canvas shows more background, a smaller one cuts them off.
struct ScreenshotStitchCanvas: Equatable {
    static let minimumSide: CGFloat = 64

    /// Output pixels before any reduction to `ScreenshotStitchLayout.maxDimension`.
    var size: CGSize
    /// How far the canvas's center is from the images' center; zero for a typed size.
    var offset: CGSize = .zero

    /// The canvas in the coordinates of the automatic one, `base` pixels large with its origin at zero.
    func rect(in base: CGSize) -> CGRect {
        CGRect(x: ((base.width - size.width) / 2 + offset.width).rounded(),
               y: ((base.height - size.height) / 2 + offset.height).rounded(),
               width: size.width, height: size.height)
    }

    /// The canvas covering `rect`, given in the automatic canvas's coordinates.
    static func covering(_ rect: CGRect, in base: CGSize) -> Self {
        let size = CGSize(width: rect.width.rounded(), height: rect.height.rounded())
        return Self(size: size, offset: CGSize(width: rect.minX.rounded() - (base.width - size.width) / 2,
                                               height: rect.minY.rounded() - (base.height - size.height) / 2))
    }

    /// The longest side allowed: the export limit, or more when the images already need more and are scaled down.
    static func maximumSide(for base: CGSize) -> CGFloat {
        max(ScreenshotStitchLayout.maxDimension, base.width, base.height)
    }

    static func clamped(_ side: CGFloat, maximum: CGFloat) -> CGFloat {
        guard side.isFinite else { return minimumSide }
        return min(max(side.rounded(), minimumSide), maximum)
    }

    /// The edge or corner of the canvas being dragged: -1 is the left or top side, 1 the right or bottom one,
    /// 0 neither.
    struct Handle: Hashable, Identifiable {
        var horizontal: Int
        var vertical: Int

        var id: String { "\(horizontal).\(vertical)" }
        var isCorner: Bool { horizontal != 0 && vertical != 0 }

        /// Edges first, so corners lie above them where they meet.
        static let all: [Handle] = [(0, -1), (0, 1), (-1, 0), (1, 0), (-1, -1), (1, -1), (-1, 1), (1, 1)]
            .map { Handle(horizontal: $0.0, vertical: $0.1) }

        /// `rect` with this handle dragged by `delta` pixels; the opposite side stays where it is. With `keepsRatio`
        /// a corner keeps the canvas's proportions.
        func dragging(_ rect: CGRect, by delta: CGSize, maximum: CGFloat, keepsRatio: Bool = false) -> CGRect {
            var delta = delta
            if keepsRatio, isCorner, rect.width > 0, rect.height > 0 {
                let wanted = max((rect.width + delta.width * CGFloat(horizontal)) / rect.width,
                                 (rect.height + delta.height * CGFloat(vertical)) / rect.height)
                let least = ScreenshotStitchCanvas.minimumSide / min(rect.width, rect.height)
                let factor = min(max(wanted, least), maximum / max(rect.width, rect.height))
                delta = CGSize(width: rect.width * (factor - 1) * CGFloat(horizontal),
                               height: rect.height * (factor - 1) * CGFloat(vertical))
            }
            func side(_ low: CGFloat, _ high: CGFloat, _ delta: CGFloat, _ direction: Int) -> (CGFloat, CGFloat) {
                switch direction {
                case -1: (high - ScreenshotStitchCanvas.clamped(high - low - delta, maximum: maximum), high)
                case 1: (low, low + ScreenshotStitchCanvas.clamped(high - low + delta, maximum: maximum))
                default: (low, high)
                }
            }
            let (left, right) = side(rect.minX, rect.maxX, delta.width, horizontal)
            let (top, bottom) = side(rect.minY, rect.maxY, delta.height, vertical)
            return CGRect(x: left, y: top, width: right - left, height: bottom - top)
        }

        /// Where the handle sits on `frame`.
        func point(on frame: CGRect) -> CGPoint {
            CGPoint(x: horizontal < 0 ? frame.minX : horizontal > 0 ? frame.maxX : frame.midX,
                    y: vertical < 0 ? frame.minY : vertical > 0 ? frame.maxY : frame.midY)
        }
    }
}
