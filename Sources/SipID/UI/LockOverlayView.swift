import AppKit
import SwiftUI

struct ShakeEffect: GeometryEffect {
    var amount: CGFloat = 12
    var shakesPerUnit: CGFloat = 3
    var animatableData: CGFloat

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: amount * sin(animatableData * .pi * shakesPerUnit), y: 0))
    }
}

struct LockOverlayView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var settings: SettingsStore
    @State var appeared = false

    private var accent: Color { appState.phase.accentState.color }

    var body: some View {
        ZStack {
            VisualEffectBlurView(material: .fullScreenUI, blendingMode: .behindWindow, state: .active)
                .ignoresSafeArea()
            Color.black.opacity(0.52).ignoresSafeArea()
            RadialGradient(
                colors: [accent.opacity(0.22), appState.phase.accentState.secondaryColor.opacity(0.06), .clear],
                center: .center,
                startRadius: 120,
                endRadius: 900
            )
            .ignoresSafeArea()
            .animation(.easeInOut(duration: 0.6), value: appState.phase.accentState)

            GeometryReader { geo in
                let width = min(geo.size.width * 0.6, 1160, max(520, (geo.size.height - 360) * 16 / 9))
                VStack(spacing: 14) {
                    topIsland.frame(width: width)
                    if let warning = appState.judgeWarning {
                        warningChip(warning)
                    }
                    pipelineStepper
                    viewfinder(width: width)
                        .modifier(ShakeEffect(animatableData: appState.rejectShakeValue))
                    proofStrip.frame(width: width)
                    bottomBar.frame(width: width)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(.vertical, 28)
        }
        .scaleEffect(appeared ? (appState.isDismissing ? 1.025 : 1) : 0.965)
        .blur(radius: appeared && !appState.isDismissing ? 0 : 12)
        .opacity(appeared ? 1 : 0)
        .animation(.easeIn(duration: 0.4), value: appState.isDismissing)
        .onAppear {
            withAnimation(.spring(response: 0.6, dampingFraction: 0.86)) { appeared = true }
        }
        .onDisappear { appState.stopBypassHold() }
    }

    // MARK: - Top island

    private var topIsland: some View {
        HStack(spacing: 16) {
            ZStack {
                Circle().fill(accent.opacity(0.16))
                Circle().stroke(accent.opacity(0.55), lineWidth: 1.2)
                Image(systemName: statusSymbol)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(accent)
                    .symbolEffect(.pulse, isActive: isPulsing)
                    .contentTransition(.symbolEffect(.replace))
            }
            .frame(width: 42, height: 42)

            VStack(alignment: .leading, spacing: 3) {
                Text(appState.phase.statusTitle)
                    .font(.system(size: 13.5, weight: .bold, design: .monospaced))
                    .tracking(1.4)
                    .foregroundStyle(.white)
                    .contentTransition(.numericText())
                Text(appState.coachMessage)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(appState.coachFlash != nil ? HUDAccentState.amber.color : .white.opacity(0.76))
                    .lineLimit(2)
                    .contentTransition(.opacity)
            }
            .animation(.easeInOut(duration: 0.25), value: appState.coachMessage)

            Spacer(minLength: 16)

            HStack(spacing: 5) {
                Image(systemName: "flame.fill").font(.system(size: 11)).foregroundStyle(.orange)
                Text("\(settings.streakCount)")
                    .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white)
                    .contentTransition(.numericText())
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.white.opacity(0.08), in: Capsule())
            .help("Verified checks in a row. Skipping resets it.")

            countdownPill
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(
            Capsule().stroke(
                LinearGradient(colors: [.white.opacity(0.3), accent.opacity(0.5), .white.opacity(0.08)], startPoint: .topLeading, endPoint: .bottomTrailing),
                lineWidth: 1.1
            )
        )
        .shadow(color: accent.opacity(0.22), radius: 24, y: 8)
    }

    private var countdownPill: some View {
        let remaining = appState.lockRemainingSeconds
        let total = max(1, settings.lockDurationSeconds)
        return HStack(spacing: 7) {
            ZStack {
                Circle().stroke(.white.opacity(0.16), lineWidth: 2.2)
                Circle()
                    .trim(from: 0, to: Double(remaining) / Double(total))
                    .stroke(remaining > 0 ? accent : .white.opacity(0.35), style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.linear(duration: 1), value: remaining)
            }
            .frame(width: 18, height: 18)
            Text(remaining > 0 ? String(format: "%02ds", remaining) : "SKIP OK")
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(remaining > 0 ? .white : .white.opacity(0.6))
                .contentTransition(.numericText(countsDown: true))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.white.opacity(0.08), in: Capsule())
    }

    private func warningChip(_ text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10.5))
            Text(text).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
        }
        .foregroundStyle(HUDAccentState.amber.color)
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(HUDAccentState.amber.color.opacity(0.12), in: Capsule())
        .overlay(Capsule().stroke(HUDAccentState.amber.color.opacity(0.35), lineWidth: 1))
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    // MARK: - Stepper

    private var pipelineStepper: some View {
        let step = appState.phase.pipelineStepIndex
        let faceSeen = appState.faceVisible
        let items: [(String, Bool, Bool)] = [
            ("FACE", faceSeen || step >= 1, step == 0 && !faceSeen),
            ("VESSEL", step >= 2, step == 0 ? faceSeen : step == 1),
            ("SIP", step >= 3, step == 2),
            ("VERIFY", step >= 4, step == 3)
        ]
        return HStack(spacing: 8) {
            ForEach(items.indices, id: \.self) { i in
                let (title, done, active) = items[i]
                HStack(spacing: 6) {
                    ZStack {
                        Circle()
                            .fill(done ? HUDAccentState.emerald.color : (active ? accent : .white.opacity(0.2)))
                            .frame(width: 7, height: 7)
                        if active {
                            Circle().stroke(accent.opacity(0.6), lineWidth: 1).frame(width: 13, height: 13)
                        }
                    }
                    .frame(width: 13, height: 13)
                    Text("\(i + 1) · \(title)")
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(done ? .white : (active ? accent : .white.opacity(0.4)))
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(active ? accent.opacity(0.14) : .white.opacity(done ? 0.08 : 0.035), in: Capsule())
                .overlay(Capsule().stroke(active ? accent.opacity(0.6) : (done ? HUDAccentState.emerald.color.opacity(0.4) : .white.opacity(0.07)), lineWidth: 1))

                if i < items.count - 1 {
                    Capsule()
                        .fill(done ? HUDAccentState.emerald.color.opacity(0.5) : .white.opacity(0.12))
                        .frame(width: 20, height: 1.4)
                }
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.8), value: step)
        .animation(.easeInOut(duration: 0.25), value: faceSeen)
    }

    // MARK: - Viewfinder

    private func viewfinder(width: CGFloat) -> some View {
        ZStack {
            if appState.cameraStatus.isBlocked {
                cameraBlockedPlaceholder
            } else {
                CameraPreviewView(session: appState.cameraPipeline.session)
                VisionHUDCanvas(store: appState.cameraPipeline.store, phase: appState.phase, animator: appState.hudAnimator)
                Color.white.opacity(appState.shutterFlashOpacity).allowsHitTesting(false)
                verdictOverlay
            }
        }
        .frame(width: width, height: width * 9 / 16)
        .overlay(alignment: .bottom) { telemetryBar }
        .clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 30, style: .continuous).stroke(
                LinearGradient(colors: [.white.opacity(0.45), accent.opacity(0.8), .white.opacity(0.1)], startPoint: .topLeading, endPoint: .bottomTrailing),
                lineWidth: 1.5
            )
        )
        .shadow(color: .black.opacity(0.55), radius: 44, y: 20)
        .shadow(color: accent.opacity(0.28), radius: 32)
        .animation(.easeInOut(duration: 0.5), value: appState.phase.accentState)
    }

    private var telemetryBar: some View {
        HStack {
            HStack(spacing: 8) {
                Circle()
                    .fill(appState.engineStatus.isModelActive ? HUDAccentState.emerald.color : HUDAccentState.amber.color)
                    .frame(width: 7, height: 7)
                Text(appState.engineStatus.badgeText)
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.9))
                if appState.fps > 0 {
                    Text("· \(appState.fps) FPS")
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.6))
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .background(.black.opacity(0.5), in: Capsule())

            Spacer()

            HStack(spacing: 6) {
                Image(systemName: "sparkles").font(.system(size: 10)).foregroundStyle(accent)
                Text(appState.activeJudgeDisplayName)
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.9))
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .background(.black.opacity(0.5), in: Capsule())
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
    }

    @ViewBuilder
    private var verdictOverlay: some View {
        switch appState.phase {
        case .verified(let verdict):
            VerdictCard(verdict: verdict, success: true)
                .transition(.scale(scale: 0.85).combined(with: .opacity))
        case .rejected(let verdict):
            VerdictCard(
                verdict: verdict,
                success: false,
                canRetry: appState.canRetryJudge,
                onRetry: { appState.retryJudge() },
                onTryAgain: { appState.tryAgain() }
            )
            .transition(.scale(scale: 0.9).combined(with: .opacity))
        default:
            EmptyView()
        }
    }

    private var cameraBlockedPlaceholder: some View {
        ZStack {
            Color.black.opacity(0.6)
            VStack(spacing: 14) {
                Image(systemName: "video.slash.fill").font(.system(size: 42)).foregroundStyle(HUDAccentState.amber.color)
                Text(appState.cameraStatus == .denied ? "Camera access is off" : "No camera found")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
                Text("SipID can't verify a sip without the camera. You can skip this check now.")
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.75))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
                if appState.cameraStatus == .denied {
                    Button("Open Camera Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding(32)
        }
    }

    // MARK: - Proof strip

    private var proofSlots: [(String, ProofFrame?)] {
        let frames = appState.proofFrames
        let approach = frames.first { $0.role == .approach }
        var sips = frames.filter { $0.role == .sip }
        if sips.count > 3 { sips = Array(sips.suffix(3)) }
        let release = frames.last { $0.role == .release }
        var slots: [(String, ProofFrame?)] = [("APPROACH", approach)]
        for i in 0..<3 { slots.append(("SIP \(i + 1)", i < sips.count ? sips[i] : nil)) }
        slots.append(("LOWER", release))
        return slots
    }

    private var proofStrip: some View {
        HStack(spacing: 10) {
            ForEach(Array(proofSlots.enumerated()), id: \.offset) { item in
                proofSlot(title: item.element.0, frame: item.element.1)
            }
        }
        .padding(10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(.white.opacity(0.14), lineWidth: 1))
        .overlay {
            if appState.phase == .verifying {
                VerifyingLaser().clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
        }
    }

    private func proofSlot(title: String, frame: ProofFrame?) -> some View {
        ZStack(alignment: .bottomLeading) {
            if let frame {
                Image(nsImage: frame.thumbnail)
                    .resizable()
                    .scaledToFill()
                    .frame(height: 78)
                    .frame(maxWidth: .infinity)
                    .clipped()
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
                HStack(spacing: 4) {
                    Text(title)
                    Text(String(format: "%+.1fs", frame.offsetSeconds)).foregroundStyle(.white.opacity(0.65))
                }
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.black.opacity(0.62), in: Capsule())
                .padding(5)
            } else {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(.white.opacity(0.045))
                    .frame(height: 78)
                    .overlay(
                        Text(title)
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.26))
                    )
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(frame != nil ? accent.opacity(0.7) : .white.opacity(0.08), lineWidth: 1.1)
        )
        .id(frame?.id)
    }

    // MARK: - Bottom bar

    private var bottomBar: some View {
        HStack(spacing: 12) {
            Button {
                appState.triggerManualSipCapture()
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "camera.aperture")
                    Text("Capture manually")
                        .font(.system(size: 12.5, weight: .semibold))
                    Text("SPACE")
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(.white.opacity(0.1), in: Capsule())
                .overlay(Capsule().stroke(.white.opacity(0.2), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .disabled(appState.phase == .verifying)

            if settings.judgeProvider == .gemini && settings.effectiveGeminiKey.isEmpty {
                Button {
                    appState.switchJudgeProvider(.ollama)
                } label: {
                    Label("No Gemini key · use Ollama", systemImage: "cpu")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(HUDAccentState.amber.color)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 9)
                        .background(HUDAccentState.amber.color.opacity(0.13), in: Capsule())
                }
                .buttonStyle(.plain)
            }

            Spacer()

            if appState.canUseEmergencyBypass {
                holdToSkip
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "lock.fill").font(.system(size: 11))
                    Text("Locked · drink to unlock · skip in \(appState.lockRemainingSeconds)s")
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .monospacedDigit()
                }
                .foregroundStyle(.white.opacity(0.5))
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(.white.opacity(0.05), in: Capsule())
            }
        }
    }

    private var holdToSkip: some View {
        ZStack(alignment: .leading) {
            Capsule().fill(.white.opacity(0.07))
            GeometryReader { geo in
                Capsule()
                    .fill(LinearGradient(colors: [HUDAccentState.rejected.color.opacity(0.35), HUDAccentState.rejected.color.opacity(0.6)], startPoint: .leading, endPoint: .trailing))
                    .frame(width: geo.size.width * appState.bypassHoldProgress)
            }
            HStack(spacing: 6) {
                Image(systemName: "hand.tap.fill").font(.system(size: 11))
                Text(appState.isHoldingBypass ? "Keep holding…" : "Hold 2s to skip · resets streak")
                    .font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(.white.opacity(0.75))
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
        }
        .fixedSize()
        .clipShape(Capsule())
        .overlay(Capsule().stroke(.white.opacity(0.16), lineWidth: 1))
        .contentShape(Capsule())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in if !appState.isHoldingBypass { appState.startBypassHold() } }
                .onEnded { _ in appState.stopBypassHold() }
        )
    }

    private var statusSymbol: String {
        switch appState.phase {
        case .idle, .scanning: return "drop.fill"
        case .armed: return "viewfinder"
        case .sipping: return "waveform.circle"
        case .verifying: return "sparkles"
        case .verified: return "checkmark.seal.fill"
        case .rejected: return "exclamationmark.triangle.fill"
        }
    }

    private var isPulsing: Bool {
        switch appState.phase {
        case .scanning, .sipping, .verifying: return true
        default: return false
        }
    }
}

