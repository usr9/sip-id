import Foundation

final class GeminiJudge: HydrationJudge {
    private let apiKey: String
    private let model: String

    init(apiKey: String, model: String) {
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.model = model.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func verify(frames: [ProofFrame]) async throws -> HydrationVerdict {
        guard !apiKey.isEmpty else { throw JudgeError.missingAPIKey }
        guard !frames.isEmpty else { throw JudgeError.noFrames }

        let safeModel = model.isEmpty ? "gemini-2.5-flash" : model

        // Try with fast minimal thinkingConfig first; if a model rejects thinkingConfig (HTTP 400),
        // retry automatically without thinkingConfig while keeping maxOutputTokens=2048 + responseSchema.
        do {
            return try await sendRequest(frames: frames, model: safeModel, includeThinkingConfig: true)
        } catch JudgeError.httpFailure(let code, _) where code == 400 {
            return try await sendRequest(frames: frames, model: safeModel, includeThinkingConfig: false)
        }
    }

    private func sendRequest(
        frames: [ProofFrame],
        model safeModel: String,
        includeThinkingConfig: Bool
    ) async throws -> HydrationVerdict {
        let urlString = "https://generativelanguage.googleapis.com/v1beta/models/\(safeModel):generateContent?key=\(apiKey)"
        guard let url = URL(string: urlString) else {
            throw JudgeError.invalidEndpoint(urlString)
        }

        var parts: [[String: Any]] = [
            ["text": "Here are \(frames.count) consecutive MacBook webcam frames captured ~0.75s apart during a hydration check. Judge whether the person took a genuine sip from a glass, cup, mug, or bottle."]
        ]

        for frame in frames {
            parts.append(["text": String(format: "Frame %d (T+%.1fs):", frame.index, frame.offsetSeconds)])
            parts.append([
                "inline_data": [
                    "mime_type": "image/jpeg",
                    "data": frame.jpegData.base64EncodedString()
                ]
            ])
        }

        let responseSchema: [String: Any] = [
            "type": "OBJECT",
            "properties": [
                "verified": ["type": "BOOLEAN"],
                "confidence": ["type": "NUMBER"],
                "vessel": ["type": "STRING"],
                "roast": ["type": "STRING"]
            ],
            "required": ["verified", "confidence", "vessel", "roast"]
        ]

        var generationConfig: [String: Any] = [
            "temperature": 0.2,
            "maxOutputTokens": 2048,
            "responseMimeType": "application/json",
            "responseSchema": responseSchema
        ]

        if includeThinkingConfig {
            let lower = safeModel.lowercased()
            if lower.contains("gemini-2.5") {
                generationConfig["thinkingConfig"] = ["thinkingBudget": 0]
            } else if lower.contains("gemini-3") || lower.contains("gemini-4") {
                generationConfig["thinkingConfig"] = ["thinkingLevel": "MINIMAL"]
            }
        }

        let payload: [String: Any] = [
            "systemInstruction": [
                "parts": [
                    ["text": HydrationJudgePrompt.systemInstruction]
                ]
            ],
            "contents": [
                [
                    "role": "user",
                    "parts": parts
                ]
            ],
            "generationConfig": generationConfig
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 25
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw JudgeError.malformedResponse("No HTTP response")
        }

        guard (200...299).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw JudgeError.httpFailure(http.statusCode, String(body.prefix(260)))
        }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = json["candidates"] as? [[String: Any]],
              let first = candidates.first,
              let content = first["content"] as? [String: Any],
              let respParts = content["parts"] as? [[String: Any]] else {
            let raw = String(data: data, encoding: .utf8) ?? ""
            throw JudgeError.malformedResponse(String(raw.prefix(240)))
        }

        // Filter out internal thought parts (`thought: true`) so we always parse the actual JSON output
        let answerTexts = respParts.compactMap { part -> String? in
            if (part["thought"] as? Bool) == true { return nil }
            return part["text"] as? String
        }
        guard let text = answerTexts.last ?? respParts.compactMap({ $0["text"] as? String }).last else {
            let finishReason = first["finishReason"] as? String ?? "UNKNOWN"
            throw JudgeError.malformedResponse("Empty response (finishReason: \(finishReason))")
        }

        return try HydrationJudgePrompt.parseVerdictJSON(from: text, providerLabel: safeModel.uppercased())
    }
}
