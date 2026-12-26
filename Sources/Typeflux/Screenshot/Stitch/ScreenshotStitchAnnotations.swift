import CoreGraphics
import Foundation

/// Geometry in logical points on the current stitch surface. Image marks live in source pixels,
/// so trimming or moving an image can change their projection without changing the marks.
struct ScreenshotStitchAnnotationGeometry: Equatable {
    struct Image: Equatable {
        let id: UUID
        let visible: CGRect
        let toSurface: CGAffineTransform
    }

    var bounds: CGRect
    var canvasToSurface: CGAffineTransform
    var images: [Image]

    init(size: CGSize, extent: CGRect, frames: [CGRect], ids: [UUID], trims: [Int],
         sourceSizes: [CGSize], visibleHeights: [Int], pixelsPerPoint: CGFloat, outputScale: CGFloat) {
        let points = 1 / pixelsPerPoint
        bounds = CGRect(origin: .zero, size: CGSize(width: size.width * points, height: size.height * points))
        canvasToSurface = CGAffineTransform(translationX: -extent.minX / outputScale, y: -extent.minY / outputScale)
        images = ids.indices.compactMap { index in
            let frame = frames[index].applying(CGAffineTransform(scaleX: points, y: points))
            guard frame.width > 0, frame.height > 0, visibleHeights[index] > 0 else { return nil }
            let scaleX = frame.width / max(1, sourceSizes[index].width)
            let scaleY = frame.height / CGFloat(visibleHeights[index])
            let transform = CGAffineTransform(a: scaleX, b: 0, c: 0, d: scaleY,
                                              tx: frame.minX, ty: frame.minY - CGFloat(trims[index]) * scaleY)
            return Image(id: ids[index], visible: frame, toSurface: transform)
        }
    }

    func transform(for owner: UUID?) -> CGAffineTransform? {
        guard let owner else { return canvasToSurface }
        return images.first { $0.id == owner }?.toSurface
    }
}

struct ScreenshotStitchMark: Equatable {
    struct Fragment: Equatable {
        var owner: UUID?
        var annotation: ScreenshotAnnotation
    }

    struct Projection {
        let owner: UUID?
        let annotation: ScreenshotAnnotation
        let clip: CGRect?

        func contains(_ point: CGPoint, includesInterior: Bool = false) -> Bool {
            guard clip?.contains(point) ?? true else { return false }
            return annotation.contains(point) || (includesInterior && annotation.shapePath?.contains(point) == true)
        }
    }

    let id: UUID
    var fragments: [Fragment]

    static func reference(_ annotation: ScreenshotAnnotation) -> CGPoint {
        switch annotation.kind {
        case let .arrow(_, end), let .line(_, end): end
        case let .callout(anchor, _, _, _): anchor
        default: CGPoint(x: annotation.frame.midX, y: annotation.frame.midY)
        }
    }

    init(_ annotation: ScreenshotAnnotation, in geometry: ScreenshotStitchAnnotationGeometry) {
        id = annotation.id
        if let mosaic = annotation.mosaic {
            let path = mosaic.maskPath
            fragments = geometry.images.compactMap { image in
                let rect = image.visible.intersection(geometry.bounds)
                guard !rect.isEmpty, mosaic.frame.intersects(rect),
                      path.intersects(CGPath(rect: rect, transform: nil)) else { return nil }
                return Fragment(owner: image.id, annotation: annotation.duplicate().mapped(by: image.toSurface.inverted()))
            }
        } else {
            let image = geometry.images.last { $0.visible.contains(Self.reference(annotation)) }
            let transform = image?.toSurface ?? geometry.canvasToSurface
            fragments = [Fragment(owner: image?.id, annotation: annotation.mapped(by: transform.inverted()))]
        }
    }

    func project(in geometry: ScreenshotStitchAnnotationGeometry) -> [Projection] {
        fragments.compactMap { fragment in
            guard let transform = geometry.transform(for: fragment.owner) else { return nil }
            let annotation = fragment.annotation.mapped(by: transform)
            guard let owner = fragment.owner,
                  let image = geometry.images.first(where: { $0.id == owner }) else {
                return Projection(owner: nil, annotation: annotation, clip: nil)
            }
            if annotation.isMosaic {
                let clip = image.visible.intersection(geometry.bounds)
                guard !clip.isEmpty, clip.intersects(annotation.frame) else { return nil }
                return Projection(owner: owner, annotation: annotation, clip: clip)
            }
            // A reference in the trimmed rows disappears. Callout boxes and arrow tails can
            // extend past the image's edges while the reference is still visible.
            let referenceY = Self.reference(annotation).y
            guard referenceY >= image.visible.minY - 0.001, referenceY <= image.visible.maxY + 0.001 else { return nil }
            return Projection(owner: owner, annotation: annotation, clip: nil)
        }
    }

    mutating func edit(from old: ScreenshotAnnotation, to new: ScreenshotAnnotation, owner: UUID?,
                       in geometry: ScreenshotStitchAnnotationGeometry) {
        guard let oldMosaic = old.mosaic, let newMosaic = new.mosaic else {
            guard let transform = geometry.transform(for: fragments.first?.owner) else { return }
            fragments[0].annotation = new.mapped(by: transform.inverted())
            return
        }
        for index in fragments.indices {
            let fragment = fragments[index]
            guard let transform = geometry.transform(for: fragment.owner) else { continue }
            if fragment.owner == owner {
                fragments[index].annotation = new.identified(as: fragment.annotation.id).mapped(by: transform.inverted())
                continue
            }
            let projected = fragment.annotation.mapped(by: transform)
            var moved = projected
            if oldMosaic.shape != newMosaic.shape {
                let before = oldMosaic.frame, after = newMosaic.frame
                let target = CGRect(x: projected.frame.minX + after.minX - before.minX,
                                    y: projected.frame.minY + after.minY - before.minY,
                                    width: projected.frame.width * after.width / max(before.width, 0.001),
                                    height: projected.frame.height * after.height / max(before.height, 0.001))
                moved = moved.resized(from: projected.frame, to: target)
            }
            guard var mosaic = moved.mosaic else { continue }
            mosaic.effect = newMosaic.effect
            mosaic.strength = newMosaic.strength
            if let runs = newMosaic.textRuns {
                mosaic.textRuns = runs.filter { mosaic.frame.intersects($0) }
                if mosaic.textRuns?.isEmpty == true { mosaic.textRuns = nil }
            } else if oldMosaic.textRuns != nil {
                mosaic.textRuns = nil
            }
            mosaic.textHeight = newMosaic.textHeight
            if case let .brush(points, _) = mosaic.shape, case let .brush(_, width) = newMosaic.shape {
                mosaic.shape = .brush(points, width: width)
            }
            moved.kind = .mosaic(mosaic)
            moved.style = new.style
            fragments[index].annotation = moved.mapped(by: transform.inverted())
        }
    }
}
