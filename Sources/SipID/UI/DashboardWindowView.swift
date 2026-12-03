import AppKit
import SwiftUI

struct DashboardWindowView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var settings: SettingsStore = SettingsStore.shared

    var body: some View {
        ZStack {
            VisualEffectBlurView(material: .hudWindow, blendingMode: .behindWindow, state: .active)
                .ignoresSafeArea()

            LinearGradient(
                colors: [
                    Color(red: 0.05, green: 0.08, blue: 0.14).opacity(0.75),
                    Color.black.opacity(0.65)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            VStack(spacing: 20) {
                // Header
                HStack(spacing: 12) {
                    ZStack {
                        Circle()
                            .fill(HUDAccentState.cyan.color.opacity(0.18))
                            .frame(width: 46, height: 46)
                        Circle()
                            .stroke(HUDAccentState.cyan.color.opacity(0.55), lineWidth: 1.2)
                            .frame(width: 46, height: 46)
                        Image(systemName: "drop.fill")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(HUDAccentState.cyan.color)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text("SipID")
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(.white)
                        Text("Face ID for drinking water")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.white.opacity(0.65))
                    }

                    Spacer()

                    Button {
                        SettingsWindowController.shared.show()
                    } label: {
                        Image(systemName: "gearshape.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(.white.opacity(0.8))
                            .padding(9)
                            .background(.white.opacity(0.10), in: Circle())
                    }
                    .buttonStyle(.plain)
                }

                // Countdown & Stats Glass Card
                VStack(spacing: 12) {
                    Text(appState.countdownCaption)
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .tracking(1.4)
                        .foregroundStyle(.white.opacity(0.55))

                    Text(appState.formattedCountdown)
                        .font(.system(size: 46, weight: .bold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(.white)

                    HStack(spacing: 18) {
                        Label("\(settings.todaySipCount) today", systemImage: "drop.fill")
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle(HUDAccentState.cyan.color)

                        Label("\(settings.streakCount) streak", systemImage: "flame.fill")
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.orange)

                        Label("\(settings.bestStreak) best", systemImage: "trophy.fill")
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.yellow.opacity(0.85))
                    }

                    if let notice = appState.deferredNotice {
                        Text(notice)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(HUDAccentState.amber.color)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 20)
                .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(.white.opacity(0.14), lineWidth: 1)
                )

                // Primary Test Lock CTA
                Button {
                    appState.triggerLockNow()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "viewfinder")
                            .font(.system(size: 15, weight: .semibold))
                        Text("Test SipID Lock Now")
                            .font(.system(size: 14.5, weight: .bold))
                    }
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(
                        LinearGradient(
                            colors: [HUDAccentState.cyan.color, HUDAccentState.emerald.color],
                            startPoint: .leading,
                            endPoint: .trailing
                        ),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                    )
                    .shadow(color: HUDAccentState.cyan.color.opacity(0.35), radius: 14, y: 4)
                }
                .buttonStyle(.plain)

                // Timer controls
                HStack(spacing: 10) {
                    Button {
                        appState.togglePause()
                    } label: {
                        Label(appState.isPaused ? "Resume Timer" : "Pause Timer", systemImage: appState.isPaused ? "play.fill" : "pause.fill")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    Button {
                        appState.snooze(minutes: 5)
                    } label: {
                        Label("Snooze 5m", systemImage: "clock.arrow.circlepath")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }

                // Judge selector
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("VISION JUDGE")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .tracking(1.1)
                            .foregroundStyle(.white.opacity(0.55))
                        Spacer()
                        Text(appState.engineStatus.badgeText)
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(appState.engineStatus.isModelActive ? HUDAccentState.emerald.color : HUDAccentState.amber.color)
                    }

                    Picker("Judge", selection: $settings.judgeProvider) {
                        Text("Gemini Flash").tag(JudgeProvider.gemini)
                        Text("Ollama Local").tag(JudgeProvider.ollama)
                        Text("On-device").tag(JudgeProvider.localOnly)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()

                    if settings.judgeProvider == .gemini && settings.effectiveGeminiKey.isEmpty {
                        Button {
                            SettingsWindowController.shared.show()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "key.fill")
                                Text("Add Gemini API Key in Settings (or switch to Ollama)")
                                    .font(.system(size: 11.5, weight: .medium))
                            }
                            .foregroundStyle(HUDAccentState.amber.color)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(14)
                .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(.white.opacity(0.10), lineWidth: 1)
                )

                Text(appState.lastVerdict.map { "Last check: \($0.verified ? "verified" : "not verified") · \($0.providerLabel)" } ?? "Closing this window keeps SipID running in your menu bar.")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.45))
            }
            .padding(22)
        }
        .frame(width: 440, height: 520)
    }
}
