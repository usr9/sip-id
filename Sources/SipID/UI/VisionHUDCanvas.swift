import AppKit
import QuartzCore
import SwiftUI

extension HUDAccentState {
    var color: Color {
        switch self {
        case .amber: return Color(red: 1.0, green: 0.74, blue: 0.30)
        case .cyan: return Color(red: 0.30, green: 0.86, blue: 1.0)
        case .emerald: return Color(red: 0.20, green: 0.94, blue: 0.66)
        case .verified: return Color(red: 0.24, green: 0.98, blue: 0.68)
        case .rejected: return Color(red: 1.0, green: 0.33, blue: 0.40)
        }
    }

    var secondaryColor: Color {
        switch self {
        case .amber: return Color(red: 1.0, green: 0.52, blue: 0.20)
        case .cyan: return Color(red: 0.40, green: 0.55, blue: 1.0)
        case .emerald, .verified: return Color(red: 0.22, green: 0.80, blue: 1.0)
        case .rejected: return Color(red: 1.0, green: 0.46, blue: 0.24)
        }
    }
}

/// Interpolates tracking geometry at the display refresh rate (60–120 Hz) between 30 fps camera samples,
/// and fades elements in/out instead of popping them.
final class HUDDisplayAnimator {
    private var lastTick: TimeInterval = 0

    var faceRect: CGRect?
    var faceAlpha: Double = 0
    var mouthPoint: CGPoint?
    var mouthAlpha: Double = 0
    var lips: [CGPoint] = []
    var vesselRect: CGRect?
    var vesselAlpha: Double = 0
    var vesselLabel = "GLASS"
    var vesselConfidence: Double = 0
    var vesselOccluded = false
    var ringProgress: Double = 0
    var ringAlpha: Double = 0
    var contactGlow: Double = 0

    func reset() {
        lastTick = 0
        faceRect = nil
        faceAlpha = 0
        mouthPoint = nil
        mouthAlpha = 0
        lips = []
        vesselRect = nil
        vesselAlpha = 0
        vesselConfidence = 0
        vesselOccluded = false
        ringProgress = 0
        ringAlpha = 0
        contactGlow = 0
    }

    func step(frame: VisionTrackingFrame?, sip: SipProgressSnapshot, now: TimeInterval) {
        let dt = lastTick == 0 ? 1.0 / 60.0 : min(0.05, max(0.001, now - lastTick))
        lastTick = now

        let follow = CGFloat(1 - exp(-dt * 22))
        let fadeIn = 1 - exp(-dt * 12)
        let fadeOut = 1 - exp(-dt * 6)

        func approach(_ value: inout Double, to target: Double) {
            value += (target - value) * (target > value ? fadeIn : fadeOut)
        }

        if let target = frame?.faceRect {
            faceRect = faceRect.map { lerp($0, target, follow) } ?? target
            approach(&faceAlpha, to: 1)
        } else {
            approach(&faceAlpha, to: 0)
            if faceAlpha < 0.02 { faceRect = nil }
        }

        if let target = frame?.mouthPoint {
            mouthPoint = mouthPoint.map { CGPoint(x: $0.x + (target.x - $0.x) * follow, y: $0.y + (target.y - $0.y) * follow) } ?? target
            approach(&mouthAlpha, to: 1)
            lips = frame?.lipPoints ?? []
        } else {
            approach(&mouthAlpha, to: 0)
            if mouthAlpha < 0.02 { mouthPoint = nil; lips = [] }
        }

        if let vessel = frame?.vessel {
            vesselRect = vesselRect.map { lerp($0, vessel.rect, follow) } ?? vessel.rect
            vesselLabel = vessel.label
            vesselOccluded = vessel.isOccluded
            vesselConfidence += (Double(vessel.confidence) - vesselConfidence) * fadeIn
            approach(&vesselAlpha, to: vessel.isOccluded ? 0.75 : 1)
        } else {
            approach(&vesselAlpha, to: 0)
            if vesselAlpha < 0.02 { vesselRect = nil; vesselConfidence = 0 }
        }

        let sipping = sip.stage == .sipping || sip.stage == .frozen
        let targetProgress = sip.stage == .sipping ? sip.progress : (sip.stage == .frozen ? 1 : 0)
        ringProgress += (targetProgress - ringProgress) * (1 - exp(-dt * 10))
        approach(&ringAlpha, to: sipping ? 1 : 0)
        approach(&contactGlow, to: sip.isContactActive ? 1 : 0)
    }