// MARK: - Verdict card

private struct VerdictCard: View {
    let verdict: HydrationVerdict
    let success: Bool
    var canRetry = false
    var onRetry: (() -> Void)?
    var onTryAgain: (() -> Void)?

    @State private var drawn: CGFloat = 0
    @State private var ripple = false

    private var color: Color { success ? HUDAccentState.verified.color : HUDAccentState.rejected.color }

    var body: some View {
        VStack(spacing: 12) {
            ZStack {
                Circle()
                    .stroke(color.opacity(ripple ? 0 : 0.6), lineWidth: 2)
                    .frame(width: ripple ? 170 : 74, height: ripple ? 170 : 74)
                Circle()
                    .fill(color.opacity(0.14))
                    .frame(width: 74, height: 74)
                Circle()
                    .trim(from: 0, to: drawn)
                    .stroke(color, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: 74, height: 74)
                    .shadow(color: color.opacity(0.8), radius: 10)
                Group {
                    if success {
                        CheckShape().trim(from: 0, to: drawn).stroke(color, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                    } else {
                        CrossShape().trim(from: 0, to: drawn).stroke(color, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    }
                }
                .frame(width: 30, height: 30)
                .shadow(color: color.opacity(0.8), radius: 8)
            }
            .frame(height: 100)

            Text(success ? "HYDRATION VERIFIED" : "NOT VERIFIED")
                .font(.system(size: 17, weight: .bold, design: .monospaced))
                .tracking(1.8)
                .foregroundStyle(.white)

            Text(verdict.roast)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.white.opacity(0.9))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)

            if !verdict.observations.isEmpty {
                Text(verdict.observations)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.55))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 440)
                    .lineLimit(3)
            }

            HStack(spacing: 6) {
                Image(systemName: sourceSymbol).font(.system(size: 10))
                Text(sourceText).font(.system(size: 10, weight: .semibold, design: .monospaced))
            }
            .foregroundStyle(color.opacity(0.9))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(color.opacity(0.12), in: Capsule())

            if !success {
                HStack(spacing: 10) {
                    if canRetry, let onRetry {
                        Button(action: onRetry) {
                            Label("Retry judge", systemImage: "arrow.clockwise")
                                .font(.system(size: 12, weight: .semibold))
                                .padding(.horizontal, 14).padding(.vertical, 7)
                                .background(.white.opacity(0.16), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    if let onTryAgain {
                        Button(action: onTryAgain) {
                            Label("Try again", systemImage: "arrow.uturn.backward")
                                .font(.system(size: 12, weight: .semibold))
                                .padding(.horizontal, 14).padding(.vertical, 7)
                                .background(.white.opacity(0.08), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .foregroundStyle(.white)
                .padding(.top, 2)
            }
        }
        .padding(.horizontal, 34)
        .padding(.vertical, 24)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).stroke(color.opacity(0.7), lineWidth: 1.4))
        .shadow(color: color.opacity(0.35), radius: 30)
        .onAppear {
            withAnimation(.easeOut(duration: 0.55).delay(0.08)) { drawn = 1 }
            withAnimation(.easeOut(duration: 1.1)) { ripple = true }
        }
    }

    private var sourceText: String {
        let pct = Int((verdict.confidence * 100).rounded())
        switch verdict.source {
        case .judge: return "\(verdict.providerLabel) · \(pct)%"
        case .judgeWithLocalSupport: return "\(verdict.providerLabel) + ON-DEVICE"
        case .onDevice: return "VERIFIED ON-DEVICE"
        case .error: return "JUDGE ERROR"
        }
    }

    private var sourceSymbol: String {
        switch verdict.source {
        case .judge, .judgeWithLocalSupport: return "sparkles"
        case .onDevice: return "cpu"
        case .error: return "wifi.exclamationmark"
        }
    }
}

private struct CheckShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX + rect.width * 0.05, y: rect.midY + rect.height * 0.05))
        p.addLine(to: CGPoint(x: rect.minX + rect.width * 0.38, y: rect.maxY - rect.height * 0.12))
        p.addLine(to: CGPoint(x: rect.maxX - rect.width * 0.04, y: rect.minY + rect.height * 0.14))
        return p
    }
}

