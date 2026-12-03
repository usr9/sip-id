import Foundation

final class OllamaJudge: HydrationJudge {
    private let baseURL: String
    private let model: String

    init(baseURL: String, model: String) {
        var base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        self.baseURL = base.isEmpty ? "http://127.0.0.1:11434" : base
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        self.model = trimmed.isEmpty ? "gemma4:12b" : trimmed
    }

    var displayLabel: String { "OLLAMA · \(model.uppercased())" }

    /// Lists installed models (used by Settings and the health check).
    static func installedModels(baseURL: String) async -> [String]? {
        var base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        guard let url = URL(string: "\(base)/api/tags") else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 3
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = json["models"] as? [[String: Any]] else {
            return nil
        }
        return models.compactMap { $0["name"] as? String }.sorted()
    }

    func healthCheck() async -> JudgeHealth {
        guard let models = await Self.installedModels(baseURL: baseURL) else {
            return JudgeHealth(ok: false, message: "Ollama is not running at \(baseURL)")
        }
        let wanted = model.contains(":") ? model : "\(model):latest"
        guard models.contains(model) || models.contains(wanted) else {
            return JudgeHealth(ok: false, message: "\(model) not installed")
        }
        return JudgeHealth(ok: true, message: "\(model) ready")
    }

    /// Loads the model into memory while the user drinks so the verdict is not delayed by a cold start.
    func prewarm() async {
        guard let url = URL(string: "\(baseURL)/api/generate") else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["model": model, "prompt": "", "keep_alive": "30m"])
        _ = try? await URLSession.shared.data(for: request)
    }

    func verify(frames: [ProofFrame], evidence: SipEvidence) async throws -> HydrationVerdict {
        guard !frames.isEmpty else { throw JudgeError.noFrames }
        do {
            return try await send(frames: frames, evidence: evidence, format: HydrationJudgePrompt.schema(gemini: false))
        } catch JudgeError.httpFailure(let code, let detail) where code == 400 || code == 500 {
            if detail.lowercased().contains("not found") { throw JudgeError.modelNotInstalled(model) }
            // Older Ollama builds only accept "json" as format.
            return try await send(frames: frames, evidence: evidence, format: "json")
        }
    }

    private func send(frames: [ProofFrame], evidence: SipEvidence, format: Any) async throws -> HydrationVerdict {
        guard let url = URL(string: "\(baseURL)/api/chat") else {
            throw JudgeError.invalidEndpoint(baseURL)
        }

        let captions = frames.map(HydrationJudgePrompt.frameCaption).joined(separator: " ")
        let payload: [String: Any] = [
            "model": model,
            "stream": false,
            "format": format,
            "keep_alive": "30m",
            "options": ["temperature": 0.2],
            "messages": [
                ["role": "system", "content": HydrationJudgePrompt.systemInstruction],
                [
                    "role": "user",
                    "content": HydrationJudgePrompt.userIntro(frames: frames, evidence: evidence)
                        + " Images are attached in order: \(captions) Reply with JSON only.",
                    "images": frames.map { $0.jpegData.base64EncodedString() }
                ]
            ]
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw JudgeError.from(urlError: error)
        }
        guard let http = response as? HTTPURLResponse else {
            throw JudgeError.network("no HTTP response from Ollama")
        }
        guard (200...299).contains(http.statusCode) else {
            let detail = JudgeError.compactDetail(from: data)
            if http.statusCode == 404 { throw JudgeError.modelNotInstalled(model) }
            throw JudgeError.httpFailure(http.statusCode, detail)
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let message = json["message"] as? [String: Any],
              let content = message["content"] as? String else {
            throw JudgeError.malformedResponse("unexpected Ollama reply")
        }
        return try HydrationJudgePrompt.parseVerdictJSON(from: content, providerLabel: displayLabel)
    }
}
