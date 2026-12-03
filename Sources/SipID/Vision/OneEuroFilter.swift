import CoreGraphics
import Foundation

/// One Euro filter (Casiez et al., CHI 2012).
/// Heavy smoothing while a target is still (kills jitter), almost no lag while it moves fast.
struct OneEuroFilter {
    var minCutoff: Double
    var beta: Double
    var dCutoff: Double

    private var value: Double?
    private var derivative: Double = 0
    private var lastTime: TimeInterval?

    init(minCutoff: Double = 1.0, beta: Double = 6.0, dCutoff: Double = 1.0) {
        self.minCutoff = minCutoff
        self.beta = beta
        self.dCutoff = dCutoff
    }

    mutating func reset() {
        value = nil
        derivative = 0
        lastTime = nil
    }

    mutating func filter(_ x: Double, at time: TimeInterval) -> Double {
        guard let previous = value, let last = lastTime else {
            value = x
            lastTime = time
            derivative = 0
            return x
        }

        let dt = max(1.0 / 240.0, min(0.25, time - last))
        lastTime = time

        let rawDerivative = (x - previous) / dt
        derivative += Self.alpha(cutoff: dCutoff, dt: dt) * (rawDerivative - derivative)

        let cutoff = minCutoff + beta * abs(derivative)
        let result = previous + Self.alpha(cutoff: cutoff, dt: dt) * (x - previous)
        value = result
        return result
    }

    private static func alpha(cutoff: Double, dt: Double) -> Double {
        let tau = 1.0 / (2.0 * Double.pi * cutoff)
        return 1.0 / (1.0 + tau / dt)
    }
}

/// Filters a rectangle as center + size with One Euro filters and holds it briefly when the target drops out.
struct RectFilter {
    private var cx: OneEuroFilter
    private var cy: OneEuroFilter
    private var w: OneEuroFilter
    private var h: OneEuroFilter
    private(set) var current: CGRect?
    private(set) var lastUpdate: TimeInterval = 0
    var holdDuration: TimeInterval

    init(minCutoff: Double = 1.0, beta: Double = 6.0, holdDuration: TimeInterval = 0.4) {
        cx = OneEuroFilter(minCutoff: minCutoff, beta: beta)
        cy = OneEuroFilter(minCutoff: minCutoff, beta: beta)
        // Size changes are mostly detector noise: smooth them harder.
        w = OneEuroFilter(minCutoff: minCutoff * 0.6, beta: beta * 0.4)
        h = OneEuroFilter(minCutoff: minCutoff * 0.6, beta: beta * 0.4)
        self.holdDuration = holdDuration
    }

    mutating func update(_ target: CGRect?, at time: TimeInterval) -> CGRect? {
        if let target {
            if current != nil, time - lastUpdate > holdDuration {
                resetFilters()
            }
            lastUpdate = time
            let x = cx.filter(Double(target.midX), at: time)
            let y = cy.filter(Double(target.midY), at: time)
            let width = max(0.001, w.filter(Double(target.width), at: time))
            let height = max(0.001, h.filter(Double(target.height), at: time))
            let rect = CGRect(x: x - width / 2, y: y - height / 2, width: width, height: height)
            current = rect
            return rect
        }

        if let current, time - lastUpdate <= holdDuration {
            return current
        }
        reset()
        return nil
    }

    mutating func reset() {
        resetFilters()
        current = nil
        lastUpdate = 0
    }

    private mutating func resetFilters() {
        cx.reset()
        cy.reset()
        w.reset()
        h.reset()
    }
}

/// Same idea for a single point (used for the mouth center).
struct PointFilter {
    private var x: OneEuroFilter
    private var y: OneEuroFilter

    init(minCutoff: Double = 1.2, beta: Double = 8.0) {
        x = OneEuroFilter(minCutoff: minCutoff, beta: beta)
        y = OneEuroFilter(minCutoff: minCutoff, beta: beta)
    }

    mutating func update(_ point: CGPoint, at time: TimeInterval) -> CGPoint {
        CGPoint(x: x.filter(Double(point.x), at: time), y: y.filter(Double(point.y), at: time))
    }

    mutating func reset() {
        x.reset()
        y.reset()
    }
}
