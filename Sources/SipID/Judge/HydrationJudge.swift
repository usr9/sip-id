import Foundation

enum VerdictSource: String, Codable, Equatable {
    case judge
    case judgeWithLocalSupport
    case onDevice
    case error
}

struct HydrationVerdict: Equatable, Codable {
    var verified: Bool
    var confidence: Double
    var sipProbability: Double
    var vessel: String
    var vesselAtLips: Bool
    var observations: String
    var roast: String
    var providerLabel: String
    var source: VerdictSource = .judge

    enum CodingKeys: String, CodingKey {
        case verified
        case confidence
        case sipProbability = "sip_probability"
        case vessel
        case vesselAtLips = "vessel_at_lips"
        case observations
        case reason
        case roast
    }

    init(
        verified: Bool,
        confidence: Double,
        sipProbability: Double? = nil,
        vessel: String,
        vesselAtLips: Bool = false,
        observations: String = "",
        roast: String,
        providerLabel: String,
        source: VerdictSource = .judge
    ) {
        self.verified = verified
        self.confidence = confidence
        self.sipProbability = sipProbability ?? (verified ? confidence : 1 - confidence)
        self.vessel = vessel
        self.vesselAtLips = vesselAtLips
        self.observations = observations
        self.roast = roast
        self.providerLabel = providerLabel
        self.source = source
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        verified = Self.decodeBool(c, .verified) ?? false
        confidence = Self.decodeDouble(c, .confidence) ?? 0.5
        sipProbability = Self.decodeDouble(c, .sipProbability) ?? (verified ? confidence : 1 - confidence)
        vessel = (try? c.decode(String.self, forKey: .vessel)) ?? "unknown"
        vesselAtLips = Self.decodeBool(c, .vesselAtLips) ?? false
        observations = (try? c.decode(String.self, forKey: .observations))
            ?? (try? c.decode(String.self, forKey: .reason))
            ?? ""
        roast = (try? c.decode(String.self, forKey: .roast)) ?? ""
        providerLabel = ""
        source = .judge
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(verified, forKey: .verified)
        try c.encode(confidence, forKey: .confidence)
        try c.encode(sipProbability, forKey: .sipProbability)
        try c.encode(vessel, forKey: .vessel)
        try c.encode(vesselAtLips, forKey: .vesselAtLips)
        try c.encode(observations, forKey: .observations)
        try c.encode(roast, forKey: .roast)
    }

    // Small models sometimes return "true"/"0.8" as strings: accept both.
    private static func decodeBool(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Bool? {
        if let b = try? c.decode(Bool.self, forKey: key) { return b }
        if let s = try? c.decode(String.self, forKey: key) { return ["true", "yes", "1"].contains(s.lowercased()) }
        return nil
    }

    private static func decodeDouble(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Double? {
        if let d = try? c.decode(Double.self, forKey: key) { return max(0, min(1, d > 1 ? d / 100 : d)) }
        if let s = try? c.decode(String.self, forKey: key), let d = Double(s) { return max(0, min(1, d > 1 ? d / 100 : d)) }
        return nil
    }
}

enum JudgeError: LocalizedError {
    case missingAPIKey
    case invalidEndpoint(String)
    case httpFailure(Int, String)
    case malformedResponse(String)
    case noFrames
    case network(String)
    case modelNotInstalled(String)

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "No Gemini API key. Add it in Settings or switch the judge to Ollama."
        case .invalidEndpoint(let url):
            return "Invalid judge URL: \(url)"
        case .httpFailure(let code, let detail):
            return "Judge returned HTTP \(code)\(detail.isEmpty ? "" : ": \(detail)")"
        case .malformedResponse(let detail):
            return "Judge reply was unreadable\(detail.isEmpty ? "" : ": \(detail)")"
        case .noFrames:
            return "No proof frames were captured."
        case .network(let detail):
            return "Judge unreachable: \(detail)"
        case .modelNotInstalled(let model):
            return "Ollama model \(model) is not installed (run: ollama pull \(model))."
        }
    }

    /// Worth one automatic retry.
    var isTransient: Bool {
        switch self {
        case .httpFailure(let code, _):
            return code == 408 || code == 429 || code >= 500
        case .network, .malformedResponse:
            return true
        default:
            return false
        }
    }

    var shortLabel: String {
        switch self {
        case .missingAPIKey: return "no API key"
        case .httpFailure(let code, _): return "HTTP \(code)"
        case .network: return "offline"
        case .malformedResponse: return "bad reply"
        case .modelNotInstalled: return "model missing"
        default: return "error"
        }
    }

    /// Extracts Google's human-readable error message from a JSON error body.
    static func compactDetail(from data: Data) -> String {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let err = json["error"] as? [String: Any], let msg = err["message"] as? String {
                return String(msg.prefix(180))
            }
            if let msg = json["error"] as? String {
                return String(msg.prefix(180))
            }
        }
        return String((String(data: data, encoding: .utf8) ?? "").prefix(180))
    }

    static func from(urlError: Error) -> JudgeError {
        if let e = urlError as? JudgeError { return e }
        if let u = urlError as? URLError {
            switch u.code {
            case .timedOut: return .network("timed out")
            case .notConnectedToInternet: return .network("no internet connection")
            case .cannotConnectToHost, .cannotFindHost: return .network("cannot connect")
            default: return .network(u.localizedDescription)
            }
        }
        return .network(urlError.localizedDescription)
    }
}

struct JudgeHealth: Equatable {
    let ok: Bool
    let message: String
}

