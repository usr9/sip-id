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
    let vesselNearMouth: Bool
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
    case drinking(progress: Double, capturedCount: Int)
    case verifying
    case verified(HydrationVerdict)
    case rejected(HydrationVerdict)

    var statusTitle: String {
        switch self {
        case .idle: return "STANDBY"
        case .scanning: return "SIP ID · HYDRATION REQUIRED"
        case .vesselLocked(let label): return "\(label.uppercased()) LOCKED · TAKE A SIP"
        case .drinking(_, let count): return "CAPTURING INTAKE · \(count)/4"
        case .verifying: return "VERIFYING INTAKE…"
        case .verified: return "SIP ID · CONFIRMED"
        case .rejected: return "SIP ID · REJECTED"
        }
    }

    var subtitle: String {
        switch self {
        case .idle: return "Ready"
        case .scanning: return "Raise your bottle or cup into view"
        case .vesselLocked: return "Bring vessel to your lips and sip naturally"
        case .drinking: return "Hold steady — snapping proof sequence"
        case .verifying: return "Vision AI inspecting 4 proof frames"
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
}

final class SipCaptureStateMachine {
    static let targetFrameCount = 4
    private let captureInterval: TimeInterval = 0.72
    private let sipGracePeriod: TimeInterval = 0.90

    private var sipStartTime: TimeInterval?
    private var lastNearMouthTime: TimeInterval = 0
    private var lastCaptureTime: TimeInterval = 0
    private var capturedCount: Int = 0
    private var isLockedForVerdict = false
    private var hadVesselPreviously = false
    private var manualBurstActive = false

    struct StepOutput {
        let phase: HydrationPhase
        let shouldCaptureFrame: Bool
        let captureOffsetSeconds: Double
        let captureIndex: Int
        let completedCapture: Bool
        let vesselJustAcquired: Bool
        let abortedPartialSip: Bool
    }

    func reset() {
        sipStartTime = nil
        lastNearMouthTime = 0
        lastCaptureTime = 0
        capturedCount = 0
        isLockedForVerdict = false
        hadVesselPreviously = false
        manualBurstActive = false
    }

    func triggerManualBurst(timestamp: TimeInterval) {
        guard !isLockedForVerdict else { return }
        manualBurstActive = true
        sipStartTime = timestamp
        lastNearMouthTime = timestamp
        lastCaptureTime = timestamp - captureInterval
        capturedCount = 0
    }

    func enterVerifying() {
        isLockedForVerdict = true
        manualBurstActive = false
    }

    func process(frame: VisionTrackingFrame) -> StepOutput {
        guard !isLockedForVerdict else {
            return StepOutput(
                phase: .verifying,
                shouldCaptureFrame: false,
                captureOffsetSeconds: 0,
                captureIndex: capturedCount,
                completedCapture: false,
                vesselJustAcquired: false,
                abortedPartialSip: false
            )
        }

        let hasVessel = frame.vessel != nil
        let vesselJustAcquired = hasVessel && !hadVesselPreviously
        hadVesselPreviously = hasVessel

        let now = frame.timestamp

        if frame.vesselNearMouth || manualBurstActive {
            lastNearMouthTime = now
            if sipStartTime == nil {
                sipStartTime = now
                lastCaptureTime = now - captureInterval
                capturedCount = 0
            }
        }

        if let start = sipStartTime {
            if manualBurstActive || (now - lastNearMouthTime) <= sipGracePeriod {
                var shouldCapture = false
                var offset: Double = 0
                var nextIndex = capturedCount

                if capturedCount < Self.targetFrameCount && (now - lastCaptureTime) >= captureInterval {
                    shouldCapture = true
                    capturedCount += 1
                    nextIndex = capturedCount
                    lastCaptureTime = now
                    offset = max(0, now - start)
                }

                let totalDuration = captureInterval * Double(Self.targetFrameCount - 1) + 0.35
                let timeProgress = min(1.0, max(0, (now - start) / totalDuration))
                let frameProgress = Double(capturedCount) / Double(Self.targetFrameCount)
                let blendedProgress = min(1.0, max(timeProgress, frameProgress * 0.92))
                let done = capturedCount >= Self.targetFrameCount

                if done {
                    isLockedForVerdict = true
                    manualBurstActive = false
                }

                return StepOutput(
                    phase: done ? .verifying : .drinking(progress: blendedProgress, capturedCount: capturedCount),
                    shouldCaptureFrame: shouldCapture,
                    captureOffsetSeconds: offset,
                    captureIndex: nextIndex,
                    completedCapture: done,
                    vesselJustAcquired: vesselJustAcquired,
                    abortedPartialSip: false
                )
            } else {
                sipStartTime = nil
                capturedCount = 0
                return StepOutput(
                    phase: frame.vessel.map { .vesselLocked(label: $0.label) } ?? .scanning,
                    shouldCaptureFrame: false,
                    captureOffsetSeconds: 0,
                    captureIndex: 0,
                    completedCapture: false,
                    vesselJustAcquired: vesselJustAcquired,
                    abortedPartialSip: true
                )
            }
        }

        if let vessel = frame.vessel {
            return StepOutput(
                phase: .vesselLocked(label: vessel.label),
                shouldCaptureFrame: false,
                captureOffsetSeconds: 0,
                captureIndex: 0,
                completedCapture: false,
                vesselJustAcquired: vesselJustAcquired,
                abortedPartialSip: false
            )
        }

        return StepOutput(
            phase: .scanning,
            shouldCaptureFrame: false,
            captureOffsetSeconds: 0,
            captureIndex: 0,
            completedCapture: false,
            vesselJustAcquired: vesselJustAcquired,
            abortedPartialSip: false
        )
    }
}
