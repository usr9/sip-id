import Foundation

struct HydrationVerdict: Equatable, Codable {
    let verified: Bool
    let confidence: Double
    let vessel: String
    let roast: String
    let providerLabel: String

    enum CodingKeys: String, CodingKey {
        case verified
        case confidence
        case vessel
        case roast
    }

    init(verified: Bool, confidence: Double, vessel: String, roast: String, providerLabel: String) {
        self.verified = verified
        self.confidence = confidence
        self.vessel = vessel
        self.roast = roast
        self.providerLabel = providerLabel
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.verified = (try? container.decode(Bool.self, forKey: .verified)) ?? false
        self.confidence = (try? container.decode(Double.self, forKey: .confidence)) ?? 0.5
        self.vessel = (try? container.decode(String.self, forKey: .vessel)) ?? "unknown"
        self.roast = (try? container.decode(String.self, forKey: .roast)) ?? ""
        self.providerLabel = ""
    }
}

enum JudgeError: LocalizedError {
    case missingAPIKey
    case invalidEndpoint(String)
    case httpFailure(Int, String)
    case malformedResponse(String)
    case noFrames

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "Gemini API key missing — add it in Settings or switch to Ollama."
        case .invalidEndpoint(let url):
            return "Invalid endpoint URL: \(url)"
        case .httpFailure(let code, let detail):
            return "API HTTP \(code): \(detail)"
        case .malformedResponse(let detail):
            return "Unexpected judge response: \(detail)"
        case .noFrames:
            return "No frames captured to evaluate."
        }
    }
}

protocol HydrationJudge {
    func verify(frames: [ProofFrame]) async throws -> HydrationVerdict
}

enum HydrationJudgePrompt {
    static let systemInstruction = """
    You are SipID, a witty, sharp hydration verification AI judging a short 4-frame sequence captured ~0.7s apart from a MacBook webcam.
    Determine whether the person genuinely drank from a real drinking vessel (water bottle, cup, mug, glass, tumbler, flask) or faked it (mimed with empty hand, held bottle near chin without tilting/sipping, cap closed, covered camera).
    Be fair to opaque bottles/mugs: if a real bottle/cup reaches their lips and visibly tilts or stays at their mouth like a real sip, mark verified=true. If they are clearly faking, holding a capped bottle, or no vessel reaches their mouth, mark verified=false.
    Reply ONLY with valid JSON matching this schema:
    {"verified": true|false, "confidence": 0.0-1.0, "vessel": "bottle|cup|glass|mug|none", "roast": "punchy 4-12 word message"}
    """

    static func parseVerdictJSON(from rawText: String, providerLabel: String) throws -> HydrationVerdict {
        let cleaned = stripMarkdownFences(rawText)
        if let data = cleaned.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(HydrationVerdict.self, from: data) {
            return HydrationVerdict(
                verified: decoded.verified,
                confidence: decoded.confidence,
                vessel: decoded.vessel,
                roast: decoded.roast.isEmpty
                    ? (decoded.verified ? "Hydration confirmed. Back to shipping." : "Nice try — take a real sip.")
                    : decoded.roast,
                providerLabel: providerLabel
            )
        }

        // Extract first {...} JSON object if model wrapped prose around it
        if let start = cleaned.firstIndex(of: "{"),
           let end = cleaned.lastIndex(of: "}") {
            let slice = String(cleaned[start...end])
            if let data = slice.data(using: .utf8),
               let decoded = try? JSONDecoder().decode(HydrationVerdict.self, from: data) {
                return HydrationVerdict(
                    verified: decoded.verified,
                    confidence: decoded.confidence,
                    vessel: decoded.vessel,
                    roast: decoded.roast.isEmpty
                        ? (decoded.verified ? "Hydration confirmed." : "Take a real sip to unlock.")
                        : decoded.roast,
                    providerLabel: providerLabel
                )
            }
        }

        throw JudgeError.malformedResponse(String(cleaned.prefix(160)))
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
