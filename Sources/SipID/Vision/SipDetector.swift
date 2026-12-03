import AppKit
import CoreGraphics
import Foundation

// MARK: - Shared tracking models

struct DetectedVessel: Equatable {
    let label: String
    let confidence: Float
    let rect: CGRect // Mirrored top-left normalized [0, 1]
    /// True while the glass is hidden against the face and the box is following the hand that holds it.
    let isOccluded: Bool
    let isHandFallback: Bool
}

struct VisionTrackingFrame {
    let timestamp: TimeInterval
    let videoSize: CGSize
    let faceRect: CGRect?
    let mouthRect: CGRect?
    let mouthPoint: CGPoint?
    let lipPoints: [CGPoint]
    let eyePoints: [CGPoint]
    let vessel: DetectedVessel?
    let handRect: CGRect?
    let vesselNearMouth: Bool
    let handNearMouth: Bool
    let contact: Bool
    let fps: Double
}

enum ProofRole: String {
    case approach
    case sip
    case release

    var label: String {
        switch self {
        case .approach: return "APPROACH"
        case .sip: return "SIP"
        case .release: return "LOWER"
        }
    }
}

struct ProofFrame: Identifiable, Equatable {
    let id = UUID()
    var index: Int
    let role: ProofRole
    let capturedAt: TimeInterval
    var offsetSeconds: Double
    let thumbnail: NSImage
    let jpegData: Data

    static func == (lhs: ProofFrame, rhs: ProofFrame) -> Bool { lhs.id == rhs.id }
}

/// What the on-device tracker saw during one sip. Sent to the judge as context and used as a fallback verdict.
struct SipEvidence: Equatable {
    var contactSeconds: Double = 0
    var durationSeconds: Double = 0
    var sawVesselAtMouth = false
    var sawVesselInHandAtMouth = false
    var sawOcclusionAtMouth = false
    var vesselLabel = "GLASS"
    var peakVesselConfidence: Float = 0
    var manual = false

    /// Strong enough to unlock on-device when the cloud/local judge is unreachable.
    var isStrong: Bool {
        !manual
            && contactSeconds >= 1.0
            && (sawVesselAtMouth || sawVesselInHandAtMouth)
            && peakVesselConfidence >= 0.30
    }

    var promptSummary: String {
        if manual {
            return "The user triggered capture manually (no automatic sip detection)."
        }
        var parts: [String] = []
        parts.append(String(format: "a %@ was tracked (peak detector confidence %.0f%%)", vesselLabel.lowercased(), Double(peakVesselConfidence) * 100))
        parts.append(String(format: "it stayed at the mouth for about %.1fs", contactSeconds))
        if sawOcclusionAtMouth {
            parts.append("it was briefly hidden against the face, which is normal for clear glasses")
        }
        return "On-device tracker notes (hints only, judge from the images): " + parts.joined(separator: "; ") + "."
    }
}

// MARK: - HUD phase

enum HUDAccentState {
    case amber
    case cyan
    case emerald
    case verified
    case rejected
}

enum HydrationPhase: Equatable {
    case idle
    case scanning
    case armed(label: String)
    case sipping
    case verifying
    case verified(HydrationVerdict)
    case rejected(HydrationVerdict)

    var statusTitle: String {
        switch self {
        case .idle: return "STANDBY"
        case .scanning: return "HYDRATION CHECK"
        case .armed(let label): return "\(label.uppercased()) LOCKED"
        case .sipping: return "SIP IN PROGRESS"
        case .verifying: return "VERIFYING"
        case .verified: return "HYDRATION VERIFIED"
        case .rejected: return "NOT VERIFIED"
        }
    }

    var accentState: HUDAccentState {
        switch self {
        case .idle, .scanning: return .amber
        case .armed: return .cyan
        case .sipping, .verifying: return .emerald
        case .verified: return .verified
        case .rejected: return .rejected
        }
    }

    /// 0: Face, 1: Vessel, 2: Sip, 3: Verify, 4: Done
    var pipelineStepIndex: Int {
        switch self {
        case .idle, .scanning: return 0
        case .armed: return 1
        case .sipping: return 2
        case .verifying: return 3
        case .verified: return 4
        case .rejected: return 1
        }
    }

    var isTerminal: Bool {
        switch self {
        case .verifying, .verified, .rejected: return true
        default: return false
        }
    }
}

// MARK: - Sip episode state machine

struct SipSignals {
    var time: TimeInterval
    var faceVisible: Bool
    /// The detector sees the vessel in this frame (not a ghost box).
    var vesselVisible: Bool
    var vesselLabel: String?
    var vesselConfidence: Float
    var vesselNearMouth: Bool
    var vesselInHand: Bool
    /// The vessel is hidden and its box is following the hand that held it.
    var vesselOccludedInHand: Bool
    var handVisible: Bool
    var handNearMouth: Bool
}

