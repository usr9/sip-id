import QuartzCore
import SwiftUI

extension HUDAccentState {
    var color: Color {
        switch self {
        case .amber: return Color(red: 1.0, green: 0.72, blue: 0.25)
        case .cyan: return Color(red: 0.24, green: 0.85, blue: 1.0)
        case .emerald: return Color(red: 0.18, green: 0.92, blue: 0.64)
        case .verified: return Color(red: 0.22, green: 0.97, blue: 0.66)
        case .rejected: return Color(red: 1.0, green: 0.30, blue: 0.38)
        }
    }

    var secondaryColor: Color {
        switch self {
        case .amber: return Color(red: 1.0, green: 0.54, blue: 0.18)
        case .cyan: return Color(red: 0.36, green: 0.62, blue: 1.0)
        case .emerald, .verified: return Color(red: 0.20, green: 0.84, blue: 0.96)
        case .rejected: return Color(red: 1.0, green: 0.45, blue: 0.25)
        }
    }
}

/// Interpolates bounding boxes & opacity at native display refresh rate (60–120Hz)
/// so HUD brackets glide smoothly without frame-rate steps or abrupt pops.
final class HUDDisplayAnimator {
    private var lastTick: TimeInterval = 0

    var faceRect: CGRect?
    var faceAlpha: Double = 0

    var mouthRect: CGRect?
    var mouthAlpha: Double = 0

    var vesselRect: CGRect?
    var vesselAlpha: Double = 0
    var vesselLabel: String = "GLASS"
    var vesselConfidence: Double = 0

    var handRect: CGRect?
    var handAlpha: Double = 0


    func reset() {
        lastTick = 0
        faceRect = nil
        faceAlpha = 0
        mouthRect = nil
        mouthAlpha = 0
        vesselRect = nil
        vesselAlpha = 0
        vesselConfidence = 0
        handRect = nil
        handAlpha = 0
    }

    func step(target frame: VisionTrackingFrame?, isDrinking: Bool, now: TimeInterval) {
        let dt = lastTick == 0 ? (1.0 / 60.0) : min(0.05, max(0.001, now - lastTick))
        lastTick = now

        let posFactor = CGFloat(1.0 - exp(-dt * 16.0))
        let fadeIn = 1.0 - exp(-dt * 14.0)
        let fadeOut = 1.0 - exp(-dt * 7.5)

        // Face
        if let targetFace = frame?.faceRect {
            faceRect = faceRect.map { lerpRect($0, targetFace, posFactor) } ?? targetFace
            faceAlpha = min(1.0, faceAlpha + (1.0 - faceAlpha) * fadeIn)
        } else {
            faceAlpha = max(0.0, faceAlpha * (1.0 - fadeOut))
            if faceAlpha < 0.02 { faceRect = nil }
        }

        // Mouth
        if let targetMouth = frame?.mouthRect {
            mouthRect = mouthRect.map { lerpRect($0, targetMouth, posFactor) } ?? targetMouth
            mouthAlpha = min(1.0, mouthAlpha + (1.0 - mouthAlpha) * fadeIn)
        } else {
            mouthAlpha = max(0.0, mouthAlpha * (1.0 - fadeOut))
            if mouthAlpha < 0.02 { mouthRect = nil }
        }

        // Vessel
        if let vessel = frame?.vessel {
            vesselRect = vesselRect.map { lerpRect($0, vessel.rect, posFactor) } ?? vessel.rect
            vesselLabel = vessel.label
            let targetConf = Double(vessel.confidence)
            vesselConfidence = vesselConfidence == 0 ? targetConf : (vesselConfidence + (targetConf - vesselConfidence) * fadeIn)
            vesselAlpha = min(1.0, vesselAlpha + (1.0 - vesselAlpha) * fadeIn)
        } else {
            vesselAlpha = max(0.0, vesselAlpha * (1.0 - fadeOut))
            if vesselAlpha < 0.02 {
                vesselRect = nil
                vesselConfidence = 0
            }
        }

        // Hand (shown smoothly during active sip when glass is occluded against the lips)
        if isDrinking && (frame?.vessel == nil), let targetHand = frame?.handRect {
            handRect = handRect.map { lerpRect($0, targetHand, posFactor) } ?? targetHand
            handAlpha = min(1.0, handAlpha + (1.0 - handAlpha) * fadeIn)
        } else {
            handAlpha = max(0.0, handAlpha * (1.0 - fadeOut))
            if handAlpha < 0.02 { handRect = nil }
        }
    }

