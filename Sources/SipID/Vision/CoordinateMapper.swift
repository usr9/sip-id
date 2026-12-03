import CoreGraphics
import Foundation

/// Converts Apple Vision normalized coordinates (origin bottom-left, unmirrored)
/// into mirrored top-left normalized coordinates and SwiftUI view-space geometry
/// matching `AVLayerVideoGravity.resizeAspectFill`.
enum CoordinateMapper {
    static func visionToMirroredTopLeft(_ rect: CGRect) -> CGRect {
        let mirroredX = 1.0 - rect.origin.x - rect.width
        let flippedY = 1.0 - rect.origin.y - rect.height
        return CGRect(
            x: max(0, min(1, mirroredX)),
            y: max(0, min(1, flippedY)),
            width: max(0, min(1, rect.width)),
            height: max(0, min(1, rect.height))
        )
    }

    static func visionToMirroredTopLeft(_ point: CGPoint) -> CGPoint {
        CGPoint(
            x: max(0, min(1, 1.0 - point.x)),
            y: max(0, min(1, 1.0 - point.y))
        )
    }

    private static func fillTransform(videoSize: CGSize, viewSize: CGSize) -> (scale: CGFloat, xOffset: CGFloat, yOffset: CGFloat, w: CGFloat, h: CGFloat)? {
        guard videoSize.width > 0, videoSize.height > 0, viewSize.width > 0, viewSize.height > 0 else {
            return nil
        }
        let scale = max(viewSize.width / videoSize.width, viewSize.height / videoSize.height)
        let scaledWidth = videoSize.width * scale
        let scaledHeight = videoSize.height * scale
        return (scale, (viewSize.width - scaledWidth) * 0.5, (viewSize.height - scaledHeight) * 0.5, scaledWidth, scaledHeight)
    }

    static func viewRect(fromMirroredNormalized rect: CGRect, videoSize: CGSize, in viewSize: CGSize) -> CGRect {
        guard let t = fillTransform(videoSize: videoSize, viewSize: viewSize) else {
            return CGRect(
                x: rect.origin.x * viewSize.width,
                y: rect.origin.y * viewSize.height,
                width: rect.width * viewSize.width,
                height: rect.height * viewSize.height
            )
        }
        return CGRect(
            x: t.xOffset + rect.origin.x * t.w,
            y: t.yOffset + rect.origin.y * t.h,
            width: rect.width * t.w,
            height: rect.height * t.h
        )
    }

    static func viewPoint(fromMirroredNormalized point: CGPoint, videoSize: CGSize, in viewSize: CGSize) -> CGPoint {
        guard let t = fillTransform(videoSize: videoSize, viewSize: viewSize) else {
            return CGPoint(x: point.x * viewSize.width, y: point.y * viewSize.height)
        }
        return CGPoint(x: t.xOffset + point.x * t.w, y: t.yOffset + point.y * t.h)
    }
}

/// Isotropic (pixel-space) geometry helpers. Normalized coordinates stretch x vs y by the
/// 16:9 aspect ratio, so every distance test is done in video pixels instead.
enum Geometry {
    static func toPixels(_ rect: CGRect, _ size: CGSize) -> CGRect {
        CGRect(x: rect.minX * size.width, y: rect.minY * size.height, width: rect.width * size.width, height: rect.height * size.height)
    }

    static func toPixels(_ point: CGPoint, _ size: CGSize) -> CGPoint {
        CGPoint(x: point.x * size.width, y: point.y * size.height)
    }

    /// Distance from a point to the closest edge of a rect (0 when inside).
    static func distance(from point: CGPoint, to rect: CGRect) -> CGFloat {
        let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
        let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
        return hypot(dx, dy)
    }

    static func centerDistance(_ a: CGRect, _ b: CGRect) -> CGFloat {
        hypot(a.midX - b.midX, a.midY - b.midY)
    }

    static func iou(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let inter = a.intersection(b)
        guard !inter.isNull, inter.width > 0, inter.height > 0 else { return 0 }
        let interArea = inter.width * inter.height
        let union = a.width * a.height + b.width * b.height - interArea
        return union > 0 ? interArea / union : 0
    }
}