protocol HydrationJudge: Sendable {
    var displayLabel: String { get }
    func verify(frames: [ProofFrame], evidence: SipEvidence) async throws -> HydrationVerdict
    func healthCheck() async -> JudgeHealth
    func prewarm() async
}

extension HydrationJudge {
    /// One retry with backoff on transient failures (rate limits, 5xx, timeouts, garbled JSON).
    func verifyWithRetry(frames: [ProofFrame], evidence: SipEvidence) async throws -> HydrationVerdict {
        do {
            return try await verify(frames: frames, evidence: evidence)
        } catch {
            let judgeError = JudgeError.from(urlError: error)
            guard judgeError.isTransient, !Task.isCancelled else { throw judgeError }
            try await Task.sleep(nanoseconds: 900_000_000)
            do {
                return try await verify(frames: frames, evidence: evidence)
            } catch {
                throw JudgeError.from(urlError: error)
            }
        }
    }
}

enum HydrationJudgePrompt {
    static let systemInstruction = """
    You are SipID, the hydration verification judge of a macOS app. The user's screen is locked until they drink.
    You receive a short chronological sequence of mirrored webcam frames covering one drinking attempt, each tagged with its role:
    APPROACH (just before the vessel reached the mouth), SIP (while at the mouth), LOWER (after lowering).

    Decide whether the person genuinely drank from a real drinking vessel (glass, cup, mug, bottle, can, tumbler, flask).

    Mark verified = true when ANY frame shows a real vessel touching or at the lips, typically with the vessel or head tilted,
    or the bottle/glass raised against the mouth. Liquid does not need to be visible: clear glasses are hard to see on webcams,
    and a hand gripping a glass at the lips with a visible rim, reflection or base counts. Be generous with honest attempts.

    Mark verified = false only when it is clearly fake: an empty hand miming, a closed/capped bottle, the vessel never
    reaches the mouth (held at the chin or chest only), a non-drink object (phone, fist, pen), or the camera is covered/dark.

    Fill the fields in this order:
    - observations: max 25 words, what actually happens across the frames.
    - vessel: one of glass, cup, mug, bottle, can, other, none.
    - vessel_at_lips: true if any frame shows the vessel at the lips.
    - sip_probability: 0.0-1.0, how likely a real sip happened.
    - verified: your final decision.
    - confidence: 0.0-1.0, how sure you are about that decision.
    - roast: one witty line, 4-12 words. Congratulate on success, tease on failure. No emojis.
    Reply with JSON only.
    """

    static func userIntro(frames: [ProofFrame], evidence: SipEvidence) -> String {
        let roles = frames.map { String(format: "%@ @ %+.1fs", $0.role.label, $0.offsetSeconds) }.joined(separator: ", ")
        return "Drinking attempt with \(frames.count) frames (\(roles)). \(evidence.promptSummary)"
    }

    static func frameCaption(_ frame: ProofFrame) -> String {
        String(format: "Frame %d · %@ · %+.1fs:", frame.index, frame.role.label, frame.offsetSeconds)
    }

    /// JSON schema shared by Gemini (OpenAPI subset) and Ollama (JSON schema).
    static func schema(gemini: Bool) -> [String: Any] {
        let string = gemini ? "STRING" : "string"
        let bool = gemini ? "BOOLEAN" : "boolean"
        let number = gemini ? "NUMBER" : "number"
        var schema: [String: Any] = [
            "type": gemini ? "OBJECT" : "object",
            "properties": [
                "observations": ["type": string],
                "vessel": ["type": string, "enum": ["glass", "cup", "mug", "bottle", "can", "other", "none"]],
                "vessel_at_lips": ["type": bool],
                "sip_probability": ["type": number],
                "verified": ["type": bool],
                "confidence": ["type": number],
                "roast": ["type": string]
            ],
            "required": ["observations", "vessel", "vessel_at_lips", "sip_probability", "verified", "confidence", "roast"]
        ]
        if gemini {
            schema["propertyOrdering"] = ["observations", "vessel", "vessel_at_lips", "sip_probability", "verified", "confidence", "roast"]
        }
        return schema
    }

    static func parseVerdictJSON(from rawText: String, providerLabel: String) throws -> HydrationVerdict {
        let cleaned = stripMarkdownFences(rawText)
        var candidates = [cleaned]
        if let start = cleaned.firstIndex(of: "{"), let end = cleaned.lastIndex(of: "}"), start < end {
            candidates.append(String(cleaned[start...end]))
        }

        for text in candidates {
            guard let data = text.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  object["verified"] != nil || object["sip_probability"] != nil,
                  var verdict = try? JSONDecoder().decode(HydrationVerdict.self, from: data) else {
                continue
            }
            if object["verified"] == nil {
                verdict.verified = verdict.sipProbability >= 0.5
            }
            verdict.providerLabel = providerLabel
            if verdict.roast.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                verdict.roast = verdict.verified ? "Hydration confirmed. Back to shipping." : "Nice try. Take a real sip."
            }
            return verdict
        }

        let preview = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        throw JudgeError.malformedResponse(preview.isEmpty ? "empty reply" : String(preview.prefix(120)))
    }

    private static func stripMarkdownFences(_ text: String) -> String {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("```") {
            if let firstNewline = s.firstIndex(of: "\n") {
                s = String(s[s.index(after: firstNewline)...])
            }
            if s.hasSuffix("```") {
                s = String(s.dropLast(3))
            }
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
