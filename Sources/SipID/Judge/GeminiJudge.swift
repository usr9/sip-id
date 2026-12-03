import Foundation

final class GeminiJudge: HydrationJudge {
    private let apiKey: String
    private let model: String
    private static let baseURL = "https://generativelanguage.googleapis.com/v1beta/models"

    init(apiKey: String, model: String) {
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        self.model = trimmed.isEmpty ? "gemini-3.5-flash" : trimmed
    }

    var displayLabel: String { "GEMINI · \(model.uppercased())" }

    func verify(frames: [ProofFrame], evidence: SipEvidence) async throws -> HydrationVerdict {
        guard !apiKey.isEmpty else { throw JudgeError.missingAPIKey }
        guard !frames.isEmpty else { throw JudgeError.noFrames }

        // Minimal thinking keeps the verdict fast and stops thought tokens from truncating the JSON.
        // If a model rejects the thinking config (HTTP 400), retry once without it.
        do {
            return try await send(frames: frames, evidence: evidence, includeThinkingConfig: true)
        } catch JudgeError.httpFailure(let code, _) where code == 400 {
            return try await send(frames: frames, evidence: evidence, includeThinkingConfig: false)
        }
    }

    func healthCheck() async -> JudgeHealth {
        guard !apiKey.isEmpty else { return JudgeHealth(ok: false, message: "No Gemini API key") }
        guard let url = URL(string: "\(Self.baseURL)/\(model)") else {
            return JudgeHealth(ok: false, message: "Invalid model name")
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 6
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            if (200...299).contains(code) { return JudgeHealth(ok: true, message: "\(model) ready") }
            if code == 404 { return JudgeHealth(ok: false, message: "Model \(model) not found") }
            if code == 400 || code == 401 || code == 403 {
                return JudgeHealth(ok: false, message: "API key rejected (HTTP \(code))")
            }
            return JudgeHealth(ok: false, message: "HTTP \(code): \(JudgeError.compactDetail(from: data))")
        } catch {
            return JudgeHealth(ok: false, message: JudgeError.from(urlError: error).localizedDescription)
        }
    }

    func prewarm() async {
        // Nothing to load: the health check at lock time already opened the TLS connection.
    }

    private func send(frames: [ProofFrame], evidence: SipEvidence, includeThinkingConfig: Bool) async throws -> HydrationVerdict {
        guard let url = URL(string: "\(Self.baseURL)/\(model):generateContent") else {
            throw JudgeError.invalidEndpoint(model)
        }

        var parts: [[String: Any]] = [["text": HydrationJudgePrompt.userIntro(frames: frames, evidence: evidence)]]
        for frame in frames {
            parts.append(["text": HydrationJudgePrompt.frameCaption(frame)])
            parts.append(["inline_data": ["mime_type": "image/jpeg", "data": frame.jpegData.base64EncodedString()]])
        }

        var generationConfig: [String: Any] = [
            "temperature": 0.2,
            "maxOutputTokens": 2048,
            "responseMimeType": "application/json",
            "responseSchema": HydrationJudgePrompt.schema(gemini: true)
        ]
        if includeThinkingConfig {
            let lower = model.lowercased()
            if lower.contains("gemini-2.5") {
                generationConfig["thinkingConfig"] = ["thinkingBudget": lower.contains("pro") ? 128 : 0]
            } else if lower.contains("gemini-3") || lower.contains("gemini-4") {
                generationConfig["thinkingConfig"] = ["thinkingLevel": "low"]
            }
        }

        let payload: [String: Any] = [
            "systemInstruction": ["parts": [["text": HydrationJudgePrompt.systemInstruction]]],
            "contents": [["role": "user", "parts": parts]],
            "generationConfig": generationConfig
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 18
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Header auth keeps the key out of URLs, logs and error messages.
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw JudgeError.from(urlError: error)
        }
        guard let http = response as? HTTPURLResponse else {
            throw JudgeError.network("no HTTP response")
        }
        guard (200...299).contains(http.statusCode) else {
            throw JudgeError.httpFailure(http.statusCode, JudgeError.compactDetail(from: data))
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw JudgeError.malformedResponse("not JSON")
        }
        if let feedback = json["promptFeedback"] as? [String: Any], let reason = feedback["blockReason"] as? String {
            throw JudgeError.malformedResponse("blocked (\(reason))")
        }
        guard let candidates = json["candidates"] as? [[String: Any]], let first = candidates.first else {
            throw JudgeError.malformedResponse("no candidates")
        }
        let finishReason = first["finishReason"] as? String ?? ""
        let respParts = ((first["content"] as? [String: Any])?["parts"] as? [[String: Any]]) ?? []
        let answer = respParts
            .filter { ($0["thought"] as? Bool) != true }
            .compactMap { $0["text"] as? String }
            .joined()

        guard !answer.isEmpty else {
            throw JudgeError.malformedResponse("empty reply (\(finishReason.isEmpty ? "unknown" : finishReason))")
        }
        return try HydrationJudgePrompt.parseVerdictJSON(from: answer, providerLabel: displayLabel)
    }
}