    private func lerpRect(_ a: CGRect, _ b: CGRect, _ t: CGFloat) -> CGRect {
        CGRect(
            x: a.origin.x + (b.origin.x - a.origin.x) * t,
            y: a.origin.y + (b.origin.y - a.origin.y) * t,
            width: a.width + (b.width - a.width) * t,
            height: a.height + (b.height - a.height) * t
        )
    }
}

/// 60–120fps Apple VisionOS / Face ID–inspired biometric HUD rendered directly over the webcam feed.
struct VisionHUDCanvas: View {
    let frame: VisionTrackingFrame?
    let phase: HydrationPhase
    let animator: HUDDisplayAnimator

    var body: some View {
        TimelineView(.animation) { timeline in
            let time = timeline.date.timeIntervalSinceReferenceDate
            let mediaNow = CACurrentMediaTime()

            Canvas { context, size in
                let accent = phase.accentState.color
                let isDrinking: Bool
                let smoothProgress: Double
                if case .drinking(let fallbackProgress, _, let startedAt, let totalDuration) = phase {
                    isDrinking = true
                    let liveProgress = min(1.0, max(0.02, (mediaNow - startedAt) / max(0.1, totalDuration)))
                    smoothProgress = max(fallbackProgress * 0.85, liveProgress)
                } else {
                    isDrinking = false
                    smoothProgress = 0
                }

                animator.step(target: frame, isDrinking: isDrinking, now: mediaNow)

                drawViewfinderTicks(in: &context, size: size, color: Color.white.opacity(0.24))
                drawScanSweep(in: &context, size: size, time: time, accent: accent)

                let videoSize = frame?.videoSize ?? CGSize(width: 1280, height: 720)
                let vesselNearMouth = frame?.vesselNearMouth ?? false

                let faceViewRect = animator.faceRect.map {
                    CoordinateMapper.viewRect(fromMirroredNormalized: $0, videoSize: videoSize, in: size)
                }
                let mouthViewRect = animator.mouthRect.map {
                    CoordinateMapper.viewRect(fromMirroredNormalized: $0, videoSize: videoSize, in: size)
                }
                let vesselViewRect = animator.vesselRect.map {
                    CoordinateMapper.viewRect(fromMirroredNormalized: $0, videoSize: videoSize, in: size)
                }
                let handViewRect = animator.handRect.map {
                    CoordinateMapper.viewRect(fromMirroredNormalized: $0, videoSize: videoSize, in: size)
                }

                // 1. Face tracking brackets + subtle Apple Vision landmark geometry
                if let faceRect = faceViewRect, animator.faceAlpha > 0.02 {
                    let alpha = animator.faceAlpha
                    let faceColor: Color = (isDrinking || vesselNearMouth)
                        ? HUDAccentState.emerald.color
                        : Color.white.opacity(0.90)

                    drawCornerBrackets(
                        in: &context,
                        rect: faceRect,
                        color: faceColor.opacity(alpha),
                        cornerLength: min(28, max(16, faceRect.width * 0.14)),
                        lineWidth: 2.2,
                        glowRadius: 9
                    )

                    drawFloatingTag(
                        in: &context,
                        text: isDrinking ? "SUBJECT · SIPPING" : "SUBJECT · LOCKED",
                        anchorTopLeft: CGPoint(x: faceRect.minX, y: max(12, faceRect.minY - 26)),
                        accent: faceColor,
                        opacity: alpha
                    )

                    if let lipPts = frame?.lipPoints, !lipPts.isEmpty {
                        let mappedLips = lipPts.map {
                            CoordinateMapper.viewPoint(fromMirroredNormalized: $0, videoSize: videoSize, in: size)
                        }
                        var lipPath = Path()
                        lipPath.addLines(mappedLips)
                        lipPath.closeSubpath()
                        context.stroke(
                            lipPath,
                            with: .color(accent.opacity(0.55 * alpha)),
                            style: StrokeStyle(lineWidth: 1.2, lineJoin: .round)
                        )
                    }

                    if let eyePts = frame?.eyePoints {
                        for eyePt in eyePts {
                            let pt = CoordinateMapper.viewPoint(fromMirroredNormalized: eyePt, videoSize: videoSize, in: size)
                            let dot = CGRect(x: pt.x - 1.2, y: pt.y - 1.2, width: 2.4, height: 2.4)
                            context.fill(Path(ellipseIn: dot), with: .color(Color.white.opacity(0.35 * alpha)))
                        }
                    }
                }

                // 2. Precision mouth target reticle
                if let mouthRect = mouthViewRect, animator.mouthAlpha > 0.02 {
                    let alpha = animator.mouthAlpha
                    let mouthCenter = CGPoint(x: mouthRect.midX, y: mouthRect.midY)
                    let pulse = 1.0 + 0.07 * sin(time * 4.5)
                    let baseRadius = max(16, min(32, max(mouthRect.width, mouthRect.height) * 0.65)) * pulse
                    let reticleColor = (isDrinking || vesselNearMouth) ? HUDAccentState.emerald.color : accent

                    let outerRing = CGRect(
                        x: mouthCenter.x - baseRadius,
                        y: mouthCenter.y - baseRadius,
                        width: baseRadius * 2,
                        height: baseRadius * 2
                    )
                    context.stroke(
                        Path(ellipseIn: outerRing),
                        with: .color(reticleColor.opacity(0.52 * alpha)),
                        style: StrokeStyle(lineWidth: 1.2, dash: [4, 4])
                    )

                    let tickInner = baseRadius + 2
                    let tickOuter = baseRadius + 7
                    var ticks = Path()
                    ticks.move(to: CGPoint(x: mouthCenter.x - tickOuter, y: mouthCenter.y))
                    ticks.addLine(to: CGPoint(x: mouthCenter.x - tickInner, y: mouthCenter.y))
                    ticks.move(to: CGPoint(x: mouthCenter.x + tickInner, y: mouthCenter.y))
                    ticks.addLine(to: CGPoint(x: mouthCenter.x + tickOuter, y: mouthCenter.y))
                    ticks.move(to: CGPoint(x: mouthCenter.x, y: mouthCenter.y - tickOuter))
                    ticks.addLine(to: CGPoint(x: mouthCenter.x, y: mouthCenter.y - tickInner))
                    ticks.move(to: CGPoint(x: mouthCenter.x, y: mouthCenter.y + tickInner))
                    ticks.addLine(to: CGPoint(x: mouthCenter.x, y: mouthCenter.y + tickOuter))
                    context.stroke(ticks, with: .color(reticleColor.opacity(0.78 * alpha)), lineWidth: 1.2)
                }

                // 3. Smooth gliding vessel brackets + proximity tether
                if let vesselRect = vesselViewRect, animator.vesselAlpha > 0.02 {
                    let alpha = animator.vesselAlpha
                    let vesselColor = (isDrinking || vesselNearMouth)
                        ? HUDAccentState.emerald.color
                        : HUDAccentState.cyan.color

                    let roundedVessel = Path(roundedRect: vesselRect, cornerRadius: 12)
                    context.fill(roundedVessel, with: .color(vesselColor.opacity(0.08 * alpha)))

                    drawCornerBrackets(
                        in: &context,
                        rect: vesselRect,
                        color: vesselColor.opacity(alpha),
                        cornerLength: min(26, max(14, min(vesselRect.width, vesselRect.height) * 0.22)),
                        lineWidth: 2.5,
                        glowRadius: 11
                    )

                    let pct = Int((animator.vesselConfidence * 100).rounded())
                    drawFloatingTag(
                        in: &context,
                        text: "\(animator.vesselLabel) · \(pct)%",
                        anchorTopLeft: CGPoint(x: vesselRect.minX, y: max(12, vesselRect.minY - 26)),
                        accent: vesselColor,
                        opacity: alpha
                    )

                    if let mouthRect = mouthViewRect, animator.mouthAlpha > 0.05 {
                        drawTether(
                            in: &context,
                            from: CGPoint(x: vesselRect.midX, y: vesselRect.minY + vesselRect.height * 0.16),
                            to: CGPoint(x: mouthRect.midX, y: mouthRect.midY),
                            color: vesselColor.opacity(alpha * animator.mouthAlpha),
                            active: isDrinking || vesselNearMouth,
                            time: time
                        )
                    }
                }

                // 4. Smooth occlusion handoff bracket during active sip
                if let handRect = handViewRect, animator.handAlpha > 0.02 {
                    let alpha = animator.handAlpha
                    let lockColor = HUDAccentState.emerald.color
                    drawCornerBrackets(
                        in: &context,
                        rect: handRect,
                        color: lockColor.opacity(0.85 * alpha),
                        cornerLength: 18,
                        lineWidth: 2.0,
                        glowRadius: 9
                    )
                    drawFloatingTag(
                        in: &context,
                        text: "INTAKE LOCK · ACTIVE",
                        anchorTopLeft: CGPoint(x: handRect.minX, y: max(12, handRect.minY - 26)),
                        accent: lockColor,
                        opacity: alpha
                    )
                }

                // 5. Buttery 120fps Face ID radial sip progress ring around mouth
                if isDrinking {
                    let center: CGPoint
                    if let mouthRect = mouthViewRect {
                        center = CGPoint(x: mouthRect.midX, y: mouthRect.midY)
                    } else if let faceRect = faceViewRect {
                        center = CGPoint(x: faceRect.midX, y: faceRect.midY + faceRect.height * 0.18)
                    } else {
                        center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
                    }

                    drawSipProgressRing(
                        in: &context,
                        center: center,
                        radius: 52,
                        progress: smoothProgress,
                        color: HUDAccentState.emerald.color
                    )
                }
            }
        }
        .allowsHitTesting(false)
    }

