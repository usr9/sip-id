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

    /// Generous approach zone around the mouth/chin so sip capture arms BEFORE the glass
    /// gets pressed directly against the face (where clear glasses often get occluded).
    static func isVesselApproachingMouth(vessel: CGRect, mouth: CGRect, face: CGRect?) -> Bool {
        let faceWidth = face?.width ?? 0.22
        let faceHeight = face?.height ?? 0.30

        let approachZone = CGRect(
            x: mouth.midX - max(mouth.width * 1.6, faceWidth * 0.62),
            y: mouth.midY - max(mouth.height * 1.9, faceHeight * 0.34),
            width: max(mouth.width * 3.2, faceWidth * 1.24),
            height: max(mouth.height * 4.2, faceHeight * 0.78)
        )

        if vessel.intersects(approachZone) {
            return true
        }

        // Check vessel top rim (cup lip / bottle neck) distance to mouth center
        let rimPoint = CGPoint(x: vessel.midX, y: vessel.minY + vessel.height * 0.14)
        let mouthCenter = CGPoint(x: mouth.midX, y: mouth.midY)
        let rimDistance = hypot(rimPoint.x - mouthCenter.x, rimPoint.y - mouthCenter.y)
        return rimDistance < max(faceWidth * 0.78, 0.16)
    }

    /// True if a hand is raised close to the mouth/lower-face zone (catches drinking even when
    /// a clear glass becomes temporarily invisible against the user's face).
    static func isHandAtMouth(hand: CGRect, mouth: CGRect, face: CGRect?) -> Bool {
        let faceWidth = face?.width ?? 0.22
        let mouthZone = mouth.insetBy(
            dx: -max(mouth.width * 1.4, faceWidth * 0.52),
            dy: -max(mouth.height * 1.9, faceWidth * 0.45)
        )
        return hand.intersects(mouthZone) || centerDistance(hand, mouth) < max(faceWidth * 0.68, 0.15)
    }
}
