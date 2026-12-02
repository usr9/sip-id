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
        let urlString = "https://generativelanguage.googleapis.com/v1beta/models/\(safeModel):generateContent?key=\(apiKey)"
        guard let url = URL(string: urlString) else {
            throw JudgeError.invalidEndpoint(urlString)
        }

        var parts: [[String: Any]] = [
            ["text": HydrationJudgePrompt.systemInstruction],
            ["text": "Here are \(frames.count) consecutive webcam frames captured during a hydration check:"]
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

        let payload: [String: Any] = [
            "contents": [
                [
                    "role": "user",
                    "parts": parts
                ]
            ],
            "generationConfig": [
                "temperature": 0.2,
                "maxOutputTokens": 220,
                "responseMimeType": "application/json"
            ]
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
            throw JudgeError.httpFailure(http.statusCode, String(body.prefix(240)))
        }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = json["candidates"] as? [[String: Any]],
              let first = candidates.first,
              let content = first["content"] as? [String: Any],
              let respParts = content["parts"] as? [[String: Any]],
              let text = respParts.compactMap({ $0["text"] as? String }).first else {
            let raw = String(data: data, encoding: .utf8) ?? ""
            throw JudgeError.malformedResponse(String(raw.prefix(220)))
        }

        return try HydrationJudgePrompt.parseVerdictJSON(from: text, providerLabel: safeModel.uppercased())
    }
}