    // MARK: - Drawing Primitives

    private func drawTether(
        in context: inout GraphicsContext,
        from rimPoint: CGPoint,
        to mouthCenter: CGPoint,
        color: Color,
        active: Bool,
        time: TimeInterval
    ) {
        var tether = Path()
        tether.move(to: rimPoint)
        let control = CGPoint(
            x: (rimPoint.x + mouthCenter.x) * 0.5,
            y: min(rimPoint.y, mouthCenter.y) - 24
        )
        tether.addQuadCurve(to: mouthCenter, control: control)

        context.stroke(
            tether,
            with: .color(color.opacity(0.78)),
            style: StrokeStyle(
                lineWidth: active ? 2.2 : 1.4,
                lineCap: .round,
                dash: [6, 5],
                dashPhase: -CGFloat(time * 38)
            )
        )

        let rimDot = CGRect(x: rimPoint.x - 3.5, y: rimPoint.y - 3.5, width: 7, height: 7)
        context.fill(Path(ellipseIn: rimDot), with: .color(color))
    }

    private func drawViewfinderTicks(in context: inout GraphicsContext, size: CGSize, color: Color) {
        let inset: CGFloat = 18
        let len: CGFloat = 14
        var p = Path()

        p.move(to: CGPoint(x: inset, y: inset + len))
        p.addLine(to: CGPoint(x: inset, y: inset))
        p.addLine(to: CGPoint(x: inset + len, y: inset))

        p.move(to: CGPoint(x: size.width - inset - len, y: inset))
        p.addLine(to: CGPoint(x: size.width - inset, y: inset))
        p.addLine(to: CGPoint(x: size.width - inset, y: inset + len))

        p.move(to: CGPoint(x: inset, y: size.height - inset - len))
        p.addLine(to: CGPoint(x: inset, y: size.height - inset))
        p.addLine(to: CGPoint(x: inset + len, y: size.height - inset))

        p.move(to: CGPoint(x: size.width - inset - len, y: size.height - inset))
        p.addLine(to: CGPoint(x: size.width - inset, y: size.height - inset))
        p.addLine(to: CGPoint(x: size.width - inset, y: size.height - inset - len))

        context.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
    }