private struct CrossShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let i = rect.insetBy(dx: rect.width * 0.12, dy: rect.height * 0.12)
        p.move(to: CGPoint(x: i.minX, y: i.minY))
        p.addLine(to: CGPoint(x: i.maxX, y: i.maxY))
        p.move(to: CGPoint(x: i.maxX, y: i.minY))
        p.addLine(to: CGPoint(x: i.minX, y: i.maxY))
        return p
    }
}

private struct VerifyingLaser: View {
    var body: some View {
        TimelineView(.animation) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            GeometryReader { geo in
                let x = (sin(t * 3.2) + 1) / 2 * geo.size.width
                Rectangle()
                    .fill(LinearGradient(colors: [.clear, HUDAccentState.emerald.color.opacity(0.55), .clear], startPoint: .leading, endPoint: .trailing))
                    .frame(width: 120)
                    .offset(x: x - 60)
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Secondary displays

struct SecondaryLockView: View {
    @ObservedObject var appState: AppState

    var body: some View {
        ZStack {
            VisualEffectBlurView(material: .fullScreenUI, blendingMode: .behindWindow, state: .active).ignoresSafeArea()
            Color.black.opacity(0.58).ignoresSafeArea()
            VStack(spacing: 12) {
                Image(systemName: "drop.circle.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(appState.phase.accentState.color)
                    .symbolEffect(.pulse)
                Text("SIPID · HYDRATION CHECK")
                    .font(.system(size: 15, weight: .bold, design: .monospaced))
                    .tracking(1.6)
                    .foregroundStyle(.white)
                Text(appState.coachMessage.isEmpty ? "Finish the check on your main display." : appState.coachMessage)
                    .font(.system(size: 13.5))
                    .foregroundStyle(.white.opacity(0.7))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 380)
            }
            .padding(.horizontal, 34)
            .padding(.vertical, 26)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).stroke(.white.opacity(0.16), lineWidth: 1))
        }
    }
}
