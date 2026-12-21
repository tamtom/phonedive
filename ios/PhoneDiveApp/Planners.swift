import Foundation

struct PlannerTurn: Sendable {
    let taskID: String
    let system: String
    let text: String
    let imageBase64: String?
    let thinking: Bool

    init(taskID: String, system: String, text: String, imageBase64: String?, thinking: Bool = false) {
        self.taskID = taskID
        self.system = system
        self.text = text
        self.imageBase64 = imageBase64
        self.thinking = thinking
    }
}

struct PlannerError: LocalizedError, Sendable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Unified streaming planner protocol (parity with Android `Brain.kt`).
protocol Planner: Sendable {
    var name: String { get }
    func stream(turn: PlannerTurn, onText: @escaping @MainActor @Sendable (String) async -> Void) async throws
    func warm(system: String) async
    func end(taskID: String) async
}

extension Planner {
    func warm(system: String) async {}
    func end(taskID: String) async {}
}

private func readErrorDetail(from bytes: URLSession.AsyncBytes, limit: Int = 300) async -> String {
    var data = Data()
    do {
        for try await byte in bytes {
            data.append(byte)
            if data.count >= limit { break }
        }
    } catch {}
    let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
       let err = json["error"] as? [String: Any],
       let msg = err["message"] as? String, !msg.isEmpty {
        return msg
    }
    return raw
}

// MARK: - 1. Official ChatGPT Subscription Planner (OpenAI Responses API)

struct ChatGptPlanner: Planner {
    let auth: ChatGptAuth
    let model: String
    let effort: String
    var name: String { "chatgpt:\(model):\(effort)" }

    static func outputCap(_ effort: String) -> Int {
        switch effort {
        case "none", "minimal", "low": return 2000
        case "medium": return 6000
        case "high": return 12000
        default: return 24000
        }
    }

    func stream(turn: PlannerTurn, onText: @escaping @MainActor @Sendable (String) async -> Void) async throws {
        let token = try await auth.bearerToken()
        var content: [[String: Any]] = [["type": "input_text", "text": turn.text]]
        if let img = turn.imageBase64 {
            content.append(["type": "input_image", "image_url": "data:image/jpeg;base64,\(img)"])
        }
        let turnEffort = AdaptiveThinking.effectiveChatGptEffort(baseEffort: effort, thinking: turn.thinking)
        let cap = max(Self.outputCap(turnEffort), turn.thinking ? 2400 : 0)
        var body: [String: Any] = [
            "model": model,
            "store": false,
            "stream": true,
            "instructions": turn.system,
            "input": [["role": "user", "content": content]],
            // Reasoning tokens count against max_output_tokens, so a deeper level needs a larger cap.
            "max_output_tokens": cap
        ]
        if model.hasPrefix("gpt-5") || model.hasPrefix("gpt-6") || model.hasPrefix("o") {
            body["reasoning"] = ["effort": turnEffort]
        }

        var req = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!)
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (bytes, resp) = try await URLSession.shared.bytes(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(code) else {
            let detail = await readErrorDetail(from: bytes)
            throw PlannerError(detail.isEmpty ? L10n.f("planner.http", "ChatGPT", code) : L10n.f("planner.http_detail", "ChatGPT", code, detail))
        }
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard line.hasPrefix("data:") else { continue }
            let payload = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" { break }
            guard let data = payload.data(using: .utf8),
                  let ev = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            let type = ev["type"] as? String ?? ""
            if type == "response.output_text.delta", let delta = ev["delta"] as? String, !delta.isEmpty {
                await onText(delta)
            } else if type == "error" || type == "response.failed" {
                let errObj = ev["error"] as? [String: Any]
                throw PlannerError(errObj?["message"] as? String ?? ev["message"] as? String ?? L10n.t("planner.chatgpt_error"))
            }
        }
    }
}

// MARK: - 2. DeepSeek Planner (`deepseek-flash` / `deepseek-chat`)

private final class DeepSeekVisionCache: @unchecked Sendable {
    static let shared = DeepSeekVisionCache()
    private let lock = NSLock()
    private var textOnlyModels: Set<String> = []

    func isTextOnly(_ model: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return textOnlyModels.contains(model)
    }

    func markTextOnly(_ model: String) {
        lock.lock(); defer { lock.unlock() }
        textOnlyModels.insert(model)
    }
}

struct DeepSeekPlanner: Planner {
    let apiKey: String
    let model: String
    var name: String { "deepseek:\(model)" }

    func stream(turn: PlannerTurn, onText: @escaping @MainActor @Sendable (String) async -> Void) async throws {
        let wantImage = turn.imageBase64 != nil && !DeepSeekVisionCache.shared.isTextOnly(model)
        do {
            try await streamOnce(turn: turn, includeImage: wantImage, onText: onText)
        } catch let err as PlannerError where wantImage && (
            err.message.lowercased().contains("image_url")
                || err.message.lowercased().contains("unknown variant")
                || err.message.lowercased().contains("vision")
                || err.message.contains("HTTP 400")
        ) {
            // Remember text-only endpoint so subsequent turns never waste a 400 retry.
            DeepSeekVisionCache.shared.markTextOnly(model)
            try await streamOnce(turn: turn, includeImage: false, onText: onText)
        }
    }