    private func lerp(_ a: CGRect, _ b: CGRect, _ t: CGFloat) -> CGRect {
        CGRect(
            x: a.origin.x + (b.origin.x - a.origin.x) * t,
            y: a.origin.y + (b.origin.y - a.origin.y) * t,
            width: a.width + (b.width - a.width) * t,
            height: a.height + (b.height - a.height) * t
        )
    }
}

/// Face ID–style biometric HUD drawn over the live camera at display refresh rate.
/// Reads tracking data straight from the `TrackingStore`, so SwiftUI never diffs the overlay per camera frame.
struct VisionHUDCanvas: View {
    let store: TrackingStore
    let phase: HydrationPhase
    let animator: HUDDisplayAnimator

    var body: some View {
        TimelineView(.animation) { timeline in
            Canvas { context, size in
                let time = timeline.date.timeIntervalSinceReferenceDate
                let (frame, sip) = store.read()
                animator.step(frame: frame, sip: sip, now: CACurrentMediaTime())
                draw(in: &context, size: size, time: time, frame: frame, sip: sip)
            }
        }
        .allowsHitTesting(false)
    }

    private func draw(in context: inout GraphicsContext, size: CGSize, time: TimeInterval, frame: VisionTrackingFrame?, sip: SipProgressSnapshot) {
        let accent = phase.accentState.color
        let videoSize = frame?.videoSize ?? CGSize(width: 1280, height: 720)
        let sipping = sip.stage == .sipping
        let contact = animator.contactGlow

        drawVignette(in: &context, size: size)
        drawViewfinderTicks(in: &context, size: size, color: .white.opacity(0.28))
        drawScanSweep(in: &context, size: size, time: time, accent: accent)

        func toViewRect(_ r: CGRect) -> CGRect { CoordinateMapper.viewRect(fromMirroredNormalized: r, videoSize: videoSize, in: size) }
        func toViewPoint(_ p: CGPoint) -> CGPoint { CoordinateMapper.viewPoint(fromMirroredNormalized: p, videoSize: videoSize, in: size) }

        let faceView = animator.faceRect.map(toViewRect)
        let mouthView = animator.mouthPoint.map(toViewPoint)
        let vesselView = animator.vesselRect.map(toViewRect)

        // Face guide while nobody is in frame
        if faceView == nil || animator.faceAlpha < 0.3 {
            drawFaceGuide(in: &context, size: size, time: time, opacity: 1 - animator.faceAlpha)
        }

        // 1. Face brackets + landmarks
        if let face = faceView, animator.faceAlpha > 0.02 {
            let alpha = animator.faceAlpha
            let color = mix(.white.opacity(0.92), HUDAccentState.emerald.color, contact)
            drawCornerBrackets(in: &context, rect: face.insetBy(dx: -6, dy: -6), color: color.opacity(alpha), cornerLength: min(34, max(16, face.width * 0.16)), lineWidth: 2.2, glow: 10)
            drawTag(in: &context, text: sipping ? "SUBJECT · SIPPING" : "SUBJECT", at: CGPoint(x: face.minX - 6, y: face.minY - 34), accent: color, opacity: alpha)

            if animator.lips.count > 2 {
                var path = Path()
                path.addLines(animator.lips.map(toViewPoint))
                path.closeSubpath()
                context.stroke(path, with: .color(accent.opacity(0.5 * alpha * animator.mouthAlpha)), style: StrokeStyle(lineWidth: 1.2, lineJoin: .round))
            }
            for eye in frame?.eyePoints ?? [] {
                let p = toViewPoint(eye)
                context.fill(Path(ellipseIn: CGRect(x: p.x - 1.1, y: p.y - 1.1, width: 2.2, height: 2.2)), with: .color(.white.opacity(0.32 * alpha)))
            }
        }

        let faceWidth = faceView?.width ?? size.width * 0.22
        let ringRadius = max(34, min(96, faceWidth * 0.36))

        // 2. Mouth reticle (idle) / intake ring (sipping)
        if let mouth = mouthView, animator.mouthAlpha > 0.02 {
            let alpha = animator.mouthAlpha * (1 - animator.ringAlpha * 0.85)
            let pulse = 1 + 0.06 * sin(time * 4.2)
            let r = max(14, ringRadius * 0.42) * pulse
            let color = mix(accent, HUDAccentState.emerald.color, contact)
            context.stroke(Path(ellipseIn: CGRect(x: mouth.x - r, y: mouth.y - r, width: r * 2, height: r * 2)), with: .color(color.opacity(0.5 * alpha)), style: StrokeStyle(lineWidth: 1.2, dash: [3, 4]))
            var ticks = Path()
            for angle in stride(from: 0.0, to: 360.0, by: 90.0) {
                let rad = angle * .pi / 180
                ticks.move(to: CGPoint(x: mouth.x + cos(rad) * (r + 3), y: mouth.y + sin(rad) * (r + 3)))
                ticks.addLine(to: CGPoint(x: mouth.x + cos(rad) * (r + 9), y: mouth.y + sin(rad) * (r + 9)))
            }
            context.stroke(ticks, with: .color(color.opacity(0.8 * alpha)), lineWidth: 1.3)
        }

        // 3. Vessel brackets + tether
        if let vessel = vesselView, animator.vesselAlpha > 0.02 {
            let alpha = animator.vesselAlpha
            let color = mix(HUDAccentState.cyan.color, HUDAccentState.emerald.color, max(contact, sipping ? 0.6 : 0))
            if !animator.vesselOccluded {
                context.fill(Path(roundedRect: vessel, cornerRadius: 12), with: .color(color.opacity(0.07 * alpha)))
            }
            drawCornerBrackets(in: &context, rect: vessel, color: color.opacity(alpha), cornerLength: min(28, max(14, min(vessel.width, vessel.height) * 0.24)), lineWidth: 2.4, glow: 12, dashed: animator.vesselOccluded)
            let text = animator.vesselOccluded
                ? "\(animator.vesselLabel) · AT MOUTH"
                : "\(animator.vesselLabel) · \(Int((animator.vesselConfidence * 100).rounded()))%"
            drawTag(in: &context, text: text, at: CGPoint(x: vessel.minX, y: vessel.minY - 28), accent: color, opacity: alpha)

            if let mouth = mouthView, animator.mouthAlpha > 0.05, !animator.vesselOccluded {
                let rim = CGPoint(x: vessel.midX, y: vessel.minY + vessel.height * 0.12)
                if hypot(rim.x - mouth.x, rim.y - mouth.y) > ringRadius * 0.6 {
                    drawTether(in: &context, from: rim, to: mouth, color: color.opacity(alpha * animator.mouthAlpha * 0.9), active: contact > 0.5, time: time)
                }
            }
        }

        // 4. Intake ring around the mouth while sipping
        if animator.ringAlpha > 0.02 {
            let center = mouthView ?? faceView.map { CGPoint(x: $0.midX, y: $0.minY + $0.height * 0.78) } ?? CGPoint(x: size.width / 2, y: size.height / 2)
            drawIntakeRing(in: &context, center: center, radius: ringRadius, progress: animator.ringProgress, seconds: sip.contactSeconds, alpha: animator.ringAlpha, contact: contact, complete: sip.progress >= 1, time: time)
        }
    }

