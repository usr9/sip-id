import AppKit
import CoreGraphics
import Foundation

struct DetectedVessel: Equatable {
    let label: String
    let confidence: Float
    let rect: CGRect // Mirrored top-left normalized [0, 1]
    let isHandFallback: Bool
}

struct VisionTrackingFrame {
    let timestamp: TimeInterval
    let videoSize: CGSize
    let faceRect: CGRect?
    let mouthRect: CGRect?
    let lipPoints: [CGPoint]
    let eyePoints: [CGPoint]
    let vessel: DetectedVessel?
    let handRect: CGRect?
    let vesselNearMouth: Bool
    let handNearMouth: Bool
    let proximityNormalized: CGFloat?
    let fps: Double
}

struct ProofFrame: Identifiable {
    let id = UUID()
    let index: Int
    let offsetSeconds: Double
    let thumbnail: NSImage
    let jpegData: Data
}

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
    case vesselLocked(label: String)
    case drinking(progress: Double, capturedCount: Int, startedAt: TimeInterval, totalDuration: TimeInterval)
    case verifying
    case verified(HydrationVerdict)
    case rejected(HydrationVerdict)

    var statusTitle: String {
        switch self {
        case .idle: return "STANDBY"
        case .scanning: return "SIP ID · SHOW GLASS OR BOTTLE"
        case .vesselLocked(let label): return "\(label.uppercased()) ARMED · RAISE TO DRINK"
        case .drinking(_, let count, _, _): return "DRINKING DETECTED · CAPTURING \(count)/4"
        case .verifying: return "ANALYZING 4 PROOF FRAMES…"
        case .verified: return "SIP ID · CONFIRMED"
        case .rejected: return "SIP ID · TRY AGAIN"
        }
    }

    var subtitle: String {
        switch self {
        case .idle: return "Ready"
        case .scanning: return "Hold your bottle or glass in view so SipID can lock on"
        case .vesselLocked: return "Bring it to your lips — capture starts automatically"
        case .drinking: return "Keep drinking naturally, then lower your glass"
        case .verifying: return "Vision AI verifying your sip sequence"
        case .verified(let v): return v.roast
        case .rejected(let v): return v.roast
        }
    }

    var accentState: HUDAccentState {
        switch self {
        case .idle, .scanning: return .amber
        case .vesselLocked: return .cyan
        case .drinking, .verifying: return .emerald
        case .verified: return .verified
        case .rejected: return .rejected
        }
    }

    /// 0: Face, 1: Vessel Armed, 2: Sip Capture, 3: AI Verify, 4: Confirmed
    var pipelineStepIndex: Int {
        switch self {
        case .idle, .scanning: return 0
        case .vesselLocked: return 1
        case .drinking: return 2
        case .verifying: return 3
        case .verified: return 4
        case .rejected: return 1
        }
    }
}

/// Committed-burst state machine:
/// 1. Arms as soon as a real vessel (glass/cup/bottle) is seen and stays armed for 4.5s.
/// 2. Triggers as soon as the vessel approaches the mouth OR (while armed) a hand raises to the mouth.
/// 3. Once triggered, COMMITS cleanly through all 4 frames (~2.35s total) even if the glass
///    disappears against the user's face mid-sip — and snaps Frame 4 early if the glass lowers back out.
final class SipCaptureStateMachine {
    static let targetFrameCount = 4
    private let captureInterval: TimeInterval = 0.78
    private let vesselArmedWindow: TimeInterval = 4.5
    private let totalBurstDuration: TimeInterval = 2.45

    private var sipStartTime: TimeInterval?
    private var lastCaptureTime: TimeInterval = 0
    private var capturedCount: Int = 0
    private var isLockedForVerdict = false

    private var lastVesselSeenAt: TimeInterval = 0
    private var lastVesselLabel: String = "glass"
    private var hadArmedVesselPreviously = false
    private var sawVesselOccludedOrAtMouth = false

    struct StepOutput {
        let phase: HydrationPhase
        let shouldCaptureFrame: Bool
        let captureOffsetSeconds: Double
        let captureIndex: Int
        let completedCapture: Bool
        let vesselJustAcquired: Bool
    }

