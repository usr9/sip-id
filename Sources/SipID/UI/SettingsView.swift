import SwiftUI

struct SettingsView: View {
    @ObservedObject var settings: SettingsStore

    @State var testResult: JudgeHealth?
    @State var isTesting = false
    @State var installedOllamaModels: [String] = []

    private let geminiPresets = ["gemini-3.5-flash", "gemini-3.5-flash-lite", "gemini-2.5-flash", "gemini-3.8-flash"]

    var body: some View {
        Form {
            Section("Hydration timer & lock") {
                Stepper("Check every \(settings.intervalMinutes) min", value: $settings.intervalMinutes, in: 5...180, step: 5)
                Stepper("Minimum lock: \(settings.lockDurationSeconds) s", value: $settings.lockDurationSeconds, in: 5...120, step: 5)
                Picker("When the timer ends", selection: $settings.lockMode) {
                    ForEach(LockEnforcementMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                Toggle("Postpone while the camera is in use (video calls)", isOn: $settings.deferDuringCalls)
                Toggle("Sound effects", isOn: $settings.soundEffectsEnabled)
            }

            Section("AI judge") {
                Picker("Provider", selection: $settings.judgeProvider) {
                    ForEach(JudgeProvider.allCases) { provider in
                        Text(provider.displayName).tag(provider)
                    }
                }

                if settings.judgeProvider == .gemini {
                    SecureField("Gemini API key (or GEMINI_API_KEY env)", text: $settings.geminiAPIKey)
                    TextField("Gemini model", text: $settings.geminiModel)
                    HStack(spacing: 6) {
                        Text("Presets:").font(.caption).foregroundStyle(.secondary)
                        ForEach(geminiPresets, id: \.self) { preset in
                            Button(preset) { settings.geminiModel = preset }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                        }
                    }
                }

                if settings.judgeProvider == .ollama {
                    TextField("Ollama URL", text: $settings.ollamaBaseURL)
                    TextField("Ollama vision model", text: $settings.ollamaModel)
                    if !installedOllamaModels.isEmpty {
                        HStack(spacing: 6) {
                            Text("Installed:").font(.caption).foregroundStyle(.secondary)
                            ForEach(installedOllamaModels.prefix(5), id: \.self) { name in
                                Button(name) { settings.ollamaModel = name }
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)
                            }
                        }
                    }
                }

                if settings.judgeProvider != .localOnly {
                    HStack {
                        Button(isTesting ? "Testing…" : "Test connection") { runTest() }
                            .disabled(isTesting)
                        if let testResult {
                            Image(systemName: testResult.ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                                .foregroundStyle(testResult.ok ? .green : .red)
                            Text(testResult.message)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                }

                Toggle("Unlock on-device if the judge is unreachable", isOn: $settings.onDeviceFallback)
                Text("Only when the camera clearly tracked a vessel at your mouth for at least a second. Also breaks ties when the judge is unsure.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("On-device detection") {
                HStack {
                    Text("Vessel lock-on confidence")
                    Slider(value: $settings.detectorConfidenceThreshold, in: 0.15...0.7, step: 0.05)
                    Text("\(Int((settings.detectorConfidenceThreshold * 100).rounded()))%")
                        .font(.system(.body, design: .monospaced))
                        .frame(width: 44, alignment: .trailing)
                }
                HStack {
                    Text("Minimum sip")
                    Slider(value: $settings.minSipSeconds, in: 0.4...2.5, step: 0.1)
                    Text(String(format: "%.1fs", settings.minSipSeconds))
                        .font(.system(.body, design: .monospaced))
                        .frame(width: 44, alignment: .trailing)
                }
                Text("Apple Vision tracks your face, lips and hands; a CoreML YOLO model on the Neural Engine tracks the glass, cup or bottle. Press Space during a check to capture manually.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 640)
        .task(id: settings.ollamaBaseURL) {
            installedOllamaModels = await OllamaJudge.installedModels(baseURL: settings.ollamaBaseURL) ?? []
        }
        .onChange(of: settings.judgeProvider) { _, _ in testResult = nil }
    }

    private func runTest() {
        guard let judge = settings.makeJudge() else { return }
        isTesting = true
        testResult = nil
        Task {
            let result = await judge.healthCheck()
            await MainActor.run {
                testResult = result
                isTesting = false
            }
        }
    }
}
