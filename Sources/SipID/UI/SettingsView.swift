import SwiftUI

struct SettingsView: View {
    @ObservedObject var settings: SettingsStore

    private let geminiPresets = ["gemini-2.5-flash", "gemini-2.5-flash-lite", "gemini-3.8-flash"]
    private let ollamaPresets = ["gemma4:12b", "qwen3.5:latest", "qwen3-vl:4b", "gemma3:4b", "moondream"]

    var body: some View {
        Form {
            Section("Hydration Timer & Lock") {
                Stepper(
                    "Check interval: \(settings.intervalMinutes) min",
                    value: $settings.intervalMinutes,
                    in: 5...180,
                    step: 5
                )

                Stepper(
                    "Lock duration: \(settings.lockDurationSeconds) sec",
                    value: $settings.lockDurationSeconds,
                    in: 5...120,
                    step: 5
                )

                Picker("Lock behavior", selection: $settings.lockMode) {
                    ForEach(LockEnforcementMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }

                Toggle("Subtle UI sound effects", isOn: $settings.soundEffectsEnabled)
            }

            Section("AI Drinking Judge (4-Frame Verification)") {
                Picker("Provider", selection: $settings.judgeProvider) {
                    ForEach(JudgeProvider.allCases) { provider in
                        Text(provider.displayName).tag(provider)
                    }
                }

                if settings.judgeProvider == .gemini {
                    SecureField("Gemini API Key (or set GEMINI_API_KEY env)", text: $settings.geminiAPIKey)
                    TextField("Gemini Model", text: $settings.geminiModel)
                    HStack(spacing: 6) {
                        Text("Presets:")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ForEach(geminiPresets, id: \.self) { preset in
                            Button(preset) {
                                settings.geminiModel = preset
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                    }
                }

                if settings.judgeProvider == .ollama {
                    TextField("Ollama Base URL", text: $settings.ollamaBaseURL)
                    TextField("Ollama Vision Model", text: $settings.ollamaModel)
                    HStack(spacing: 6) {
                        Text("Installed / Popular:")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ForEach(ollamaPresets, id: \.self) { preset in
                            Button(preset) {
                                settings.ollamaModel = preset
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                    }
                }
            }

            Section("On-Device Object Detector (CoreML YOLO11)") {
                HStack {
                    Text("Bottle/Cup confidence")
                    Slider(value: $settings.detectorConfidenceThreshold, in: 0.15...0.75, step: 0.05)
                    Text("\(Int((settings.detectorConfidenceThreshold * 100).rounded()))%")
                        .font(.system(.body, design: .monospaced))
                        .frame(width: 42, alignment: .trailing)
                }

                Text("Runs Apple Vision face/mouth landmarks + CoreML YOLO11 on your M5 Pro Neural Engine. Press Space during a lock to manually trigger 4-frame capture for unusual mugs.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 500, height: 540)
    }
}