    func reset() {
        sipStartTime = nil
        lastCaptureTime = 0
        capturedCount = 0
        isLockedForVerdict = false
        lastVesselSeenAt = 0
        hadArmedVesselPreviously = false
        sawVesselOccludedOrAtMouth = false
    }

    func triggerManualBurst(timestamp: TimeInterval) {
        guard !isLockedForVerdict else { return }
        startCommittedSip(at: timestamp)
    }

    func enterVerifying() {
        isLockedForVerdict = true
    }

    private func startCommittedSip(at timestamp: TimeInterval) {
        sipStartTime = timestamp
        lastCaptureTime = timestamp - captureInterval // capture Frame 1 right away
        capturedCount = 0
        sawVesselOccludedOrAtMouth = false
    }

    func process(frame: VisionTrackingFrame) -> StepOutput {
        guard !isLockedForVerdict else {
            return StepOutput(
                phase: .verifying,
                shouldCaptureFrame: false,
                captureOffsetSeconds: 0,
                captureIndex: capturedCount,
                completedCapture: false,
                vesselJustAcquired: false
            )
        }

        let now = frame.timestamp

        if let vessel = frame.vessel {
            lastVesselSeenAt = now
            lastVesselLabel = vessel.label
        }

        let isArmed = lastVesselSeenAt > 0 && (now - lastVesselSeenAt) <= vesselArmedWindow
        let vesselJustAcquired = isArmed && !hadArmedVesselPreviously
        hadArmedVesselPreviously = isArmed

        // Start committed sip capture when:
        // (a) vessel enters the mouth/chin approach zone, OR
        // (b) vessel was just armed and hand rises to the mouth (covers occluded clear glasses!)
        if sipStartTime == nil {
            let triggeredByVessel = frame.vesselNearMouth
            let triggeredByArmedHand = isArmed && frame.handNearMouth
            if triggeredByVessel || triggeredByArmedHand {
                startCommittedSip(at: now)
            }
        }

        // Committed capture sequence — NEVER aborts if glass gets occluded against the face
        if let start = sipStartTime {
            if frame.vesselNearMouth || frame.handNearMouth || frame.vessel == nil {
                sawVesselOccludedOrAtMouth = true
            }

            let elapsed = max(0, now - start)
            var shouldCapture = false
            var offset: Double = 0
            var nextIndex = capturedCount

            // Snap Frame 4 immediately if we already have 3 frames, >= 1.85s elapsed,
            // and the glass re-appears moving away from the mouth ("moved away" signal!).
            let vesselLoweredAfterSip = capturedCount == (Self.targetFrameCount - 1)
                && elapsed >= 1.85
                && sawVesselOccludedOrAtMouth
                && frame.vessel != nil
                && !frame.vesselNearMouth

            let dueByTimer = (now - lastCaptureTime) >= captureInterval

            if capturedCount < Self.targetFrameCount && (dueByTimer || vesselLoweredAfterSip) {
                shouldCapture = true
                capturedCount += 1
                nextIndex = capturedCount
                lastCaptureTime = now
                offset = elapsed
            }

            let timeProgress = min(1.0, elapsed / totalBurstDuration)
            let frameProgress = Double(capturedCount) / Double(Self.targetFrameCount)
            let progress = min(1.0, max(timeProgress, frameProgress * 0.90))
            let done = capturedCount >= Self.targetFrameCount

            if done {
                isLockedForVerdict = true
            }

            return StepOutput(
                phase: done
                    ? .verifying
                    : .drinking(
                        progress: progress,
                        capturedCount: capturedCount,
                        startedAt: start,
                        totalDuration: totalBurstDuration
                    ),
                shouldCaptureFrame: shouldCapture,
                captureOffsetSeconds: offset,
                captureIndex: nextIndex,
                completedCapture: done,
                vesselJustAcquired: vesselJustAcquired
            )
        }

        if isArmed {
            return StepOutput(
                phase: .vesselLocked(label: lastVesselLabel),
                shouldCaptureFrame: false,
                captureOffsetSeconds: 0,
                captureIndex: 0,
                completedCapture: false,
                vesselJustAcquired: vesselJustAcquired
            )
        }

        return StepOutput(
            phase: .scanning,
            shouldCaptureFrame: false,
            captureOffsetSeconds: 0,
            captureIndex: 0,
            completedCapture: false,
            vesselJustAcquired: vesselJustAcquired
        )
    }
}
