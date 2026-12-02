import Foundation

final class OllamaJudge: HydrationJudge {
    private let baseURL: String
    private let model: String

    init(baseURL: String, model: String) {
        self.baseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        self.model = model.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func verify(frames: [ProofFrame]) async throws -> HydrationVerdict {
        guard !frames.isEmpty else { throw JudgeError.noFrames }

        let endpoint = "\(baseURL)/api/chat"
        guard let url = URL(string: endpoint) else {
            throw JudgeError.invalidEndpoint(endpoint)
        }

        let safeModel = model.isEmpty ? "gemma4:12b" : model
        let images = frames.map { $0.jpegData.base64EncodedString() }

        let payload: [String: Any] = [
            "model": safeModel,
            "stream": false,
            "format": "json",
            "options": [
                "temperature": 0.2
            ],
            "messages": [
                [
                    "role": "system",
                    "content": HydrationJudgePrompt.systemInstruction
                ],
                [
                    "role": "user",
                    "content": "Judge these \(frames.count) sequential webcam frames (spaced ~0.7s apart). Did the person genuinely drink from a bottle/cup/glass? Reply JSON only.",
                    "images": images
                ]
            ]
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 45
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw JudgeError.malformedResponse("No HTTP response from Ollama")
        }

        guard (200...299).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw JudgeError.httpFailure(http.statusCode, String(body.prefix(240)))
        }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let message = json["message"] as? [String: Any],
              let content = message["content"] as? String else {
            let raw = String(data: data, encoding: .utf8) ?? ""
            throw JudgeError.malformedResponse(String(raw.prefix(220)))
        }

        return try HydrationJudgePrompt.parseVerdictJSON(from: content, providerLabel: "OLLAMA · \(safeModel.uppercased())")
    }
}
