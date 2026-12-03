import CoreGraphics
import Foundation
import Vision

struct VesselCandidate {
    let rect: CGRect // mirrored top-left normalized
    /// Box confidence × share of drinking-vessel classes (cup + wine glass + bottle, partial bowl/vase).
    /// A clear glass often splits between "cup" and "wine glass"; adding the shares stops it from flickering out.
    let score: Float
    let classScores: [String: Float]

    static let vesselClasses: [String: Float] = [
        "cup": 1.0,
        "wine glass": 1.0,
        "bottle": 1.0,
        "bowl": 0.5,
        "vase": 0.35
    ]

    init(rect: CGRect, score: Float, classScores: [String: Float]) {
        self.rect = rect
        self.score = score
        self.classScores = classScores
    }

    init?(observation: VNRecognizedObjectObservation) {
        // Vision normalizes the per-class label confidences into shares that sum to 1;
        // the real detection confidence is the box confidence. Score = box confidence × vessel share.
        var scores: [String: Float] = [:]
        var share: Float = 0
        for label in observation.labels {
            let id = label.identifier.lowercased()
            if let weight = Self.vesselClasses[id] {
                scores[id] = label.confidence
                share += label.confidence * weight
            }
        }
        guard share > 0.05 else { return nil }
        self.rect = CoordinateMapper.visionToMirroredTopLeft(observation.boundingBox)
        self.score = min(1, observation.confidence * min(1, share))
        self.classScores = scores
    }

    static func displayLabel(for classID: String) -> String {
        switch classID {
        case "bottle": return "BOTTLE"
        case "wine glass": return "GLASS"
        case "cup": return "CUP"
        case "bowl": return "BOWL"
        default: return "VESSEL"
        }
    }
}

/// Single-target tracker for the drinking vessel.
/// - Starts a track only on a confident, confirmed detection; keeps it alive on weak ones (ByteTrack-style).
/// - Prefers the vessel in the user's hand over bottles standing on the desk.
/// - When the glass disappears against the face, a ghost box follows the hand that was holding it.
/// - Class scores are averaged over time, so the label stops flip-flopping between CUP / GLASS / BOTTLE.
final class VesselTracker {
    struct Output {
        let vessel: DetectedVessel?
        let visible: Bool
        let inHand: Bool
        let occludedInHand: Bool
        let confidence: Float
        let label: String?
    }

    var startThreshold: Float = 0.30
    var keepThreshold: Float = 0.10

    private var filter = RectFilter(minCutoff: 0.9, beta: 5.0, holdDuration: 0.6)
    private var trackRect: CGRect?
    private var lastSeenAt: TimeInterval = 0
    private var tentative: (rect: CGRect, at: TimeInterval, hits: Int)?
    private var classEMA: [String: Float] = [:]
    private var confidenceEMA: Float = 0
    private var label = "GLASS"
    private var labelChangedAt: TimeInterval = 0
    private var handOffset: (dx: CGFloat, dy: CGFloat, w: CGFloat, h: CGFloat)?
    private var lastInHandAt: TimeInterval = 0
    private var ghostSince: TimeInterval?

    var lastRect: CGRect? { trackRect }

    func reset() {
        filter.reset()
        trackRect = nil
        lastSeenAt = 0
        tentative = nil
        classEMA = [:]
        confidenceEMA = 0
        label = "GLASS"
        labelChangedAt = 0
        handOffset = nil
        lastInHandAt = 0
        ghostSince = nil
    }