    private func streamOnce(
        turn: PlannerTurn,
        includeImage: Bool,
        onText: @escaping @MainActor @Sendable (String) async -> Void
    ) async throws {
        let userContent: Any
        if includeImage, let img = turn.imageBase64 {
            userContent = [
                ["type": "text", "text": turn.text],
                ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(img)"]]
            ]
        } else {
            userContent = turn.text
        }
        var body: [String: Any] = [
            "model": model,
            "stream": true,
            "max_tokens": turn.thinking ? 2200 : 700,
            "thinking": ["type": turn.thinking ? "enabled" : "disabled"],
            "messages": [
                ["role": "system", "content": turn.system],
                ["role": "user", "content": userContent]
            ]
        ]
        if !turn.thinking {
            body["temperature"] = 0.15
        }

        var req = URLRequest(url: URL(string: "https://api.deepseek.com/chat/completions")!)
        req.httpMethod = "POST"
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (bytes, resp) = try await URLSession.shared.bytes(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(code) else {
            let detail = await readErrorDetail(from: bytes)
            throw PlannerError(detail.isEmpty ? L10n.f("planner.http", "DeepSeek", code) : L10n.f("planner.http_detail", "DeepSeek", code, detail))
        }
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard line.hasPrefix("data:") else { continue }
            let payload = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" { break }
            guard let data = payload.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = obj["choices"] as? [[String: Any]],
                  let delta = choices.first?["delta"] as? [String: Any],
                  let text = delta["content"] as? String, !text.isEmpty else { continue }
            await onText(text)
        }
    }
}

// MARK: - 3. Gemini Flash Planner (`gemini-3.8-flash`)

struct GeminiFlashPlanner: Planner {
    let apiKey: String
    let model: String
    var name: String { "gemini:\(model)" }

    func stream(turn: PlannerTurn, onText: @escaping @MainActor @Sendable (String) async -> Void) async throws {
        var parts: [[String: Any]] = [["text": turn.text]]
        if let img = turn.imageBase64 {
            parts.append(["inline_data": ["mime_type": "image/jpeg", "data": img]])
        }
        let thinkingConfig: [String: Any] = turn.thinking
            ? ["thinkingBudget": 512, "includeThoughts": false]
            : ["thinkingBudget": 0]
        let body: [String: Any] = [
            "system_instruction": ["parts": [["text": turn.system]]],
            "contents": [["role": "user", "parts": parts]],
            "generationConfig": [
                "temperature": 0.15,
                "maxOutputTokens": turn.thinking ? 1600 : 700,
                "thinkingConfig": thinkingConfig
            ]
        ]

        let urlStr = "https://generativelanguage.googleapis.com/v1beta/models/\(model):streamGenerateContent?alt=sse&key=\(apiKey)"
        var req = URLRequest(url: URL(string: urlStr)!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (bytes, resp) = try await URLSession.shared.bytes(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(code) else {
            let detail = await readErrorDetail(from: bytes)
            throw PlannerError(detail.isEmpty ? L10n.f("planner.http", "Gemini Flash", code) : L10n.f("planner.http_detail", "Gemini Flash", code, detail))
        }
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard line.hasPrefix("data:") else { continue }
            let payload = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            guard !payload.isEmpty,
                  let data = payload.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let candidates = obj["candidates"] as? [[String: Any]],
                  let content = candidates.first?["content"] as? [String: Any],
                  let respParts = content["parts"] as? [[String: Any]] else { continue }
            let text = respParts
                .filter { ($0["thought"] as? Bool) != true }
                .compactMap { $0["text"] as? String }
                .joined()
            if !text.isEmpty { await onText(text) }
        }
    }
}

// MARK: - 4. Claude Code Subscription Bridge Planner (`bridge/claude-bridge.mjs`)

struct ClaudeBridgePlanner: Planner {
    let baseURL: String
    let model: String
    let effort: String
    var name: String { "claude:\(model)/\(effort)" }

    func stream(turn: PlannerTurn, onText: @escaping @MainActor @Sendable (String) async -> Void) async throws {
        var payload: [String: Any] = [
            "task": turn.taskID,
            "model": model,
            "effort": effort,
            "system": turn.system,
            "text": turn.text
        ]
        if let img = turn.imageBase64 { payload["image"] = img }

        let trimmed = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(trimmed)/turn") else {
            throw PlannerError(L10n.t("planner.bad_bridge_url"))
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (bytes, resp) = try await URLSession.shared.bytes(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(code) else {
            let detail = await readErrorDetail(from: bytes)
            throw PlannerError(detail.isEmpty ? L10n.f("planner.http", "Claude Bridge", code) : L10n.f("planner.http_detail", "Claude Bridge", code, detail))
        }
        for try await line in bytes.lines {
            try Task.checkCancellation()
            await onText(line + "\n")
        }
    }

    func warm(system: String) async {
        let trimmed = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(trimmed)/warm") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["model": model, "effort": effort, "system": system])
        _ = try? await URLSession.shared.data(for: req)
    }

    func end(taskID: String) async {
        let trimmed = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(trimmed)/end") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["task": taskID])
        _ = try? await URLSession.shared.data(for: req)
    }
}
