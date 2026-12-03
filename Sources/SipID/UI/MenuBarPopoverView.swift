import AppKit
import SwiftUI

struct MenuBarPopoverView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var settings: SettingsStore = SettingsStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Header
            HStack {
                HStack(spacing: 8) {
                    Image(systemName: "drop.circle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(HUDAccentState.cyan.color)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("SipID")
                            .font(.system(size: 14, weight: .bold))
                        Text(appState.isPaused || appState.isSystemSuspended ? "Timer paused" : (appState.deferredNotice ?? "Next check in \(appState.formattedCountdown)"))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                HStack(spacing: 10) {
                    Label("\(settings.todaySipCount)", systemImage: "drop.fill")
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(HUDAccentState.cyan.color)
                    Label("\(settings.streakCount)", systemImage: "flame.fill")
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.orange)
                }
            }

            Divider()

            // Primary Test / Lock Now button
            Button {
                appState.triggerLockNow()
            } label: {
                HStack {
                    Image(systemName: "viewfinder")
                    Text("Lock Screen & Verify Sip Now")
                        .font(.system(size: 12.5, weight: .semibold))
                    Spacer()
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(
                    LinearGradient(
                        colors: [HUDAccentState.cyan.color, HUDAccentState.emerald.color],
                        startPoint: .leading,
                        endPoint: .trailing
                    ),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
            }
            .buttonStyle(.plain)

            // Quick timer controls
            HStack(spacing: 8) {
                Button {
                    appState.togglePause()
                } label: {
                    Label(appState.isPaused ? "Resume" : "Pause", systemImage: appState.isPaused ? "play.fill" : "pause.fill")
                        .font(.system(size: 11.5, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.bordered)

                Button {
                    appState.snooze(minutes: 5)
                } label: {
                    Label("Snooze 5m", systemImage: "clock.arrow.circlepath")
                        .font(.system(size: 11.5, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.bordered)
            }

            // Quick Judge switcher
            VStack(alignment: .leading, spacing: 6) {
                Text("VISION JUDGE")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(.secondary)

                Picker("Judge", selection: $settings.judgeProvider) {
                    Text("Gemini").tag(JudgeProvider.gemini)
                    Text("Ollama").tag(JudgeProvider.ollama)
                    Text("On-device").tag(JudgeProvider.localOnly)
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                HStack {
                    Text(appState.engineStatus.badgeText)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(appState.activeJudgeDisplayName)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Divider()

            HStack {
                Button {
                    SettingsWindowController.shared.show()
                } label: {
                    Label("Settings…", systemImage: "gearshape")
                        .font(.system(size: 12))
                }
                .buttonStyle(.plain)

                Spacer()

                Button {
                    NSApp.terminate(nil)
                } label: {
                    Text("Quit SipID")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .frame(width: 288)
    }
}