enum SipStage: Equatable {
    case searching
    case armed
    case sipping
    case frozen
}

struct SipProgressSnapshot {
    var stage: SipStage = .searching
    var contactSeconds: Double = 0
    var targetSeconds: Double = 1.6
    var isContactActive = false
    var manual = false

    var progress: Double { min(1, contactSeconds / max(0.1, targetSeconds)) }
}

enum SipMachineEvent: Equatable {
    case armed(label: String)
    case disarmed
    case sipStarted(manual: Bool)
    case capture(role: ProofRole, lookback: TimeInterval)
    case tooShort(seconds: Double)
    case completed(SipEvidence)
}

/// Event-driven sip detector.
///
/// A sip is an *episode*, not a timer: it starts when the vessel (or the hand holding it) reaches the
/// mouth, accumulates real contact time, survives the glass vanishing against the face, and ends when
/// the glass is lowered. Proof frames are taken across the whole episode (approach → sip → lower), so
/// the judge always sees the actual drink no matter how slow or long it was.
final class SipEpisodeMachine {
    struct Config {
        var armedWindow: TimeInterval = 6.0
        var inHandMemory: TimeInterval = 2.5
        var gapTolerance: TimeInterval = 0.55
        var occlusionHold: TimeInterval = 5.0
        var minSip: TimeInterval = 0.8
        var targetSip: TimeInterval = 1.6
        var maxContact: TimeInterval = 12.0
        var firstCaptureDelay: TimeInterval = 0.25
        var captureInterval: TimeInterval = 0.45
        var maxSipCaptures = 24
        var manualDuration: TimeInterval = 2.4
        var approachLookback: TimeInterval = 0.55
    }

    var config: Config

    private(set) var stage: SipStage = .searching
    private(set) var contactSeconds: Double = 0
    private(set) var isContactActive = false

    private var lastTime: TimeInterval?
    private var lastVesselSeenAt: TimeInterval?
    private var lastVesselSeenNearMouth = false
    private var lastVesselInHandAt: TimeInterval?
    private var vesselLabel = "GLASS"
    private var announcedLabel: String?
    private var peakConfidence: Float = 0

    private var sipStartedAt: TimeInterval = 0
    private var lastContactAt: TimeInterval = 0
    private var nextCaptureAt: TimeInterval = 0
    private var sipCaptures = 0
    private var manualUntil: TimeInterval?
    private var isManual = false
    private var pendingManualStart = false
    private var evidence = SipEvidence()

    init(config: Config = Config()) {
        self.config = config
    }

    var snapshot: SipProgressSnapshot {
        SipProgressSnapshot(
            stage: stage,
            contactSeconds: contactSeconds,
            targetSeconds: config.targetSip,
            isContactActive: isContactActive,
            manual: isManual
        )
    }

    func reset() {
        stage = .searching
        contactSeconds = 0
        isContactActive = false
        lastTime = nil
        lastVesselSeenAt = nil
        lastVesselSeenNearMouth = false
        lastVesselInHandAt = nil
        announcedLabel = nil
        peakConfidence = 0
        sipStartedAt = 0
        lastContactAt = 0
        nextCaptureAt = 0
        sipCaptures = 0
        manualUntil = nil
        isManual = false
        pendingManualStart = false
        evidence = SipEvidence()
    }

    func requestManualSip() {
        guard stage != .frozen else { return }
        pendingManualStart = true
    }

