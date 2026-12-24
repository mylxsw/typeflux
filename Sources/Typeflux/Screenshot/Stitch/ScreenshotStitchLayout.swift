import CoreGraphics
import Foundation

/// Where every image goes in the joined one. Pure: sizes in, frames out, all in output pixels with
/// the origin at the top left.
struct ScreenshotStitchLayout: Equatable {
    /// The longest side most apps still open; larger results are scaled down to it.
    static let maxDimension: CGFloat = 16384

    /// The joined image's size in pixels, already scaled down when it would pass `maxDimension`.
    var canvas: CGSize
    /// One frame per input, in the same order.
    var frames: [CGRect]
    /// Below 1 when the result was scaled down to fit `maxDimension`.
    var reduction: CGFloat
    /// The size before that reduction.
    var unreducedCanvas: CGSize
    /// Where the canvas starts in the automatic canvas's coordinates, unreduced; zero unless its size was chosen
    /// by hand.
    var canvasOrigin: CGPoint = .zero

    var isReduced: Bool { reduction < 1 }

    // swiftlint:disable function_body_length
    /// - Parameters:
    ///   - sizes: every image's visible part in pixels, after trimming.
    ///   - scale: output pixels per point, for spacing and padding.
    ///   - manualFrames: optional absolute frames in unreduced output pixels; an image with one keeps
    ///     that frame, and the canvas grows right or down when needed to keep it in view.
    ///   - customCanvas: a canvas size chosen by hand; it neither grows nor moves the images.
    static func make(sizes: [CGSize], settings: ScreenshotStitchSettings, scale: CGFloat,
                     maxDimension: CGFloat = Self.maxDimension,
                     manualFrames: [CGRect?] = [],
                     customCanvas: ScreenshotStitchCanvas? = nil) -> ScreenshotStitchLayout {
    // swiftlint:enable function_body_length
        let sizes = sizes.map { CGSize(width: max($0.width, 1), height: max($0.height, 1)) }
        guard !sizes.isEmpty else {
            return ScreenshotStitchLayout(canvas: .zero, frames: [], reduction: 1, unreducedCanvas: .zero)
        }
        let settings = settings.normalized
        let scale = scale.isFinite && scale > 0 ? scale : 1
        let gap = (settings.effectiveSpacing * scale).rounded()
        let pad = (settings.effectivePadding * scale).rounded()
        var frames: [CGRect]
        var content: CGSize
        switch settings.arrangement {
        case .vertical:
            let width = settings.uniformSize ? sizes.map(\.width).min()! : sizes.map(\.width).max()!
            var top: CGFloat = 0
            frames = sizes.map { size in
                let factor = settings.uniformSize ? width / size.width : 1
                let fitted = CGSize(width: (size.width * factor).rounded(), height: (size.height * factor).rounded())
                defer { top += fitted.height + gap }
                return CGRect(x: ((width - fitted.width) / 2).rounded(), y: top, width: fitted.width,
                              height: fitted.height)
            }
            content = CGSize(width: width, height: top - gap)
        case .horizontal:
            let height = settings.uniformSize ? sizes.map(\.height).min()! : sizes.map(\.height).max()!
            var left: CGFloat = 0
            frames = sizes.map { size in
                let factor = settings.uniformSize ? height / size.height : 1
                let fitted = CGSize(width: (size.width * factor).rounded(), height: (size.height * factor).rounded())
                defer { left += fitted.width + gap }
                return CGRect(x: left, y: ((height - fitted.height) / 2).rounded(), width: fitted.width,
                              height: fitted.height)
            }
            content = CGSize(width: left - gap, height: height)
        case .grid:
            let columns = min(settings.columns, sizes.count)
            // Every cell is as wide as the narrowest image (uniform) or the widest one; nothing is enlarged.
            let cell = settings.uniformSize ? sizes.map(\.width).min()! : sizes.map(\.width).max()!
            let fitted = sizes.map { size -> CGSize in
                let factor = settings.uniformSize ? cell / size.width : min(1, cell / size.width)
                return CGSize(width: (size.width * factor).rounded(), height: (size.height * factor).rounded())
            }
            frames = []
            var top: CGFloat = 0
            for start in stride(from: 0, to: fitted.count, by: columns) {
                let row = fitted[start ..< min(start + columns, fitted.count)]
                let rowHeight = row.map(\.height).max() ?? 0
                for (column, size) in row.enumerated() {
                    let left = CGFloat(column) * (cell + gap)
                    frames.append(CGRect(x: left + ((cell - size.width) / 2).rounded(),
                                         y: top + ((rowHeight - size.height) / 2).rounded(),
                                         width: size.width, height: size.height))
                }
                top += rowHeight + gap
            }
            content = CGSize(width: CGFloat(columns) * cell + CGFloat(columns - 1) * gap, height: top - gap)
        }
        frames = frames.map { $0.offsetBy(dx: pad, dy: pad) }
        var unreduced = CGSize(width: content.width + pad * 2, height: content.height + pad * 2)
        let chosen = customCanvas?.rect(in: unreduced)
        let floor: CGFloat = chosen.map { _ in -.greatestFiniteMagnitude } ?? 0
        if !manualFrames.isEmpty {
            for index in frames.indices where index < manualFrames.count {
                guard let manual = manualFrames[index],
                      manual.minX.isFinite, manual.minY.isFinite,
                      manual.width.isFinite, manual.height.isFinite else { continue }
                frames[index] = CGRect(x: max(floor, manual.minX), y: max(floor, manual.minY),
                                       width: max(1, manual.size.width), height: max(1, manual.size.height))
            }
            let maxX = frames.map(\.maxX).max() ?? 0
            let maxY = frames.map(\.maxY).max() ?? 0
            unreduced = CGSize(width: max(unreduced.width, (maxX + pad).rounded(.up)),
                               height: max(unreduced.height, (maxY + pad).rounded(.up)))
        }
        let canvasOrigin = chosen?.origin ?? .zero
        frames = frames.map { $0.offsetBy(dx: -canvasOrigin.x, dy: -canvasOrigin.y) }
        unreduced = chosen?.size ?? unreduced
        let longest = max(unreduced.width, unreduced.height)
        guard longest > maxDimension else {
            return ScreenshotStitchLayout(canvas: unreduced, frames: frames, reduction: 1, unreducedCanvas: unreduced,
                                          canvasOrigin: canvasOrigin)
        }
        let reduction = maxDimension / longest
        let reduced = frames.map {
            CGRect(x: ($0.minX * reduction).rounded(), y: ($0.minY * reduction).rounded(),
                   width: max(1, ($0.width * reduction).rounded()), height: max(1, ($0.height * reduction).rounded()))
        }
        let canvas = CGSize(width: min(maxDimension, (unreduced.width * reduction).rounded()),
                            height: min(maxDimension, (unreduced.height * reduction).rounded()))
        return ScreenshotStitchLayout(canvas: canvas, frames: reduced, reduction: reduction, unreducedCanvas: unreduced,
                                      canvasOrigin: canvasOrigin)
    }

    /// Whether part of an image lies outside the canvas and is lost; only a canvas chosen by hand cuts images off.
    var cutsImages: Bool {
        let bounds = CGRect(origin: .zero, size: canvas).insetBy(dx: -1, dy: -1)
        return frames.contains { !bounds.contains($0) }
    }

    /// The index of the frame under `point` (in canvas pixels), if any.
    func index(at point: CGPoint) -> Int? {
        frames.firstIndex { $0.contains(point) }
    }
}
