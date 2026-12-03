import AppKit
import Combine
import Foundation
import SwiftUI

enum UnlockReason {
    case verified
    case bypass
    case autoTimeout
    case snooze
}

@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    let settings = SettingsStore.shared
    let cameraPipeline = CameraPipeline()
    let hudAnimator = HUDDisplayAnimator()

    // Countdown
    @Published var isPaused = false
    @Published private(set) var isSystemSuspended = false
    @Published var secondsUntilNextBreak: Int
    @Published var deferredNotice: String?

    // Lock
    @Published private(set) var isLocked = false
    @Published private(set) var isDismissing = false
    @Published var lockElapsedSeconds = 0
    @Published var phase: HydrationPhase = .idle
    @Published var proofFrames: [ProofFrame] = []
    @Published var coachFlash: String?
    @Published var judgeWarning: String?
    @Published var canRetryJudge = false
    @Published var lastVerdict: HydrationVerdict?

    // Telemetry (low-rate on purpose: never re-render the overlay at camera rate)
    @Published var engineStatus: DetectorEngineStatus = .loading
    @Published var cameraStatus: CameraStatus = .idle
    @Published var faceVisible = false
    @Published var fps = 0

    // Effects
    @Published var shutterFlashOpacity = 0.0
    @Published var rejectShakeValue: CGFloat = 0
    @Published var bypassHoldProgress = 0.0
    @Published var isHoldingBypass = false

    private var nextCheckAt: Date
    private var frozenRemaining: TimeInterval?
    private var suspendReasons = Set<String>()
    private var lockStartedAt: Date?
    private var lastEpisode: (frames: [ProofFrame], evidence: SipEvidence)?
    private var shutterSoundsThisSip = 0

    private var tickTimer: Timer?
    private var bypassTimer: Timer?
    private var verifyTask: Task<Void, Never>?
    private var postVerdictTask: Task<Void, Never>?
    private var healthTask: Task<Void, Never>?
    private var coachFlashTask: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()
    private var tickCount = 0
    private var systemObservers: [NSObjectProtocol] = []

    private init() {
        let interval = TimeInterval(max(1, SettingsStore.shared.intervalMinutes) * 60)
        nextCheckAt = Date().addingTimeInterval(interval)
        secondsUntilNextBreak = Int(interval)
        cameraPipeline.onEvent = { [weak self] event in
            MainActor.assumeIsolated {
                self?.handle(event)
            }
        }
        bindSettings()
        observeSystem()
        startTicking()
    }

    // MARK: - Derived

    var lockRemainingSeconds: Int { max(0, settings.lockDurationSeconds - lockElapsedSeconds) }

    var canUseEmergencyBypass: Bool {
        lockElapsedSeconds >= settings.lockDurationSeconds || cameraStatus.isBlocked
    }

    var activeJudgeDisplayName: String { settings.judgeDisplayName }

    var formattedCountdown: String {
        String(format: "%02d:%02d", secondsUntilNextBreak / 60, secondsUntilNextBreak % 60)
    }

    var countdownCaption: String {
        if isPaused { return "PAUSED" }
        if isSystemSuspended { return "PAUSED WHILE AWAY" }
        return "NEXT HYDRATION CHECK"
    }

    var coachMessage: String {
        if let coachFlash { return coachFlash }
        switch phase {
        case .idle:
            return ""
        case .scanning:
            switch cameraStatus {
            case .denied: return "Camera access is off. Enable SipID in System Settings → Privacy → Camera."
            case .unavailable: return "No camera available. You can skip this check."
            case .starting, .idle: return "Starting camera…"
            case .running: return faceVisible ? "Hold your glass or bottle up to the camera" : "Center your face in the frame"
            }
        case .armed(let label):
            return "\(label.capitalized) locked. Bring it to your lips and take a real sip."
        case .sipping:
            return "Keep drinking. Lower it when you're done."
        case .verifying:
            return settings.judgeProvider == .localOnly ? "Checking your sip…" : "Analyzing proof frames with \(settings.judgeProvider.shortLabel.capitalized)…"
        case .verified(let v), .rejected(let v):
            return v.roast
        }
    }

    // MARK: - Lock lifecycle

    func triggerLockNow() {
        guard !isLocked else { return }
        if CameraPipeline.cameraAuthorization == .notDetermined {
            // Ask before covering the screen, so the system prompt is never hidden behind the lock.
            CameraPipeline.requestCameraAccess { [weak self] _ in
                MainActor.assumeIsolated { self?.engageLock() }
            }
        } else {
            engageLock()
        }
    }

    private func engageLock() {
        guard !isLocked else { return }
        verifyTask?.cancel()
        postVerdictTask?.cancel()
        stopBypassHold()

        isLocked = true
        isDismissing = false
        lockStartedAt = Date()
        lockElapsedSeconds = 0
        phase = .scanning
        proofFrames = []
        lastEpisode = nil
        lastVerdict = nil
        coachFlash = nil
        judgeWarning = nil
        canRetryJudge = false
        deferredNotice = nil
        faceVisible = false
        hudAnimator.reset()

        cameraPipeline.setStartThreshold(settings.detectorConfidenceThreshold)
        cameraPipeline.setSipTiming(minSip: settings.minSipSeconds)
        cameraPipeline.start()
        OverlayWindowController.shared.show(appState: self)
        SoundFX.shared.play(.lockEngage)
        checkJudgeHealth()
    }

    func unlock(_ reason: UnlockReason) {
        guard isLocked else { return }
        verifyTask?.cancel()
        postVerdictTask?.cancel()
        healthTask?.cancel()
        stopBypassHold()

        if reason == .bypass || reason == .autoTimeout {
            settings.recordSkippedCheck()
        }

        isLocked = false
        isDismissing = true
        cameraPipeline.stop()
        if reason != .snooze {
            scheduleNextCheck(after: TimeInterval(max(1, settings.intervalMinutes) * 60))
        }

        OverlayWindowController.shared.dismiss { [weak self] in
            guard let self, !self.isLocked else { return }
            self.isDismissing = false
            self.phase = .idle
            self.proofFrames = []
            self.coachFlash = nil
            self.hudAnimator.reset()
        }
    }

    func snooze(minutes: Int = 5) {
        if isLocked { unlock(.snooze) }
        scheduleNextCheck(after: TimeInterval(max(1, minutes) * 60))
    }

    func togglePause() {
        isPaused.toggle()
        updateFreeze()
    }

    func resetBreakTimer() {
        scheduleNextCheck(after: TimeInterval(max(1, settings.intervalMinutes) * 60))
    }

    func triggerManualSipCapture() {
        guard isLocked else { return }
        switch phase {
        case .verifying, .verified:
            return
        case .rejected:
            resetAttempt()
        default:
            break
        }
        cameraPipeline.requestManualSip()
    }

    func tryAgain() {
        guard isLocked else { return }
        resetAttempt()
    }

    func retryJudge() {
        guard canRetryJudge, let episode = lastEpisode, isLocked else { return }
        postVerdictTask?.cancel()
        proofFrames = episode.frames
        runJudge(frames: episode.frames, evidence: episode.evidence)
    }

    func switchJudgeProvider(_ provider: JudgeProvider) {
        settings.judgeProvider = provider
        judgeWarning = nil
        if isLocked { checkJudgeHealth() }
    }

    // MARK: - Emergency bypass

    func startBypassHold() {
        guard !isHoldingBypass, canUseEmergencyBypass else { return }
        isHoldingBypass = true
        bypassHoldProgress = 0
        bypassTimer?.invalidate()
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.bypassHoldProgress = min(1.0, self.bypassHoldProgress + 1.0 / 120.0)
                if self.bypassHoldProgress >= 1.0 {
                    self.stopBypassHold()
                    self.unlock(.bypass)
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        bypassTimer = timer
    }

    func stopBypassHold() {
        isHoldingBypass = false
        bypassTimer?.invalidate()
        bypassTimer = nil
        withAnimation(.easeOut(duration: 0.2)) {
            bypassHoldProgress = 0
        }
    }

    // MARK: - Countdown

    private func scheduleNextCheck(after seconds: TimeInterval) {
        nextCheckAt = Date().addingTimeInterval(seconds)
        if frozenRemaining != nil { frozenRemaining = seconds }
        secondsUntilNextBreak = Int(seconds.rounded())
    }

    private func updateFreeze() {
        let shouldFreeze = isPaused || isSystemSuspended
        if shouldFreeze, frozenRemaining == nil {
            frozenRemaining = max(1, nextCheckAt.timeIntervalSinceNow)
        } else if !shouldFreeze, let remaining = frozenRemaining {
            nextCheckAt = Date().addingTimeInterval(remaining)
            frozenRemaining = nil
        }
    }

    private func startTicking() {
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.tick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        tickTimer = timer
    }

    private func tick() {
        tickCount += 1
        if tickCount % 120 == 0 { settings.rollDayIfNeeded() }

        if isLocked {
            if let start = lockStartedAt {
                let elapsed = Int(Date().timeIntervalSince(start))
                if elapsed != lockElapsedSeconds { lockElapsedSeconds = elapsed }
            }
            if settings.lockMode == .autoUnlockAfterTimeout, lockElapsedSeconds >= settings.lockDurationSeconds {
                switch phase {
                case .verifying, .verified: break
                default: unlock(.autoTimeout)
                }
            }
            return
        }

        if let frozen = frozenRemaining {
            secondsUntilNextBreak = Int(frozen.rounded(.up))
            return
        }

        let remaining = nextCheckAt.timeIntervalSinceNow
        let display = max(0, Int(remaining.rounded(.up)))
        if display != secondsUntilNextBreak { secondsUntilNextBreak = display }

        if remaining <= 0, !isDismissing {
            if settings.deferDuringCalls, CameraPipeline.isCameraBusyElsewhere() {
                // Never hijack a video call: try again in two minutes.
                deferredNotice = "Camera busy (call?) · postponed 2 min"
                scheduleNextCheck(after: 120)
            } else {
                deferredNotice = nil
                triggerLockNow()
            }
        }
    }

    // MARK: - System events (sleep, screen lock, user switch)

    private func observeSystem() {
        let ws = NSWorkspace.shared.notificationCenter
        let pairs: [(Notification.Name, String, Bool)] = [
            (NSWorkspace.screensDidSleepNotification, "display", true),
            (NSWorkspace.screensDidWakeNotification, "display", false),
            (NSWorkspace.willSleepNotification, "sleep", true),
            (NSWorkspace.didWakeNotification, "sleep", false),
            (NSWorkspace.sessionDidResignActiveNotification, "session", true),
            (NSWorkspace.sessionDidBecomeActiveNotification, "session", false)
        ]
        for (name, reason, suspend) in pairs {
            systemObservers.append(ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setSuspended(reason, suspend) }
            })
        }

        let dnc = DistributedNotificationCenter.default()
        systemObservers.append(dnc.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setSuspended("screenLock", true) }
        })
        systemObservers.append(dnc.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setSuspended("screenLock", false) }
        })
    }

    private func setSuspended(_ reason: String, _ suspended: Bool) {
        let wasSuspended = !suspendReasons.isEmpty
        if suspended { suspendReasons.insert(reason) } else { suspendReasons.remove(reason) }
        let nowSuspended = !suspendReasons.isEmpty
        guard wasSuspended != nowSuspended else { return }

        isSystemSuspended = nowSuspended
        updateFreeze()

        if isLocked {
            if nowSuspended {
                cameraPipeline.stop() // camera light off while you're away
            } else {
                cameraPipeline.start()
                if !phase.isTerminal { resetAttempt() }
            }
        }
    }

    // MARK: - Settings

    private func bindSettings() {
        settings.$detectorConfidenceThreshold
            .sink { [weak self] value in self?.cameraPipeline.setStartThreshold(value) }
            .store(in: &cancellables)
        settings.$minSipSeconds
            .sink { [weak self] value in self?.cameraPipeline.setSipTiming(minSip: value) }
            .store(in: &cancellables)
        settings.$intervalMinutes
            .dropFirst()
            .sink { [weak self] minutes in
                guard let self, !self.isLocked else { return }
                self.scheduleNextCheck(after: TimeInterval(max(1, minutes) * 60))
            }
            .store(in: &cancellables)
    }

    // MARK: - Pipeline events

    private func handle(_ event: PipelineEvent) {
        switch event {
        case .engine(let status):
            engineStatus = status
        case .camera(let status):
            cameraStatus = status
        case .faceVisibility(let visible):
            faceVisible = visible
        case .fps(let value):
            fps = value
        case .machine(let machineEvent):
            handleMachine(machineEvent)
        case .frameCaptured(let frame):
            guard isLocked, phase == .sipping || phase == .verifying else { return }
            withAnimation(.spring(response: 0.3, dampingFraction: 0.78)) {
                proofFrames.append(frame)
            }
            flashShutter()
            if shutterSoundsThisSip < 5 {
                shutterSoundsThisSip += 1
                SoundFX.shared.play(.shutter)
            }
        case .episodeReady(let frames, let evidence):
            guard isLocked, phase == .verifying else { return }
            withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) {
                proofFrames = frames
            }
            lastEpisode = (frames, evidence)
            runJudge(frames: frames, evidence: evidence)
        }
    }

    private func handleMachine(_ event: SipMachineEvent) {
        guard isLocked else { return }
        if case .rejected = phase { return }
        if phase == .verifying || phase.isTerminal { return }

        switch event {
        case .armed(let label):
            if phase == .scanning { SoundFX.shared.play(.vesselAcquired) }
            phase = .armed(label: label)
        case .disarmed:
            phase = .scanning
        case .sipStarted:
            proofFrames = []
            shutterSoundsThisSip = 0
            coachFlash = nil
            phase = .sipping
            SoundFX.shared.play(.sipStart)
        case .capture:
            break
        case .tooShort:
            withAnimation(.easeOut(duration: 0.2)) { proofFrames = [] }
            showCoachFlash("Too quick. Keep it at your lips for a real sip.")
            SoundFX.shared.play(.tooShort)
        case .completed:
            phase = .verifying
            SoundFX.shared.play(.captureComplete)
        }
    }

    private func showCoachFlash(_ text: String, seconds: Double = 2.6) {
        coachFlash = text
        coachFlashTask?.cancel()
        coachFlashTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.coachFlash = nil
        }
    }

    private func flashShutter() {
        shutterFlashOpacity = 0.28
        withAnimation(.easeOut(duration: 0.25)) {
            shutterFlashOpacity = 0
        }
    }

    // MARK: - Judge

    private func checkJudgeHealth() {
        healthTask?.cancel()
        guard let judge = settings.makeJudge() else { return }
        let fallback = settings.onDeviceFallback
        healthTask = Task { [weak self] in
            let health = await judge.healthCheck()
            guard !Task.isCancelled, let self, self.isLocked else { return }
            if health.ok {
                self.judgeWarning = nil
                await judge.prewarm()
            } else {
                self.judgeWarning = health.message + (fallback ? " · on-device fallback active" : "")
            }
        }
    }

    private func runJudge(frames: [ProofFrame], evidence: SipEvidence) {
        verifyTask?.cancel()
        phase = .verifying
        canRetryJudge = false

        guard let judge = settings.makeJudge() else {
            let verdict = HydrationVerdict(
                verified: true,
                confidence: 0.8,
                vessel: evidence.vesselLabel.lowercased(),
                vesselAtLips: true,
                observations: String(format: "On-device check: %.1fs of contact at the mouth.", evidence.contactSeconds),
                roast: "Sip registered on-device. Stay hydrated.",
                providerLabel: "ON-DEVICE",
                source: .onDevice
            )
            verifyTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 600_000_000)
                guard !Task.isCancelled else { return }
                self?.applyVerdict(verdict)
            }
            return
        }

        let budget: Double = settings.judgeProvider == .ollama ? 75 : 28
        verifyTask = Task { [weak self] in
            do {
                let verdict = try await withTimeout(seconds: budget) {
                    try await judge.verifyWithRetry(frames: frames, evidence: evidence)
                }
                guard !Task.isCancelled, let self, self.isLocked else { return }
                self.handleJudgeVerdict(verdict, evidence: evidence)
            } catch {
                guard !Task.isCancelled, let self, self.isLocked else { return }
                self.handleJudgeFailure(error, evidence: evidence, judgeLabel: judge.displayLabel)
            }
        }
    }

    private func handleJudgeVerdict(_ raw: HydrationVerdict, evidence: SipEvidence) {
        var verdict = raw
        // Tie-breaker: the judge was unsure, but on-device tracking clearly saw the vessel at the mouth.
        if !verdict.verified, verdict.sipProbability >= 0.45, evidence.isStrong, settings.onDeviceFallback {
            verdict.verified = true
            verdict.source = .judgeWithLocalSupport
            verdict.roast = "Close call. On-device tracking backs your sip."
        }
        applyVerdict(verdict)
    }

    private func handleJudgeFailure(_ error: Error, evidence: SipEvidence, judgeLabel: String) {
        let judgeError = JudgeError.from(urlError: error)
        if settings.onDeviceFallback, evidence.isStrong {
            applyVerdict(HydrationVerdict(
                verified: true,
                confidence: 0.7,
                vessel: evidence.vesselLabel.lowercased(),
                vesselAtLips: true,
                observations: String(format: "Judge unavailable (%@). On-device tracking saw %.1fs at the mouth.", judgeError.shortLabel, evidence.contactSeconds),
                roast: "Judge offline. Your sip still counts.",
                providerLabel: "ON-DEVICE",
                source: .onDevice
            ))
            return
        }
        canRetryJudge = true
        applyVerdict(HydrationVerdict(
            verified: false,
            confidence: 0,
            vessel: "none",
            observations: judgeError.localizedDescription,
            roast: "Couldn't reach the judge. Retry, or take another sip.",
            providerLabel: judgeLabel,
            source: .error
        ))
    }

    private func applyVerdict(_ verdict: HydrationVerdict) {
        guard isLocked else { return }
        lastVerdict = verdict
        postVerdictTask?.cancel()

        if verdict.verified {
            withAnimation(.spring(response: 0.45, dampingFraction: 0.75)) {
                phase = .verified(verdict)
            }
            settings.recordVerifiedSip()
            SoundFX.shared.play(.verified)
            postVerdictTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 1_900_000_000)
                guard !Task.isCancelled else { return }
                self?.unlock(.verified)
            }
        } else {
            withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
                phase = .rejected(verdict)
            }
            withAnimation(.easeInOut(duration: 0.5)) { rejectShakeValue += 1 }
            SoundFX.shared.play(.rejected)
            let delay: Double = verdict.source == .error ? 8.0 : 4.2
            postVerdictTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard !Task.isCancelled, let self, self.isLocked else { return }
                self.resetAttempt()
            }
        }
    }

    private func resetAttempt() {
        postVerdictTask?.cancel()
        verifyTask?.cancel()
        canRetryJudge = false
        withAnimation(.easeOut(duration: 0.25)) {
            proofFrames = []
            phase = .scanning
        }
        cameraPipeline.resetEpisode()
    }
}

struct JudgeTimeoutError: LocalizedError {
    let seconds: Double
    var errorDescription: String? { "Judge took longer than \(Int(seconds))s" }
}

/// Races an async operation against a deadline.
func withTimeout<T: Sendable>(seconds: Double, _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            throw JudgeTimeoutError(seconds: seconds)
        }
        defer { group.cancelAll() }
        guard let result = try await group.next() else { throw JudgeTimeoutError(seconds: seconds) }
        return result
    }
}
