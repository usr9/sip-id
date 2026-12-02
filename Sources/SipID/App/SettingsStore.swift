import Foundation
import Combine

enum JudgeProvider: String, CaseIterable, Identifiable {
    case gemini = "gemini"
    case ollama = "ollama"
    case localOnly = "local_only"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .gemini: return "Gemini Flash (Cloud)"
        case .ollama: return "Ollama (Local)"
        case .localOnly: return "Vision Only (No VLM)"
        }
    }

    var shortLabel: String {
        switch self {
        case .gemini: return "GEMINI FLASH"
        case .ollama: return "OLLAMA LOCAL"
        case .localOnly: return "VISION ONLY"
        }
    }
}

enum LockEnforcementMode: String, CaseIterable, Identifiable {
    case strictWithBypass = "strict_with_bypass"
    case autoUnlockAfterTimeout = "auto_unlock_after_timeout"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .strictWithBypass:
            return "Strict until verified (hold bypass unlocks after timer)"
        case .autoUnlockAfterTimeout:
            return "Auto-unlock after timer (or earlier when verified)"
        }
    }
}

@MainActor
final class SettingsStore: ObservableObject {
    static let shared = SettingsStore()

    private let defaults = UserDefaults.standard

    @Published var intervalMinutes: Int {
        didSet { defaults.set(intervalMinutes, forKey: Keys.intervalMinutes) }
    }

    @Published var lockDurationSeconds: Int {
        didSet { defaults.set(lockDurationSeconds, forKey: Keys.lockDurationSeconds) }
    }

    @Published var lockMode: LockEnforcementMode {
        didSet { defaults.set(lockMode.rawValue, forKey: Keys.lockMode) }
    }

    @Published var judgeProvider: JudgeProvider {
        didSet { defaults.set(judgeProvider.rawValue, forKey: Keys.judgeProvider) }
    }

    @Published var geminiAPIKey: String {
        didSet { defaults.set(geminiAPIKey, forKey: Keys.geminiAPIKey) }
    }

    @Published var geminiModel: String {
        didSet { defaults.set(geminiModel, forKey: Keys.geminiModel) }
    }

    @Published var ollamaBaseURL: String {
        didSet { defaults.set(ollamaBaseURL, forKey: Keys.ollamaBaseURL) }
    }

    @Published var ollamaModel: String {
        didSet { defaults.set(ollamaModel, forKey: Keys.ollamaModel) }
    }

    @Published var soundEffectsEnabled: Bool {
        didSet { defaults.set(soundEffectsEnabled, forKey: Keys.soundEffectsEnabled) }
    }

    @Published var detectorConfidenceThreshold: Double {
        didSet { defaults.set(detectorConfidenceThreshold, forKey: Keys.detectorConfidenceThreshold) }
    }

    @Published var streakCount: Int {
        didSet { defaults.set(streakCount, forKey: Keys.streakCount) }
    }

    @Published var todaySipCount: Int {
        didSet {
            defaults.set(todaySipCount, forKey: Keys.todaySipCount)
            defaults.set(Self.todayKey(), forKey: Keys.todayDateKey)
        }
    }

    private enum Keys {
        static let intervalMinutes = "sipid.intervalMinutes"
        static let lockDurationSeconds = "sipid.lockDurationSeconds"
        static let lockMode = "sipid.lockMode"
        static let judgeProvider = "sipid.judgeProvider"
        static let geminiAPIKey = "sipid.geminiAPIKey"
        static let geminiModel = "sipid.geminiModel"
        static let ollamaBaseURL = "sipid.ollamaBaseURL"
        static let ollamaModel = "sipid.ollamaModel"
        static let soundEffectsEnabled = "sipid.soundEffectsEnabled"
        static let detectorConfidenceThreshold = "sipid.detectorConfidenceThreshold"
        static let streakCount = "sipid.streakCount"
        static let todaySipCount = "sipid.todaySipCount"
        static let todayDateKey = "sipid.todayDateKey"
    }

    private init() {
        let storedInterval = defaults.integer(forKey: Keys.intervalMinutes)
        self.intervalMinutes = storedInterval > 0 ? storedInterval : 45

        let storedLock = defaults.integer(forKey: Keys.lockDurationSeconds)
        self.lockDurationSeconds = storedLock > 0 ? storedLock : 15

        if let rawMode = defaults.string(forKey: Keys.lockMode),
           let mode = LockEnforcementMode(rawValue: rawMode) {
            self.lockMode = mode
        } else {
            self.lockMode = .strictWithBypass
        }

        if let rawProvider = defaults.string(forKey: Keys.judgeProvider),
           let provider = JudgeProvider(rawValue: rawProvider) {
            self.judgeProvider = provider
        } else {
            self.judgeProvider = .gemini
        }

        let envKey = ProcessInfo.processInfo.environment["GEMINI_API_KEY"] ?? ""
        let savedKey = defaults.string(forKey: Keys.geminiAPIKey) ?? ""
        self.geminiAPIKey = savedKey.isEmpty ? envKey : savedKey

        let savedGeminiModel = defaults.string(forKey: Keys.geminiModel) ?? ""
        self.geminiModel = savedGeminiModel.isEmpty ? "gemini-2.5-flash" : savedGeminiModel

        let savedOllamaURL = defaults.string(forKey: Keys.ollamaBaseURL) ?? ""
        self.ollamaBaseURL = savedOllamaURL.isEmpty ? "http://127.0.0.1:11434" : savedOllamaURL

        let savedOllamaModel = defaults.string(forKey: Keys.ollamaModel) ?? ""
        self.ollamaModel = savedOllamaModel.isEmpty ? "gemma4:12b" : savedOllamaModel

        if defaults.object(forKey: Keys.soundEffectsEnabled) == nil {
            self.soundEffectsEnabled = true
        } else {
            self.soundEffectsEnabled = defaults.bool(forKey: Keys.soundEffectsEnabled)
        }

        let storedConf = defaults.double(forKey: Keys.detectorConfidenceThreshold)
        self.detectorConfidenceThreshold = storedConf > 0.05 ? storedConf : 0.22

        self.streakCount = defaults.integer(forKey: Keys.streakCount)

        let savedDate = defaults.string(forKey: Keys.todayDateKey)
        if savedDate == Self.todayKey() {
            self.todaySipCount = defaults.integer(forKey: Keys.todaySipCount)
        } else {
            self.todaySipCount = 0
        }
    }

    var effectiveGeminiKey: String {
        let trimmed = geminiAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        return (ProcessInfo.processInfo.environment["GEMINI_API_KEY"] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func recordVerifiedSip() {
        let today = Self.todayKey()
        if defaults.string(forKey: Keys.todayDateKey) != today {
            todaySipCount = 1
        } else {
            todaySipCount += 1
        }
        streakCount += 1
    }

    private static func todayKey() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date())
    }
}