    func update(
        candidates: [VesselCandidate],
        hand: CGRect?,
        mouth: CGPoint?,
        now: TimeInterval,
        videoSize: CGSize
    ) -> Output {
        let size = videoSize.width > 0 ? videoSize : CGSize(width: 1280, height: 720)
        let handPx = hand.map { Geometry.toPixels($0, size) }
        let mouthPx = mouth.map { Geometry.toPixels($0, size) }

        func inHand(_ rect: CGRect) -> Bool {
            guard let handPx else { return false }
            let r = Geometry.toPixels(rect, size)
            let pad = max(handPx.width, handPx.height) * 0.25
            return r.intersects(handPx.insetBy(dx: -pad, dy: -pad))
        }

        func priority(_ c: VesselCandidate) -> Float {
            var p = c.score
            if inHand(c.rect) { p += 0.30 }
            if let mouthPx {
                let r = Geometry.toPixels(c.rect, size)
                let d = Geometry.distance(from: mouthPx, to: r) / max(1, size.width)
                p += Float(max(0, 0.15 - d * 0.6))
            }
            p += Float(min(0.10, c.rect.width * c.rect.height * 1.2))
            return p
        }

        let hasLiveTrack = trackRect != nil && (now - lastSeenAt <= 1.0 || ghostSince != nil)

        // 1. Associate with the existing track (low threshold keeps it alive through motion blur).
        var matched: VesselCandidate?
        if let track = trackRect, hasLiveTrack {
            let trackPx = Geometry.toPixels(track, size)
            let diag = max(1, hypot(trackPx.width, trackPx.height))
            var best: (VesselCandidate, CGFloat)?
            for c in candidates where c.score >= keepThreshold {
                let cPx = Geometry.toPixels(c.rect, size)
                let iou = Geometry.iou(trackPx, cPx)
                let dist = Geometry.centerDistance(trackPx, cPx)
                guard iou >= 0.10 || dist <= diag * 0.9 else { continue }
                let affinity = iou * 2 + CGFloat(c.score) - (dist / diag) * 0.5
                if best == nil || affinity > best!.1 { best = (c, affinity) }
            }
            matched = best?.0

            // The user picked up a different vessel: a strong in-hand candidate beats a desk match.
            if let m = matched, !inHand(m.rect),
               let alt = candidates.filter({ $0.score >= startThreshold && inHand($0.rect) }).max(by: { priority($0) < priority($1) }) {
                matched = alt
                filter.reset()
            }
        }

        // 2. Otherwise start a new track from a confident, confirmed detection.
        if matched == nil {
            let fresh = candidates.filter { $0.score >= startThreshold }.max(by: { priority($0) < priority($1) })
            if let fresh {
                let staleTrack = !hasLiveTrack || now - lastSeenAt > 0.35
                if staleTrack {
                    if fresh.score >= 0.60 {
                        matched = fresh
                        tentative = nil
                    } else if let t = tentative, now - t.at <= 0.30,
                              Geometry.iou(Geometry.toPixels(t.rect, size), Geometry.toPixels(fresh.rect, size)) >= 0.25 {
                        matched = fresh
                        tentative = nil
                    } else {
                        tentative = (fresh.rect, now, 1)
                    }
                    if matched != nil, let old = trackRect,
                       Geometry.iou(Geometry.toPixels(old, size), Geometry.toPixels(fresh.rect, size)) < 0.1 {
                        filter.reset()
                        classEMA = [:]
                        confidenceEMA = 0
                    }
                }
            }
        }

        if let m = matched {
            ghostSince = nil
            trackRect = m.rect
            lastSeenAt = now
            confidenceEMA = confidenceEMA == 0 ? m.score : confidenceEMA * 0.7 + m.score * 0.3
            for (cls, value) in m.classScores {
                classEMA[cls] = (classEMA[cls] ?? value) * 0.75 + value * 0.25
            }
            for key in classEMA.keys where m.classScores[key] == nil {
                classEMA[key] = (classEMA[key] ?? 0) * 0.75
            }
            if let top = classEMA.max(by: { $0.value < $1.value }) {
                let newLabel = VesselCandidate.displayLabel(for: top.key)
                if newLabel != label, now - labelChangedAt > 0.6 {
                    label = newLabel
                    labelChangedAt = now
                }
            }

            let holding = inHand(m.rect)
            if holding, let hand {
                lastInHandAt = now
                handOffset = (
                    dx: (m.rect.midX - hand.midX) / max(0.001, hand.width),
                    dy: (m.rect.midY - hand.midY) / max(0.001, hand.height),
                    w: m.rect.width,
                    h: m.rect.height
                )
            }

            let smoothed = filter.update(m.rect, at: now) ?? m.rect
            return Output(
                vessel: DetectedVessel(label: label, confidence: confidenceEMA, rect: smoothed, isOccluded: false, isHandFallback: false),
                visible: true,
                inHand: holding,
                occludedInHand: false,
                confidence: m.score,
                label: label
            )
        }

        // 3. Not detected: if it was in the hand a moment ago, follow the hand (glass hidden against the face).
        if let hand, let offset = handOffset, trackRect != nil {
            let recentlyHeld = now - lastInHandAt <= 0.6 || ghostSince != nil
            let ghostAge = ghostSince.map { now - $0 } ?? 0
            if recentlyHeld && ghostAge <= 3.5 {
                if ghostSince == nil { ghostSince = now }
                let ghost = CGRect(
                    x: hand.midX + offset.dx * hand.width - offset.w / 2,
                    y: hand.midY + offset.dy * hand.height - offset.h / 2,
                    width: offset.w,
                    height: offset.h
                )
                trackRect = ghost
                let smoothed = filter.update(ghost, at: now) ?? ghost
                return Output(
                    vessel: DetectedVessel(label: label, confidence: confidenceEMA, rect: smoothed, isOccluded: true, isHandFallback: false),
                    visible: false,
                    inHand: true,
                    occludedInHand: true,
                    confidence: 0,
                    label: label
                )
            }
        }
        ghostSince = nil

        // 4. Lost: hold the box briefly so it fades instead of blinking.
        if now - lastSeenAt > 1.0 {
            trackRect = nil
        }
        if let held = filter.update(nil, at: now), trackRect != nil {
            return Output(
                vessel: DetectedVessel(label: label, confidence: confidenceEMA, rect: held, isOccluded: false, isHandFallback: false),
                visible: false,
                inHand: false,
                occludedInHand: false,
                confidence: 0,
                label: label
            )
        }
        return Output(vessel: nil, visible: false, inHand: false, occludedInHand: false, confidence: 0, label: nil)
    }
}
