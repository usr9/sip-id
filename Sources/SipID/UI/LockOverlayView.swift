import AppKit
import SwiftUI

struct ShakeEffect: GeometryEffect {
    var amount: CGFloat = 12
    var shakesPerUnit: CGFloat = 3
    var animatableData: CGFloat

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(
            CGAffineTransform(
                translationX: amount * sin(animatableData * .pi * shakesPerUnit),
                y: 0
            )
        )
    }
}

struct LockOverlayView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var settings: SettingsStore

    private var accentColor: Color {
        appState.phase.accentState.color
    }

    var body: some View {
        ZStack {
            // 1. Live macOS frosted glass over the entire desktop
            VisualEffectBlurView(material: .fullScreenUI, blendingMode: .behindWindow, state: .active)
                .ignoresSafeArea()

            // Deep VisionOS obsidian glass veil + state-reactive ambient radial glow
            Color.black.opacity(0.46)
                .ignoresSafeArea()

            RadialGradient(
                colors: [
                    accentColor.opacity(0.24),
                    appState.phase.accentState.secondaryColor.opacity(0.08),
                    Color.clear
                ],
                center: .center,
                startRadius: 90,
                endRadius: 680
            )
            .ignoresSafeArea()
            .animation(.easeInOut(duration: 0.45), value: appState.phase.statusTitle)

            // 2. Main centered VisionOS HUD stack
            VStack(spacing: 16) {
                topStatusIsland

                pipelineStepperBar

                viewfinderCard
                    .modifier(ShakeEffect(animatableData: appState.rejectShakeValue))

                proofStripDock

                bottomActionBar
            }
            .padding(.horizontal, 40)
            .padding(.vertical, 32)
        }
        .onDisappear {
            appState.stopBypassHold()
        }
    }

    // MARK: - Top Face ID Dynamic Pill

    private var topStatusIsland: some View {
        HStack(spacing: 16) {
            ZStack {
                Circle()
                    .fill(accentColor.opacity(0.18))
                    .frame(width: 40, height: 40)
                Circle()
                    .stroke(accentColor.opacity(0.55), lineWidth: 1.2)
                    .frame(width: 40, height: 40)
                Image(systemName: statusSymbol)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(accentColor)
                    .symbolEffect(.pulse, isActive: isPulseActive)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(appState.phase.statusTitle)
                    .font(.system(size: 13.5, weight: .bold, design: .monospaced))
                    .tracking(1.1)
                    .foregroundStyle(.white)

                Text(appState.phase.subtitle)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.74))
                    .lineLimit(2)
            }

            Spacer(minLength: 20)

            HStack(spacing: 5) {
                Image(systemName: "flame.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                Text("\(settings.streakCount)")
                    .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.white.opacity(0.08), in: Capsule())

            lockCountdownPill
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .frame(maxWidth: 860)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(
            Capsule()
                .stroke(
                    LinearGradient(
                        colors: [.white.opacity(0.32), accentColor.opacity(0.45), .white.opacity(0.10)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.1
                )
        )
        .shadow(color: accentColor.opacity(0.22), radius: 22, y: 8)
    }

    private var lockCountdownPill: some View {
        let remaining = appState.lockRemainingSeconds
        let total = max(1, settings.lockDurationSeconds)
        let progress = Double(remaining) / Double(total)

        return HStack(spacing: 7) {
            ZStack {
                Circle()
                    .stroke(.white.opacity(0.16), lineWidth: 2.2)
                Circle()
                    .trim(from: 0, to: progress)
                    .stroke(remaining > 0 ? accentColor : .white.opacity(0.35), style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 18, height: 18)

            Text(remaining > 0 ? String(format: "%02ds", remaining) : "OPEN")
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(remaining > 0 ? .white : .white.opacity(0.6))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.white.opacity(0.08), in: Capsule())
    }

    // MARK: - 4-Step Pipeline Stepper

    private var pipelineStepperBar: some View {
        let faceSeen = appState.latestFrame?.faceRect != nil
        let step = appState.phase.pipelineStepIndex
        let steps: [(String, Bool, Bool)] = [
            ("1. FACE", faceSeen || step >= 1, step == 0 && !faceSeen),
            ("2. VESSEL", step >= 1, step == 0 && faceSeen),
            ("3. SIP CAPTURE", step >= 3, step == 2),
            ("4. AI VERIFY", step >= 4, step == 3)
        ]

        return HStack(spacing: 10) {
            ForEach(0..<steps.count, id: \.self) { idx in
                let item = steps[idx]
                HStack(spacing: 6) {
                    Circle()
                        .fill(
                            item.1 ? HUDAccentState.emerald.color :
                            item.2 ? accentColor :
                            Color.white.opacity(0.22)
                        )
                        .frame(width: 7, height: 7)
                        .shadow(color: (item.1 || item.2) ? accentColor.opacity(0.8) : .clear, radius: 5)

                    Text(item.0)
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(
                            item.1 ? Color.white :
                            item.2 ? accentColor :
                            Color.white.opacity(0.42)
                        )
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(
                    (item.2 ? accentColor.opacity(0.16) : Color.white.opacity(item.1 ? 0.09 : 0.04)),
                    in: Capsule()
                )
                .overlay(
                    Capsule()
                        .stroke(
                            item.2 ? accentColor.opacity(0.65) :
                            item.1 ? HUDAccentState.emerald.color.opacity(0.45) :
                            Color.white.opacity(0.08),
                            lineWidth: 1
                        )
                )

                if idx < steps.count - 1 {
                    Rectangle()
                        .fill(item.1 ? HUDAccentState.emerald.color.opacity(0.45) : Color.white.opacity(0.12))
                        .frame(width: 18, height: 1.2)
                }
            }
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.8), value: step)
        .animation(.easeInOut(duration: 0.25), value: faceSeen)
    }

    // MARK: - Floating Glass Viewfinder

    private var viewfinderCard: some View {
        ZStack {
            if appState.engineStatus == .cameraDenied {
                cameraDeniedPlaceholder
            } else {
                CameraPreviewView(session: appState.cameraPipeline.session)
                    .overlay(
                        VisionHUDCanvas(frame: appState.latestFrame, phase: appState.phase, animator: appState.hudAnimator)
                    )
                    .overlay(
                        Color.white.opacity(appState.shutterFlashOpacity)
                            .allowsHitTesting(false)
                    )
                    .overlay(verdictOverlayBadge)
                    .overlay(alignment: .bottom) {
                        viewfinderTelemetryBar
                    }
            }
        }
        .frame(maxWidth: 860, maxHeight: 495)
        .aspectRatio(16.0 / 9.4, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .stroke(
                    LinearGradient(
                        colors: [
                            .white.opacity(0.45),
                            accentColor.opacity(0.75),
                            .white.opacity(0.12)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.5
                )
        )
        .shadow(color: Color.black.opacity(0.52), radius: 42, y: 18)
        .shadow(color: accentColor.opacity(0.26), radius: 30)
    }

    private var viewfinderTelemetryBar: some View {
        HStack {
            HStack(spacing: 8) {
                Circle()
                    .fill(appState.engineStatus.isYOLOActive ? HUDAccentState.emerald.color : HUDAccentState.amber.color)
                    .frame(width: 7, height: 7)
                Text(appState.engineStatus.badgeText)
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.9))

                if let fps = appState.latestFrame?.fps {
                    Text("· \(Int(fps.rounded())) FPS")
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.6))
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .background(.black.opacity(0.48), in: Capsule())

            Spacer()

            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.system(size: 10))
                    .foregroundStyle(accentColor)
                Text(appState.activeJudgeDisplayName)
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.9))
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .background(.black.opacity(0.48), in: Capsule())
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
    }

    @ViewBuilder
    private var verdictOverlayBadge: some View {
        switch appState.phase {
        case .verified(let verdict):
            VStack(spacing: 12) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 64))
                    .foregroundStyle(HUDAccentState.verified.color)
                    .shadow(color: HUDAccentState.verified.color.opacity(0.65), radius: 18)

                Text("HYDRATION VERIFIED")
                    .font(.system(size: 17, weight: .bold, design: .monospaced))
                    .tracking(1.6)
                    .foregroundStyle(.white)

                Text(verdict.roast)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white.opacity(0.86))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            }
            .padding(.horizontal, 34)
            .padding(.vertical, 26)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .stroke(HUDAccentState.verified.color.opacity(0.75), lineWidth: 1.5)
            )
            .transition(.scale(scale: 0.88).combined(with: .opacity))

        case .rejected(let verdict):
            VStack(spacing: 10) {
                Image(systemName: "xmark.octagon.fill")
                    .font(.system(size: 54))
                    .foregroundStyle(HUDAccentState.rejected.color)
                    .shadow(color: HUDAccentState.rejected.color.opacity(0.65), radius: 16)

                Text("VERIFICATION FAILED")
                    .font(.system(size: 16, weight: .bold, design: .monospaced))
                    .tracking(1.4)
                    .foregroundStyle(.white)

                Text(verdict.roast)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.88))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
            .padding(.horizontal, 30)
            .padding(.vertical, 22)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .stroke(HUDAccentState.rejected.color.opacity(0.8), lineWidth: 1.5)
            )
            .transition(.scale(scale: 0.92).combined(with: .opacity))

        default:
            EmptyView()
        }
    }

    private var cameraDeniedPlaceholder: some View {
        ZStack {
            Color.black.opacity(0.6)
            VStack(spacing: 14) {
                Image(systemName: "video.slash.fill")
                    .font(.system(size: 42))
                    .foregroundStyle(HUDAccentState.amber.color)
                Text("Camera Access Required")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
                Text("Grant camera permission in System Settings → Privacy & Security → Camera so SipID can verify your sip.")
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.75))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
                Button("Open Camera Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(32)
        }
    }

    // MARK: - 4-Frame Proof Strip

    private var proofStripDock: some View {
        ZStack {
            HStack(spacing: 12) {
                ForEach(0..<4, id: \.self) { idx in
                    proofSlot(index: idx)
                }
            }
            .padding(12)
            .frame(maxWidth: 860)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .stroke(.white.opacity(0.16), lineWidth: 1)
            )
            .overlay {
                if case .verifying = appState.phase {
                    verifyingLaserBar
                        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                }
            }
        }
    }

    private func proofSlot(index: Int) -> some View {
        let frame: ProofFrame? = index < appState.proofFrames.count ? appState.proofFrames[index] : nil
        return ZStack(alignment: .bottomLeading) {
            if let frame {
                Image(nsImage: frame.thumbnail)
                    .resizable()
                    .scaledToFill()
                    .frame(height: 82)
                    .frame(maxWidth: .infinity)
                    .clipped()
                    .transition(.scale(scale: 0.92).combined(with: .opacity))

                Text(String(format: "T+%.1fs", frame.offsetSeconds))
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.black.opacity(0.65), in: Capsule())
                    .padding(6)
            } else {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(.white.opacity(0.05))
                    .frame(height: 82)
                    .overlay(
                        Text(String(format: "FRAME 0%d", index + 1))
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.28))
                    )
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(frame != nil ? accentColor.opacity(0.7) : .white.opacity(0.10), lineWidth: 1.1)
        )
        .animation(.spring(response: 0.28, dampingFraction: 0.78), value: appState.proofFrames.count)
    }

    private var verifyingLaserBar: some View {
        TimelineView(.animation) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let xRatio = (sin(t * 3.4) + 1.0) * 0.5
            GeometryReader { geo in
                let x = xRatio * geo.size.width
                Rectangle()
                    .fill(
                        LinearGradient(
                            colors: [.clear, HUDAccentState.emerald.color.opacity(0.55), .clear],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: 110)
                    .offset(x: x - 55)
            }
        }
        .allowsHitTesting(false)
    }

    // MARK: - Bottom Action Bar

    private var bottomActionBar: some View {
        HStack(spacing: 14) {
            Button {
                appState.triggerManualSipCapture()
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "camera.aperture")
                    Text("Capture Sip Now (Space)")
                        .font(.system(size: 12.5, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(.white.opacity(0.12), in: Capsule())
                .overlay(Capsule().stroke(.white.opacity(0.22), lineWidth: 1))
            }
            .buttonStyle(.plain)

            if settings.judgeProvider == .gemini && settings.effectiveGeminiKey.isEmpty {
                Button {
                    appState.switchJudgeProvider(.ollama)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "cpu")
                        Text("No Gemini Key · Switch to Ollama (\(settings.ollamaModel))")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(HUDAccentState.amber.color)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 9)
                    .background(HUDAccentState.amber.color.opacity(0.14), in: Capsule())
                    .overlay(Capsule().stroke(HUDAccentState.amber.color.opacity(0.4), lineWidth: 1))
                }
                .buttonStyle(.plain)
            }

            Spacer()

            if appState.canUseEmergencyBypass {
                emergencyHoldButton
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 11))
                    Text("Screen locked · \(appState.lockRemainingSeconds)s (drink to unlock now)")
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .monospacedDigit()
                }
                .foregroundStyle(.white.opacity(0.55))
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(.white.opacity(0.06), in: Capsule())
            }
        }
        .frame(maxWidth: 860)
    }

    private var emergencyHoldButton: some View {
        ZStack(alignment: .leading) {
            Capsule()
                .fill(.white.opacity(0.08))
            GeometryReader { geo in
                Capsule()
                    .fill(.white.opacity(0.26))
                    .frame(width: geo.size.width * appState.bypassHoldProgress)
            }
            HStack(spacing: 6) {
                Image(systemName: "hand.tap.fill")
                    .font(.system(size: 11))
                Text(appState.isHoldingBypass ? "Keep holding to bypass…" : "Hold 2s to Emergency Bypass")
                    .font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(.white.opacity(0.72))
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
        }
        .fixedSize(horizontal: true, vertical: true)
        .overlay(Capsule().stroke(.white.opacity(0.16), lineWidth: 1))
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    if !appState.isHoldingBypass {
                        appState.startBypassHold()
                    }
                }
                .onEnded { _ in
                    appState.stopBypassHold()
                }
        )
    }

    private var statusSymbol: String {
        switch appState.phase {
        case .idle, .scanning: return "drop.fill"
        case .vesselLocked: return "viewfinder"
        case .drinking: return "camera.metering.center.weighted"
        case .verifying: return "sparkles"
        case .verified: return "checkmark.seal.fill"
        case .rejected: return "exclamationmark.triangle.fill"
        }
    }

    private var isPulseActive: Bool {
        switch appState.phase {
        case .scanning, .drinking, .verifying: return true
        default: return false
        }
    }
}

struct SecondaryLockView: View {
    @ObservedObject var appState: AppState

    var body: some View {
        ZStack {
            VisualEffectBlurView(material: .fullScreenUI, blendingMode: .behindWindow, state: .active)
                .ignoresSafeArea()
            Color.black.opacity(0.55)
                .ignoresSafeArea()

            VStack(spacing: 12) {
                Image(systemName: "drop.circle.fill")
                    .font(.system(size: 42))
                    .foregroundStyle(appState.phase.accentState.color)
                Text("SIP ID ACTIVE")
                    .font(.system(size: 16, weight: .bold, design: .monospaced))
                    .tracking(1.6)
                    .foregroundStyle(.white)
                Text("Complete your hydration check on your main display.")
                    .font(.system(size: 13.5))
                    .foregroundStyle(.white.opacity(0.68))
            }
            .padding(.horizontal, 32)
            .padding(.vertical, 24)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .stroke(.white.opacity(0.18), lineWidth: 1)
            )
        }
    }
}