    private func drawScanSweep(in context: inout GraphicsContext, size: CGSize, time: TimeInterval, accent: Color) {
        let isVerifying: Bool
        let isScanning: Bool
        switch phase {
        case .verifying:
            isVerifying = true
            isScanning = false
        case .scanning, .vesselLocked:
            isVerifying = false
            isScanning = true
        default:
            isVerifying = false
            isScanning = false
        }

        guard isVerifying || isScanning else { return }

        let speed = isVerifying ? 1.45 : 0.42
        let wave = (sin(time * speed * .pi) + 1.0) * 0.5
        let y = wave * size.height
        let bandHeight: CGFloat = isVerifying ? 84 : 52
        let alpha = isVerifying ? 0.28 : 0.10

        let bandRect = CGRect(x: 0, y: y - bandHeight * 0.5, width: size.width, height: bandHeight)
        let gradient = Gradient(stops: [
            .init(color: .clear, location: 0.0),
            .init(color: accent.opacity(alpha), location: 0.5),
            .init(color: .clear, location: 1.0)
        ])
        context.fill(
            Path(bandRect),
            with: .linearGradient(
                gradient,
                startPoint: CGPoint(x: 0, y: bandRect.minY),
                endPoint: CGPoint(x: 0, y: bandRect.maxY)
            )
        )

        var line = Path()
        line.move(to: CGPoint(x: 0, y: y))
        line.addLine(to: CGPoint(x: size.width, y: y))
        context.stroke(line, with: .color(accent.opacity(isVerifying ? 0.85 : 0.28)), lineWidth: isVerifying ? 1.6 : 1.0)
    }