    // MARK: - Primitives

    private func mix(_ a: Color, _ b: Color, _ t: Double) -> Color {
        if t <= 0.01 { return a }
        if t >= 0.99 { return b }
        let na = NSColor(a), nb = NSColor(b)
        return Color(nsColor: na.blended(withFraction: CGFloat(t), of: nb) ?? na)
    }

    private func drawVignette(in context: inout GraphicsContext, size: CGSize) {
        let rect = CGRect(origin: .zero, size: size)
        context.fill(Path(rect), with: .radialGradient(
            Gradient(colors: [.clear, .clear, .black.opacity(0.38)]),
            center: CGPoint(x: size.width / 2, y: size.height / 2),
            startRadius: 0,
            endRadius: max(size.width, size.height) * 0.68
        ))
    }

    private func drawFaceGuide(in context: inout GraphicsContext, size: CGSize, time: TimeInterval, opacity: Double) {
        guard opacity > 0.02, phase == .scanning else { return }
        let h = size.height * 0.56
        let w = h * 0.74
        let rect = CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2 - size.height * 0.03, width: w, height: h)
        let breathe = 0.55 + 0.25 * sin(time * 2.2)
        context.stroke(Path(ellipseIn: rect), with: .color(.white.opacity(0.22 * opacity * breathe)), style: StrokeStyle(lineWidth: 1.4, dash: [2, 7], dashPhase: CGFloat(time * 14)))
    }

    private func drawTether(in context: inout GraphicsContext, from rim: CGPoint, to mouth: CGPoint, color: Color, active: Bool, time: TimeInterval) {
        var path = Path()
        path.move(to: rim)
        path.addQuadCurve(to: mouth, control: CGPoint(x: (rim.x + mouth.x) / 2, y: min(rim.y, mouth.y) - 28))
        context.stroke(path, with: .color(color.opacity(0.8)), style: StrokeStyle(lineWidth: active ? 2.2 : 1.3, lineCap: .round, dash: [5, 6], dashPhase: -CGFloat(time * 40)))
        context.fill(Path(ellipseIn: CGRect(x: rim.x - 3.5, y: rim.y - 3.5, width: 7, height: 7)), with: .color(color))
    }

    private func drawViewfinderTicks(in context: inout GraphicsContext, size: CGSize, color: Color) {
        let inset: CGFloat = 20, len: CGFloat = 16
        var p = Path()
        p.move(to: CGPoint(x: inset, y: inset + len)); p.addLine(to: CGPoint(x: inset, y: inset)); p.addLine(to: CGPoint(x: inset + len, y: inset))
        p.move(to: CGPoint(x: size.width - inset - len, y: inset)); p.addLine(to: CGPoint(x: size.width - inset, y: inset)); p.addLine(to: CGPoint(x: size.width - inset, y: inset + len))
        p.move(to: CGPoint(x: inset, y: size.height - inset - len)); p.addLine(to: CGPoint(x: inset, y: size.height - inset)); p.addLine(to: CGPoint(x: inset + len, y: size.height - inset))
        p.move(to: CGPoint(x: size.width - inset - len, y: size.height - inset)); p.addLine(to: CGPoint(x: size.width - inset, y: size.height - inset)); p.addLine(to: CGPoint(x: size.width - inset, y: size.height - inset - len))
        context.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: 1.3, lineCap: .round))

        var cross = Path()
        let c = CGPoint(x: size.width / 2, y: size.height / 2)
        cross.move(to: CGPoint(x: c.x - 6, y: c.y)); cross.addLine(to: CGPoint(x: c.x + 6, y: c.y))
        cross.move(to: CGPoint(x: c.x, y: c.y - 6)); cross.addLine(to: CGPoint(x: c.x, y: c.y + 6))
        context.stroke(cross, with: .color(color.opacity(0.5)), lineWidth: 1)
    }

    private func drawScanSweep(in context: inout GraphicsContext, size: CGSize, time: TimeInterval, accent: Color) {
        let verifying = phase == .verifying
        let scanning: Bool
        switch phase {
        case .scanning, .armed: scanning = true
        default: scanning = false
        }
        guard verifying || scanning else { return }

        let period = verifying ? 1.3 : 3.6
        let t = (time.truncatingRemainder(dividingBy: period)) / period
        let wave = verifying ? (sin(t * 2 * .pi) + 1) / 2 : t
        let y = wave * size.height
        let band: CGFloat = verifying ? 90 : 60
        let alpha = verifying ? 0.26 : 0.09
        let rect = CGRect(x: 0, y: y - band, width: size.width, height: band)
        context.fill(Path(rect), with: .linearGradient(
            Gradient(stops: [.init(color: .clear, location: 0), .init(color: accent.opacity(alpha), location: 1)]),
            startPoint: CGPoint(x: 0, y: rect.minY),
            endPoint: CGPoint(x: 0, y: rect.maxY)
        ))
        var line = Path()
        line.move(to: CGPoint(x: 0, y: y))
        line.addLine(to: CGPoint(x: size.width, y: y))
        context.stroke(line, with: .color(accent.opacity(verifying ? 0.85 : 0.3)), lineWidth: verifying ? 1.6 : 1)
    }

    private func drawCornerBrackets(in context: inout GraphicsContext, rect: CGRect, color: Color, cornerLength: CGFloat, lineWidth: CGFloat, glow: CGFloat, dashed: Bool = false) {
        let r = min(10, cornerLength * 0.45)
        let l = cornerLength
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY + l))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + r))
        path.addQuadCurve(to: CGPoint(x: rect.minX + r, y: rect.minY), control: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX + l, y: rect.minY))
        path.move(to: CGPoint(x: rect.maxX - l, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY + r), control: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + l))
        path.move(to: CGPoint(x: rect.maxX, y: rect.maxY - l))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
        path.addQuadCurve(to: CGPoint(x: rect.maxX - r, y: rect.maxY), control: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX - l, y: rect.maxY))
        path.move(to: CGPoint(x: rect.minX + l, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX + r, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY - r), control: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - l))

        let style = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round, dash: dashed ? [4, 4] : [])
        context.drawLayer { layer in
            layer.addFilter(.blur(radius: glow))
            layer.stroke(path, with: .color(color.opacity(0.7)), style: StrokeStyle(lineWidth: lineWidth + 2.5, lineCap: .round))
        }
        context.stroke(path, with: .color(color), style: style)
    }

    private func drawTag(in context: inout GraphicsContext, text: String, at origin: CGPoint, accent: Color, opacity: Double) {
        let resolved = context.resolve(
            Text(text)
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(Color.white.opacity(opacity))
        )
        let textSize = resolved.measure(in: CGSize(width: 320, height: 24))
        let pill = CGRect(x: origin.x, y: max(8, origin.y), width: textSize.width + 22, height: 21)
        let bg = Path(roundedRect: pill, cornerRadius: 10.5)
        context.fill(bg, with: .color(.black.opacity(0.58 * opacity)))
        context.stroke(bg, with: .color(accent.opacity(0.7 * opacity)), lineWidth: 1)
        context.fill(Path(ellipseIn: CGRect(x: pill.minX + 7, y: pill.midY - 2.5, width: 5, height: 5)), with: .color(accent.opacity(opacity)))
        context.draw(resolved, at: CGPoint(x: pill.minX + 16 + textSize.width / 2, y: pill.midY), anchor: .center)
    }

    private func drawIntakeRing(in context: inout GraphicsContext, center: CGPoint, radius: CGFloat, progress: Double, seconds: Double, alpha: Double, contact: Double, complete: Bool, time: TimeInterval) {
        let color = HUDAccentState.emerald.color
        let ring = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)

        // Dark backing disc so the ring reads on any background
        context.fill(Path(ellipseIn: ring.insetBy(dx: -10, dy: -10)), with: .radialGradient(
            Gradient(colors: [.clear, .black.opacity(0.28 * alpha)]),
            center: center, startRadius: radius * 0.6, endRadius: radius + 12
        ))

        // Tick marks (Face ID style)
        var ticks = Path()
        let tickCount = 48
        for i in 0..<tickCount {
            let a = Double(i) / Double(tickCount) * 2 * .pi - .pi / 2
            let filled = Double(i) / Double(tickCount) < progress
            let inner = radius + 6
            let outer = radius + (filled ? 13 : 9)
            ticks.move(to: CGPoint(x: center.x + cos(a) * inner, y: center.y + sin(a) * inner))
            ticks.addLine(to: CGPoint(x: center.x + cos(a) * outer, y: center.y + sin(a) * outer))
        }
        context.stroke(ticks, with: .color(.white.opacity(0.22 * alpha)), lineWidth: 1.4)

        context.stroke(Path(ellipseIn: ring), with: .color(.white.opacity(0.16 * alpha)), lineWidth: 4)

        let clamped = max(0.015, min(1, progress))
        var arc = Path()
        arc.addArc(center: center, radius: radius, startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * clamped), clockwise: false)
        context.drawLayer { layer in
            layer.addFilter(.blur(radius: 10))
            layer.stroke(arc, with: .color(color.opacity(0.9 * alpha)), style: StrokeStyle(lineWidth: 9, lineCap: .round))
        }
        context.stroke(arc, with: .color(color.opacity(alpha)), style: StrokeStyle(lineWidth: 5, lineCap: .round))

        // Leading spark
        let endAngle = (-90 + 360 * clamped) * .pi / 180
        let spark = CGPoint(x: center.x + cos(endAngle) * radius, y: center.y + sin(endAngle) * radius)
        let sparkR = 4.5 + 1.5 * sin(time * 9) * contact
        context.fill(Path(ellipseIn: CGRect(x: spark.x - sparkR, y: spark.y - sparkR, width: sparkR * 2, height: sparkR * 2)), with: .color(.white.opacity(alpha)))

        let label = complete ? "SIP LOGGED · LOWER" : String(format: "SIP %.1fs", seconds)
        drawTag(in: &context, text: label, at: CGPoint(x: center.x - 52, y: center.y + radius + 20), accent: color, opacity: alpha)
    }
}
