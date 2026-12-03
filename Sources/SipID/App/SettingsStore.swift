import Combine
import Foundation

enum JudgeProvider: String, CaseIterable, Identifiable {
    case gemini = "gemini"
    case ollama = "ollama"
    case localOnly = "local_only"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .gemini: return "Gemini Flash (Cloud)"
        case .ollama: return "Ollama (Local)"
        case .localOnly: return "On-device only (no AI judge)"
        }
    }

    var shortLabel: String {
        switch self {
        case .gemini: return "GEMINI"
        case .ollama: return "OLLAMA"
        case .localOnly: return "ON-DEVICE"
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
            return "Stay locked until verified (hold-to-skip after timer)"
        case .autoUnlockAfterTimeout:
            return "Auto-unlock when the timer ends"
        }
    }
}

@MainActor
final class SettingsStore: ObservableObject {
    static let shared = SettingsStore()

    private let defaults = UserDefaults.standard

    @Published var intervalMinutes: Int { didSet { defaults.set(intervalMinutes, forKey: Keys.intervalMinutes) } }
    @Published var lockDurationSeconds: Int { didSet { defaults.set(lockDurationSeconds, forKey: Keys.lockDurationSeconds) } }
    @Published var lockMode: LockEnforcementMode { didSet { defaults.set(lockMode.rawValue, forKey: Keys.lockMode) } }
    @Published var judgeProvider: JudgeProvider { didSet { defaults.set(judgeProvider.rawValue, forKey: Keys.judgeProvider) } }
    @Published var geminiAPIKey: String { didSet { defaults.set(geminiAPIKey, forKey: Keys.geminiAPIKey) } }
    @Published var geminiModel: String { didSet { defaults.set(geminiModel, forKey: Keys.geminiModel) } }
    @Published var ollamaBaseURL: String { didSet { defaults.set(ollamaBaseURL, forKey: Keys.ollamaBaseURL) } }
    @Published var ollamaModel: String { didSet { defaults.set(ollamaModel, forKey: Keys.ollamaModel) } }
    @Published var soundEffectsEnabled: Bool { didSet { defaults.set(soundEffectsEnabled, forKey: Keys.soundEffectsEnabled) } }
    @Published var detectorConfidenceThreshold: Double { didSet { defaults.set(detectorConfidenceThreshold, forKey: Keys.detectorConfidenceThreshold) } }
    @Published var minSipSeconds: Double { didSet { defaults.set(minSipSeconds, forKey: Keys.minSipSeconds) } }
    @Published var deferDuringCalls: Bool { didSet { defaults.set(deferDuringCalls, forKey: Keys.deferDuringCalls) } }
    @Published var onDeviceFallback: Bool { didSet { defaults.set(onDeviceFallback, forKey: Keys.onDeviceFallback) } }
    @Published var streakCount: Int { didSet { defaults.set(streakCount, forKey: Keys.streakCount) } }
    @Published var bestStreak: Int { didSet { defaults.set(bestStreak, forKey: Keys.bestStreak) } }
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
        static let minSipSeconds = "sipid.minSipSeconds"
        static let deferDuringCalls = "sipid.deferDuringCalls"
        static let onDeviceFallback = "sipid.onDeviceFallback"
        static let streakCount = "sipid.streakCount"
        static let bestStreak = "sipid.bestStreak"
        static let todaySipCount = "sipid.todaySipCount"
        static let todayDateKey = "sipid.todayDateKey"
    }

    private init() {
        let storedInterval = defaults.integer(forKey: Keys.intervalMinutes)
        intervalMinutes = storedInterval > 0 ? storedInterval : 45

        let storedLock = defaults.integer(forKey: Keys.lockDurationSeconds)
        lockDurationSeconds = storedLock > 0 ? storedLock : 15

        lockMode = defaults.string(forKey: Keys.lockMode).flatMap(LockEnforcementMode.init(rawValue:)) ?? .strictWithBypass
        judgeProvider = defaults.string(forKey: Keys.judgeProvider).flatMap(JudgeProvider.init(rawValue:)) ?? .gemini

        let envKey = ProcessInfo.processInfo.environment["GEMINI_API_KEY"] ?? ""
        let savedKey = defaults.string(forKey: Keys.geminiAPIKey) ?? ""
        geminiAPIKey = savedKey.isEmpty ? envKey : savedKey

        let savedGeminiModel = defaults.string(forKey: Keys.geminiModel) ?? ""
        geminiModel = savedGeminiModel.isEmpty ? "gemini-3.5-flash" : savedGeminiModel

        let savedOllamaURL = defaults.string(forKey: Keys.ollamaBaseURL) ?? ""
        ollamaBaseURL = savedOllamaURL.isEmpty ? "http://127.0.0.1:11434" : savedOllamaURL

        let savedOllamaModel = defaults.string(forKey: Keys.ollamaModel) ?? ""
        ollamaModel = savedOllamaModel.isEmpty ? "gemma4:12b" : savedOllamaModel

        soundEffectsEnabled = defaults.object(forKey: Keys.soundEffectsEnabled) == nil ? true : defaults.bool(forKey: Keys.soundEffectsEnabled)

        let storedConf = defaults.double(forKey: Keys.detectorConfidenceThreshold)
        detectorConfidenceThreshold = storedConf > 0.05 ? storedConf : 0.30

        let storedMinSip = defaults.double(forKey: Keys.minSipSeconds)
        minSipSeconds = storedMinSip > 0.1 ? storedMinSip : 0.8

        deferDuringCalls = defaults.object(forKey: Keys.deferDuringCalls) == nil ? true : defaults.bool(forKey: Keys.deferDuringCalls)
        onDeviceFallback = defaults.object(forKey: Keys.onDeviceFallback) == nil ? true : defaults.bool(forKey: Keys.onDeviceFallback)

        streakCount = defaults.integer(forKey: Keys.streakCount)
        bestStreak = max(defaults.integer(forKey: Keys.bestStreak), defaults.integer(forKey: Keys.streakCount))

        todaySipCount = defaults.string(forKey: Keys.todayDateKey) == Self.todayKey() ? defaults.integer(forKey: Keys.todaySipCount) : 0
    }

    var effectiveGeminiKey: String {
        let trimmed = geminiAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        return (ProcessInfo.processInfo.environment["GEMINI_API_KEY"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func makeJudge() -> HydrationJudge? {
        switch judgeProvider {
        case .gemini: return GeminiJudge(apiKey: effectiveGeminiKey, model: geminiModel)
        case .ollama: return OllamaJudge(baseURL: ollamaBaseURL, model: ollamaModel)
        case .localOnly: return nil
        }
    }

    var judgeDisplayName: String {
        makeJudge()?.displayLabel ?? "ON-DEVICE ONLY"
    }

    func recordVerifiedSip() {
        rollDayIfNeeded()
        todaySipCount += 1
        streakCount += 1
        bestStreak = max(bestStreak, streakCount)
    }

    /// Skipping a check breaks the streak.
    func recordSkippedCheck() {
        streakCount = 0
    }

    func rollDayIfNeeded() {
        if defaults.string(forKey: Keys.todayDateKey) != Self.todayKey(), todaySipCount != 0 {
            todaySipCount = 0
        }
    }

    private static func todayKey() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date())
    }
}
