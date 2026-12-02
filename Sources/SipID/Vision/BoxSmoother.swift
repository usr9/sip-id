import CoreGraphics
import Foundation

struct BoxSmoother {
    private var currentRect: CGRect?
    private var lastUpdateTime: TimeInterval = 0
    private let alpha: CGFloat
    private let holdDuration: TimeInterval

    init(alpha: CGFloat = 0.34, holdDuration: TimeInterval = 0.38) {
        self.alpha = alpha
        self.holdDuration = holdDuration
    }

    mutating func update(with target: CGRect?, timestamp: TimeInterval) -> CGRect? {
        if let target {
            lastUpdateTime = timestamp
            if let existing = currentRect {
                let smoothed = CGRect(
                    x: lerp(existing.origin.x, target.origin.x, alpha),
                    y: lerp(existing.origin.y, target.origin.y, alpha),
                    width: lerp(existing.width, target.width, alpha),
                    height: lerp(existing.height, target.height, alpha)
                )
                currentRect = smoothed
                return smoothed
            } else {
                currentRect = target
                return target
            }
        } else {
            if let existing = currentRect, (timestamp - lastUpdateTime) <= holdDuration {
                return existing
            }
            currentRect = nil
            return nil
        }
    }

    mutating func reset() {
        currentRect = nil
        lastUpdateTime = 0
    }

    private func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat {
        a + (b - a) * t
    }
}
