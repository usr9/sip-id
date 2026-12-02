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

    static func viewRect(
        fromMirroredNormalized rect: CGRect,
        videoSize: CGSize,
        in viewSize: CGSize
    ) -> CGRect {
        guard videoSize.width > 0, videoSize.height > 0,
              viewSize.width > 0, viewSize.height > 0 else {
            return CGRect(
                x: rect.origin.x * viewSize.width,
                y: rect.origin.y * viewSize.height,
                width: rect.width * viewSize.width,
                height: rect.height * viewSize.height
            )
        }

        let scale = max(viewSize.width / videoSize.width, viewSize.height / videoSize.height)
        let scaledWidth = videoSize.width * scale
        let scaledHeight = videoSize.height * scale
        let xOffset = (viewSize.width - scaledWidth) * 0.5
        let yOffset = (viewSize.height - scaledHeight) * 0.5

        return CGRect(
            x: xOffset + rect.origin.x * scaledWidth,
            y: yOffset + rect.origin.y * scaledHeight,
            width: rect.width * scaledWidth,
            height: rect.height * scaledHeight
        )
    }

    static func viewPoint(
        fromMirroredNormalized point: CGPoint,
        videoSize: CGSize,
        in viewSize: CGSize
    ) -> CGPoint {
        guard videoSize.width > 0, videoSize.height > 0,
              viewSize.width > 0, viewSize.height > 0 else {
            return CGPoint(x: point.x * viewSize.width, y: point.y * viewSize.height)
        }

        let scale = max(viewSize.width / videoSize.width, viewSize.height / videoSize.height)
        let scaledWidth = videoSize.width * scale
        let scaledHeight = videoSize.height * scale
        let xOffset = (viewSize.width - scaledWidth) * 0.5
        let yOffset = (viewSize.height - scaledHeight) * 0.5

        return CGPoint(
            x: xOffset + point.x * scaledWidth,
            y: yOffset + point.y * scaledHeight
        )
    }

    static func centerDistance(_ a: CGRect, _ b: CGRect) -> CGFloat {
        hypot(a.midX - b.midX, a.midY - b.midY)
    }

    static func isVesselAtMouth(vessel: CGRect, mouth: CGRect, face: CGRect?) -> Bool {
        let expansionX = max(mouth.width * 0.90, 0.048)
        let expansionY = max(mouth.height * 1.45, 0.058)
        let mouthZone = mouth.insetBy(dx: -expansionX, dy: -expansionY)

        if vessel.intersects(mouthZone) {
            return true
        }

        let rimPoint = CGPoint(x: vessel.midX, y: vessel.minY + vessel.height * 0.18)
        let mouthCenter = CGPoint(x: mouth.midX, y: mouth.midY)
        let rimDistance = hypot(rimPoint.x - mouthCenter.x, rimPoint.y - mouthCenter.y)
        let faceScale = face?.width ?? 0.22
        return rimDistance < max(faceScale * 0.55, 0.115)
    }
}