    private func drawCornerBrackets(
        in context: inout GraphicsContext,
        rect: CGRect,
        color: Color,
        cornerLength: CGFloat,
        lineWidth: CGFloat,
        glowRadius: CGFloat
    ) {
        let r: CGFloat = min(10, cornerLength * 0.45)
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

        let style = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)

        context.drawLayer { glowLayer in
            glowLayer.addFilter(.blur(radius: glowRadius))
            glowLayer.stroke(path, with: .color(color.opacity(0.65)), style: StrokeStyle(lineWidth: lineWidth + 2.5, lineCap: .round))
        }

        context.stroke(path, with: .color(color), style: style)
    }

    private func drawFloatingTag(
        in context: inout GraphicsContext,
        text: String,
        anchorTopLeft: CGPoint,
        accent: Color,
        opacity: Double
    ) {
        let resolved = context.resolve(
            Text(text)
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(Color.white.opacity(opacity))
        )
        let textSize = resolved.measure(in: CGSize(width: 260, height: 24))
        let pillRect = CGRect(
            x: anchorTopLeft.x,
            y: anchorTopLeft.y,
            width: textSize.width + 18,
            height: 20
        )

        let bgPath = Path(roundedRect: pillRect, cornerRadius: 10)
        context.fill(bgPath, with: .color(Color.black.opacity(0.62 * opacity)))
        context.stroke(bgPath, with: .color(accent.opacity(0.75 * opacity)), lineWidth: 1.0)

        let dotRect = CGRect(x: pillRect.minX + 6, y: pillRect.midY - 2.5, width: 5, height: 5)
        context.fill(Path(ellipseIn: dotRect), with: .color(accent.opacity(opacity)))

        context.draw(
            resolved,
            at: CGPoint(x: pillRect.minX + 14 + textSize.width * 0.5, y: pillRect.midY),
            anchor: .center
        )
    }

    private func drawSipProgressRing(
        in context: inout GraphicsContext,
        center: CGPoint,
        radius: CGFloat,
        progress: Double,
        color: Color
    ) {
        let clamped = max(0.02, min(1.0, progress))
        let ringRect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)

        context.stroke(
            Path(ellipseIn: ringRect),
            with: .color(Color.white.opacity(0.18)),
            style: StrokeStyle(lineWidth: 4.5)
        )

        var arc = Path()
        arc.addArc(
            center: center,
            radius: radius,
            startAngle: .degrees(-90),
            endAngle: .degrees(-90 + 360 * clamped),
            clockwise: false
        )

        context.drawLayer { glowLayer in
            glowLayer.addFilter(.blur(radius: 9))
            glowLayer.stroke(arc, with: .color(color.opacity(0.82)), style: StrokeStyle(lineWidth: 8, lineCap: .round))
        }

        context.stroke(arc, with: .color(color), style: StrokeStyle(lineWidth: 5.0, lineCap: .round))
    }
}