    func step(_ s: SipSignals) -> [SipMachineEvent] {
        guard stage != .frozen else {
            lastTime = s.time
            return []
        }

        var events: [SipMachineEvent] = []
        let dt = lastTime.map { min(0.12, max(0, s.time - $0)) } ?? 0
        lastTime = s.time

        if s.vesselVisible {
            lastVesselSeenAt = s.time
            lastVesselSeenNearMouth = s.vesselNearMouth
            if let label = s.vesselLabel { vesselLabel = label }
            peakConfidence = max(peakConfidence, s.vesselConfidence)
        }
        if s.vesselInHand || s.vesselOccludedInHand {
            lastVesselInHandAt = s.time
        }

        let armed = lastVesselSeenAt.map { s.time - $0 <= config.armedWindow } ?? false
        let recentlyInHand = lastVesselInHandAt.map { s.time - $0 <= config.inHandMemory } ?? false

        if pendingManualStart {
            pendingManualStart = false
            manualUntil = s.time + config.manualDuration
            if stage == .sipping {
                isManual = true
                evidence.manual = true
            } else {
                startSip(at: s.time, manual: true, events: &events)
            }
        }

        let manualActive = manualUntil.map { s.time < $0 } ?? false
        let handHoldingVesselAtMouth = armed && s.handNearMouth && (recentlyInHand || s.vesselOccludedInHand)
        let vesselVanishedAtMouth = stage == .sipping
            && !s.vesselVisible
            && lastVesselSeenNearMouth
            && (lastVesselSeenAt.map { s.time - $0 <= config.occlusionHold } ?? false)
            && !(s.handVisible && !s.handNearMouth)
        let contact = manualActive || s.vesselNearMouth || handHoldingVesselAtMouth || vesselVanishedAtMouth
        isContactActive = contact

        if stage == .searching || stage == .armed {
            if contact {
                startSip(at: s.time, manual: false, events: &events)
            } else if armed {
                if stage != .armed || announcedLabel != vesselLabel {
                    stage = .armed
                    announcedLabel = vesselLabel
                    events.append(.armed(label: vesselLabel))
                }
            } else if stage == .armed {
                stage = .searching
                announcedLabel = nil
                peakConfidence = 0
                events.append(.disarmed)
            }
        }

        guard stage == .sipping else { return events }

        if contact {
            contactSeconds += dt
            lastContactAt = s.time
            if s.vesselNearMouth { evidence.sawVesselAtMouth = true }
            if handHoldingVesselAtMouth { evidence.sawVesselInHandAtMouth = true }
            if vesselVanishedAtMouth { evidence.sawOcclusionAtMouth = true }
        }
        evidence.contactSeconds = contactSeconds
        evidence.vesselLabel = vesselLabel
        evidence.peakVesselConfidence = peakConfidence

        if contact, s.time >= nextCaptureAt, sipCaptures < config.maxSipCaptures {
            events.append(.capture(role: .sip, lookback: 0))
            sipCaptures += 1
            nextCaptureAt = s.time + config.captureInterval
        }

        let gap = s.time - lastContactAt
        if contactSeconds >= config.maxContact || (gap > config.gapTolerance && !manualActive) {
            if contactSeconds >= config.minSip || isManual {
                if sipCaptures == 0 {
                    events.append(.capture(role: .sip, lookback: min(1.0, gap)))
                }
                events.append(.capture(role: .release, lookback: 0))
                evidence.durationSeconds = s.time - sipStartedAt
                events.append(.completed(evidence))
                stage = .frozen
                isContactActive = false
            } else {
                events.append(.tooShort(seconds: contactSeconds))
                abandonSip(armed: armed, events: &events)
            }
        }

        return events
    }

    private func startSip(at time: TimeInterval, manual: Bool, events: inout [SipMachineEvent]) {
        stage = .sipping
        sipStartedAt = time
        lastContactAt = time
        contactSeconds = 0
        sipCaptures = 0
        nextCaptureAt = time + config.firstCaptureDelay
        isManual = manual
        evidence = SipEvidence()
        evidence.manual = manual
        evidence.vesselLabel = vesselLabel
        evidence.peakVesselConfidence = peakConfidence
        events.append(.sipStarted(manual: manual))
        events.append(.capture(role: .approach, lookback: config.approachLookback))
    }

    private func abandonSip(armed: Bool, events: inout [SipMachineEvent]) {
        contactSeconds = 0
        sipCaptures = 0
        isManual = false
        manualUntil = nil
        isContactActive = false
        lastVesselSeenNearMouth = false
        if armed {
            stage = .armed
            announcedLabel = vesselLabel
            events.append(.armed(label: vesselLabel))
        } else {
            stage = .searching
            announcedLabel = nil
            events.append(.disarmed)
        }
    }

    /// Picks the final proof set: approach, three evenly spaced sip frames, and the lowering frame.
    static func selectProofFrames(_ frames: [ProofFrame], sipStart: TimeInterval) -> [ProofFrame] {
        let approach = frames.first { $0.role == .approach }
        let sips = frames.filter { $0.role == .sip }
        let release = frames.last { $0.role == .release }

        var chosenSips: [ProofFrame] = sips
        if sips.count > 3 {
            let positions: [Double] = [0.12, 0.5, 0.88]
            var indices: [Int] = []
            for p in positions {
                let idx = Int((p * Double(sips.count - 1)).rounded())
                if !indices.contains(idx) { indices.append(idx) }
            }
            chosenSips = indices.map { sips[$0] }
        }

        var result: [ProofFrame] = []
        if let approach { result.append(approach) }
        result.append(contentsOf: chosenSips)
        if let release { result.append(release) }

        for i in result.indices {
            result[i].index = i + 1
            result[i].offsetSeconds = result[i].capturedAt - sipStart
        }
        return result
    }
}
