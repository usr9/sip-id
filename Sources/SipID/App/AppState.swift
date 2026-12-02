import AppKit
import Combine
import Foundation
import SwiftUI

@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    let settings = SettingsStore.shared
    let cameraPipeline = CameraPipeline()
    let hudAnimator = HUDDisplayAnimator()

    @Published var isLocked: Bool = false
    @Published var isPaused: Bool = false
    @Published var secondsUntilNextBreak: Int
    @Published var lockElapsedSeconds: Int = 0

    @Published var phase: HydrationPhase = .idle
    @Published var latestFrame: VisionTrackingFrame?
    @Published var proofFrames: [ProofFrame] = []
    @Published var engineStatus: DetectorEngineStatus = .visionHandFallback
    @Published var shutterFlashOpacity: Double = 0.0
    @Published var rejectShakeValue: CGFloat = 0.0
    @Published var judgeErrorMessage: String?

    @Published var bypassHoldProgress: Double = 0.0
    @Published var isHoldingBypass: Bool = false

    private let stateMachine = SipCaptureStateMachine()
    private var tickTimer: Timer?
    private var bypassTimer: Timer?
    private var verifyTask: Task<Void, Never>?
    private var postVerdictTask: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()

    private init() {
        self.secondsUntilNextBreak = SettingsStore.shared.intervalMinutes * 60
        bindPipeline()
        bindSettings()
        startMasterTimer()
    }

    var lockRemainingSeconds: Int {
        max(0, settings.lockDurationSeconds - lockElapsedSeconds)
    }

    var canUseEmergencyBypass: Bool {
        lockElapsedSeconds >= settings.lockDurationSeconds
    }

    var activeJudgeDisplayName: String {
        switch settings.judgeProvider {
        case .gemini:
            return "GEMINI · \(settings.geminiModel.uppercased())"
        case .ollama:
            return "OLLAMA · \(settings.ollamaModel.uppercased())"
        case .localOnly:
            return "VISION ONLY"
        }
    }

    var formattedCountdown: String {
        let mins = secondsUntilNextBreak / 60
        let secs = secondsUntilNextBreak % 60
        return String(format: "%02d:%02d", mins, secs)
    }

    // MARK: - Lock Lifecycle

    func triggerLockNow() {
        guard !isLocked else { return }
        verifyTask?.cancel()
        postVerdictTask?.cancel()
        stopBypassHold()

        isLocked = true
        lockElapsedSeconds = 0
        proofFrames = []
        latestFrame = nil
        judgeErrorMessage = nil
        phase = .scanning
        stateMachine.reset()
        hudAnimator.reset()

        cameraPipeline.setConfidenceThreshold(settings.detectorConfidenceThreshold)
        cameraPipeline.start()
        OverlayWindowController.shared.show(appState: self)
        SoundFX.shared.playLockEngage()
    }

    func unlock(resetBreakTimer: Bool = true) {
        verifyTask?.cancel()
        postVerdictTask?.cancel()
        stopBypassHold()

        isLocked = false
        phase = .idle
        proofFrames = []
        latestFrame = nil
        judgeErrorMessage = nil
        stateMachine.reset()
        hudAnimator.reset()

        cameraPipeline.stop()
        OverlayWindowController.shared.hide()

        if resetBreakTimer {
            secondsUntilNextBreak = max(1, settings.intervalMinutes) * 60
        }
    }

    func snooze(minutes: Int = 5) {
        if isLocked {
            unlock(resetBreakTimer: false)
        }
        secondsUntilNextBreak = max(60, minutes * 60)
    }

    func togglePause() {
        isPaused.toggle()
    }

    func resetBreakTimer() {
        secondsUntilNextBreak = max(1, settings.intervalMinutes) * 60
    }

    func triggerManualSipCapture() {
        guard isLocked else { return }
        if case .verifying = phase { return }
        if case .verified = phase { return }

        judgeErrorMessage = nil
        proofFrames = []
        stateMachine.triggerManualBurst(timestamp: CACurrentMediaTime())
    }

    func switchJudgeProvider(_ provider: JudgeProvider) {
        settings.judgeProvider = provider
        judgeErrorMessage = nil
    }

    func startBypassHold() {
        guard !isHoldingBypass else { return }
        isHoldingBypass = true
        bypassHoldProgress = 0
        bypassTimer?.invalidate()
        bypassTimer = Timer.scheduledTimer(withTimeInterval: 0.04, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.bypassHoldProgress = min(1.0, self.bypassHoldProgress + 0.02)
                if self.bypassHoldProgress >= 1.0 {
                    self.stopBypassHold()
                    self.unlock(resetBreakTimer: true)
                }
            }
        }
        if let bypassTimer {
            RunLoop.main.add(bypassTimer, forMode: .common)
        }
    }

    func stopBypassHold() {
        isHoldingBypass = false
        bypassTimer?.invalidate()
        bypassTimer = nil
        withAnimation(.easeOut(duration: 0.15)) {
            bypassHoldProgress = 0
        }
    }

    // MARK: - Bindings & Timers

    private func bindPipeline() {
        cameraPipeline.onEngineStatusChanged = { [weak self] status in
            Task { @MainActor in
                self?.engineStatus = status
            }
        }

        cameraPipeline.onTrackingFrame = { [weak self] frame in
            Task { @MainActor in
                self?.handleTrackingFrame(frame)
            }
        }
    }

    private func bindSettings() {
        settings.$detectorConfidenceThreshold
            .sink { [weak self] threshold in
                self?.cameraPipeline.setConfidenceThreshold(threshold)
            }
            .store(in: &cancellables)

        settings.$intervalMinutes
            .dropFirst()
            .sink { [weak self] mins in
                guard let self, !self.isLocked else { return }
                self.secondsUntilNextBreak = max(1, mins) * 60
            }
            .store(in: &cancellables)
    }

    private func startMasterTimer() {
        tickTimer?.invalidate()
        tickTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.handleSecondTick()
            }
        }
        if let tickTimer {
            RunLoop.main.add(tickTimer, forMode: .common)
        }
    }

    private func handleSecondTick() {
        if isLocked {
            lockElapsedSeconds += 1
            if settings.lockMode == .autoUnlockAfterTimeout &&
                lockElapsedSeconds >= settings.lockDurationSeconds {
                switch phase {
                case .verifying, .verified:
                    break
                default:
                    unlock(resetBreakTimer: true)
                }
            }
            return
        }

        guard !isPaused else { return }
        if secondsUntilNextBreak > 1 {
            secondsUntilNextBreak -= 1
        } else {
            secondsUntilNextBreak = 0
            triggerLockNow()
        }
    }

    // MARK: - Tracking & Verification

    private func handleTrackingFrame(_ frame: VisionTrackingFrame) {
        guard isLocked else { return }
        latestFrame = frame

        switch phase {
        case .verifying, .verified, .rejected:
            return
        default:
            break
        }

        let step = stateMachine.process(frame: frame)

        if step.vesselJustAcquired {
            SoundFX.shared.playVesselAcquired()
        }


        if step.shouldCaptureFrame {
            if let snapshot = cameraPipeline.captureProofSnapshot(
                index: step.captureIndex,
                offsetSeconds: step.captureOffsetSeconds
            ) {
                proofFrames.append(snapshot)
                triggerShutterFlash()
                SoundFX.shared.playShutterTick()
            }
        }

        phase = step.phase

        if step.completedCapture {
            runJudgeVerification(frames: proofFrames)
        }
    }

    private func triggerShutterFlash() {
        shutterFlashOpacity = 0.34
        withAnimation(.easeOut(duration: 0.22)) {
            shutterFlashOpacity = 0.0
        }
    }

    private func triggerRejectShake() {
        withAnimation(.easeInOut(duration: 0.45)) {
            rejectShakeValue += 1
        }
    }

    private func runJudgeVerification(frames: [ProofFrame]) {
        verifyTask?.cancel()
        judgeErrorMessage = nil
        phase = .verifying
        stateMachine.enterVerifying()

        let provider = settings.judgeProvider
        let geminiKey = settings.effectiveGeminiKey
        let geminiModel = settings.geminiModel
        let ollamaURL = settings.ollamaBaseURL
        let ollamaModel = settings.ollamaModel

        verifyTask = Task { [weak self] in
            guard let self else { return }

            do {
                let verdict: HydrationVerdict
                switch provider {
                case .gemini:
                    let judge = GeminiJudge(apiKey: geminiKey, model: geminiModel)
                    verdict = try await judge.verify(frames: frames)
                case .ollama:
                    let judge = OllamaJudge(baseURL: ollamaURL, model: ollamaModel)
                    verdict = try await judge.verify(frames: frames)
                case .localOnly:
                    try await Task.sleep(nanoseconds: 750_000_000)
                    verdict = HydrationVerdict(
                        verified: true,
                        confidence: 0.92,
                        vessel: "bottle",
                        roast: "Hydration verified locally via Apple Vision.",
                        providerLabel: "APPLE VISION"
                    )
                }

                guard !Task.isCancelled, self.isLocked else { return }
                self.handleVerdict(verdict)
            } catch {
                guard !Task.isCancelled, self.isLocked else { return }
                self.judgeErrorMessage = error.localizedDescription
                let fallbackVerdict = HydrationVerdict(
                    verified: false,
                    confidence: 0,
                    vessel: "none",
                    roast: error.localizedDescription,
                    providerLabel: provider.shortLabel
                )
                self.phase = .rejected(fallbackVerdict)
                self.triggerRejectShake()
                SoundFX.shared.playRejected()
                self.scheduleResetAfterRejection(delaySeconds: 3.6)
            }
        }
    }

    private func handleVerdict(_ verdict: HydrationVerdict) {
        if verdict.verified {
            phase = .verified(verdict)
            settings.recordVerifiedSip()
            SoundFX.shared.playVerified()

            postVerdictTask?.cancel()
            postVerdictTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 1_750_000_000)
                guard !Task.isCancelled else { return }
                self?.unlock(resetBreakTimer: true)
            }
        } else {
            phase = .rejected(verdict)
            triggerRejectShake()
            SoundFX.shared.playRejected()
            scheduleResetAfterRejection(delaySeconds: 3.2)
        }
    }

    private func scheduleResetAfterRejection(delaySeconds: Double) {
        postVerdictTask?.cancel()
        postVerdictTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000))
            guard !Task.isCancelled, let self, self.isLocked else { return }
            self.proofFrames = []
            self.stateMachine.reset()
        hudAnimator.reset()
            self.phase = .scanning
        }
    }
}
