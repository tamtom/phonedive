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

/// Shared low-latency session and 2.2-second hedged request runner (adapted from Mobile Dive `RouterCall.first`).
/// Occasionally an upstream queue stalls for 6–10 s; sending a duplicate idempotent request after 2.2 s
/// and taking whichever responds with headers first cuts tail latency without doubling normal traffic.
private enum PlannerHTTP {
    static let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 25
        cfg.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: cfg)
    }()

    static func hedgedBytes(
        for request: URLRequest,
        hedgeAfter: Duration? = .milliseconds(2200)
    ) async throws -> (URLSession.AsyncBytes, URLResponse) {
        var req = request
        req.networkServiceType = .responsiveData
        let sent = req
        let http = session
        guard let hedgeAfter else {
            return try await http.bytes(for: sent)
        }
        return try await withThrowingTaskGroup(of: Result<(URLSession.AsyncBytes, URLResponse), Error>.self) { group in
            group.addTask {
                do { return .success(try await http.bytes(for: sent)) }
                catch { return .failure(error) }
            }
            group.addTask {
                do {
                    try await Task.sleep(for: hedgeAfter)
                    return .success(try await http.bytes(for: sent))
                } catch {
                    return .failure(error)
                }
            }
            defer { group.cancelAll() }
            var fallback: (URLSession.AsyncBytes, URLResponse)?
            var lastError: Error?
            while let result = try await group.next() {
                switch result {
                case .success(let pair):
                    let code = (pair.1 as? HTTPURLResponse)?.statusCode ?? 200
                    // Return immediately on 2xx or non-retryable 4xx (except 429); wait for hedge on 429/5xx.
                    if (200...299).contains(code) || ((400...499).contains(code) && code != 429) {
                        return pair
                    }
                    fallback = pair
                case .failure(let error):
                    if error is CancellationError { throw error }
                    lastError = error
                }
            }
            if let fallback { return fallback }
            throw lastError ?? URLError(.unknown)
        }
    }
}

/// Tracks OpenRouter session requests, average step latency, cumulative spend (`usage.cost`), and remaining credit.
final class OpenRouterSpendTracker: @unchecked Sendable {
    static let shared = OpenRouterSpendTracker()
    private let lock = NSLock()
    private var totalUSD: Double = 0
    private var stepCount: Int = 0
    private var totalDuration: Double = 0
    private var creditUSD: Double?

    func add(_ usd: Double) {
        guard usd.isFinite, usd > 0 else { return }
        lock.withLock { totalUSD += usd }
    }

    func recordStep(seconds: Double) {
        guard seconds.isFinite, seconds >= 0 else { return }
        lock.withLock {
            stepCount += 1
            totalDuration += seconds
        }
    }

    func setCredit(_ usd: Double?) {
        lock.withLock { creditUSD = usd }
    }

    var total: Double { lock.withLock { totalUSD } }
    var requests: Int { lock.withLock { stepCount } }
    var avgStepSeconds: Double? {
        lock.withLock { stepCount > 0 ? totalDuration / Double(stepCount) : nil }
    }
    var remainingCredit: Double? { lock.withLock { creditUSD } }

    func reset() {
        lock.withLock {
            totalUSD = 0
            stepCount = 0
            totalDuration = 0
        }
    }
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
        req.networkServiceType = .responsiveData
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let isFastTurn = !turn.thinking && ["none", "minimal", "low"].contains(turnEffort)
        let (bytes, resp) = try await PlannerHTTP.hedgedBytes(
            for: req,
            hedgeAfter: isFastTurn ? .milliseconds(2200) : nil
        )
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
        let emitted = FailoverEmissionFlag()
        let tracking: @MainActor @Sendable (String) async -> Void = { chunk in
            if !chunk.isEmpty { emitted.mark() }
            await onText(chunk)
        }
        do {
            try await streamOnce(turn: turn, includeImage: wantImage, enableThinking: turn.thinking, onText: tracking)
            // If reasoning consumed the full token budget and emitted 0 command text, retry fast with thinking off.
            if turn.thinking && !emitted.emitted {
                try await streamOnce(
                    turn: turn,
                    includeImage: wantImage && !DeepSeekVisionCache.shared.isTextOnly(model),
                    enableThinking: false,
                    onText: tracking
                )
            }
        } catch let err as PlannerError where !emitted.emitted && wantImage && (
            err.message.lowercased().contains("image_url")
                || err.message.lowercased().contains("unknown variant")
                || err.message.lowercased().contains("vision")
                || err.message.contains("HTTP 400")
        ) {
            // Remember text-only endpoint so subsequent turns never waste a 400 retry.
            DeepSeekVisionCache.shared.markTextOnly(model)
            try await streamOnce(turn: turn, includeImage: false, enableThinking: turn.thinking, onText: tracking)
            if turn.thinking && !emitted.emitted {
                try await streamOnce(turn: turn, includeImage: false, enableThinking: false, onText: tracking)
            }
        }
    }

    func warm(system: String) async {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: "https://openrouter.ai/api/v1/key") else { return }
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.networkServiceType = .responsiveData
        req.setValue("Bearer \(trimmed)", forHTTPHeaderField: "Authorization")
        guard let (data, resp) = try? await PlannerHTTP.session.data(for: req),
              let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let info = root["data"] as? [String: Any] else { return }
        if let remaining = info["limit_remaining"] as? Double, remaining.isFinite, remaining >= 0 {
            OpenRouterSpendTracker.shared.setCredit(remaining)
        }
    }

    private func streamOnce(
        turn: PlannerTurn,
        includeImage: Bool,
        enableThinking: Bool,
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
            "max_tokens": enableThinking ? 3072 : 700,
            "thinking": ["type": enableThinking ? "enabled" : "disabled"],
            "messages": [
                ["role": "system", "content": turn.system],
                ["role": "user", "content": userContent]
            ]
        ]
        if !enableThinking {
            body["temperature"] = 0.15
        }

        var req = URLRequest(url: URL(string: "https://api.deepseek.com/chat/completions")!)
        req.httpMethod = "POST"
        req.networkServiceType = .responsiveData
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (bytes, resp) = try await PlannerHTTP.hedgedBytes(
            for: req,
            hedgeAfter: enableThinking ? nil : .milliseconds(2200)
        )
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
        req.networkServiceType = .responsiveData
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (bytes, resp) = try await PlannerHTTP.hedgedBytes(
            for: req,
            hedgeAfter: turn.thinking ? nil : .milliseconds(2200)
        )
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
        req.networkServiceType = .responsiveData
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (bytes, resp) = try await PlannerHTTP.session.bytes(for: req)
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

// MARK: - 5. OpenRouter Planner (any OpenAI-compatible chat model, one key)

extension OpenRouterCatalog {
    /// Loads the live model list. The call needs no key. The presets come first, then the other models by name.
    static func fetchModels() async throws -> [OpenRouterModelInfo] {
        var req = URLRequest(url: URL(string: "https://openrouter.ai/api/v1/models")!)
        req.httpMethod = "GET"
        req.timeoutInterval = 20
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("https://github.com/tamtom/phonedive", forHTTPHeaderField: "HTTP-Referer")
        req.setValue("PhoneDive", forHTTPHeaderField: "X-Title")
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(code) else {
            throw PlannerError(L10n.f("planner.http", "OpenRouter", code))
        }
        let models = parseModels(data)
        guard !models.isEmpty else { throw PlannerError(L10n.t("openrouter.models_empty")) }
        return models
    }
}

/// An HTTP failure from OpenRouter. The planner reads the code to decide on a retry.
private struct OpenRouterHTTPError: Error {
    let code: Int
    let detail: String
    var lower: String { detail.lowercased() }

    var asPlannerError: PlannerError {
        PlannerError(detail.isEmpty ? L10n.f("planner.http", "OpenRouter", code) : L10n.f("planner.http_detail", "OpenRouter", code, detail))
    }

    /// 429 and 5xx are temporary.
    var isTransient: Bool { code == 429 || (500...599).contains(code) }

    /// A text-only model answers 400, 404 or 422 with a message about image input.
    var rejectsImage: Bool {
        guard [400, 404, 422].contains(code), !rejectsReasoning else { return false }
        return ["image", "vision", "multimodal", "modalit"].contains { lower.contains($0) }
    }

    /// A plain 400 with no useful message. A retry with no image can help.
    var isGenericBadRequest: Bool { code == 400 && !rejectsReasoning && !rejectsImage }

    var rejectsReasoning: Bool {
        (code == 400 || code == 422) && lower.contains("reasoning")
    }
}

struct OpenRouterPlanner: Planner {
    let apiKey: String
    let model: String
    var name: String { "openrouter:\(model)" }

    private static let retryDelays: [Double] = [0.4, 1.0]

    func stream(turn: PlannerTurn, onText: @escaping @MainActor @Sendable (String) async -> Void) async throws {
        let visionKey = "openrouter:\(model)"
        var includeImage = turn.imageBase64 != nil && !DeepSeekVisionCache.shared.isTextOnly(visionKey)
        var includeReasoning = true
        var retries = 0
        var adjustments = 0
        while true {
            let emitted = FailoverEmissionFlag()
            do {
                try await streamOnce(turn: turn, includeImage: includeImage, includeReasoning: includeReasoning, emitted: emitted, onText: onText)
                return
            } catch let err as OpenRouterHTTPError {
                if Task.isCancelled { throw CancellationError() }
                // A text-only model: drop the image once and remember it for the next turns.
                if includeImage, err.rejectsImage, adjustments < 3 {
                    DeepSeekVisionCache.shared.markTextOnly(visionKey)
                    includeImage = false
                    adjustments += 1
                    continue
                }
                if includeReasoning, err.rejectsReasoning, adjustments < 3 {
                    includeReasoning = false
                    adjustments += 1
                    continue
                }
                // An unclear 400 with an image: try once with no image, but do not remember it.
                if includeImage, err.isGenericBadRequest, adjustments < 3 {
                    includeImage = false
                    adjustments += 1
                    continue
                }
                if err.isTransient, retries < Self.retryDelays.count, !emitted.emitted {
                    try await Task.sleep(for: .seconds(Self.retryDelays[retries]))
                    retries += 1
                    continue
                }
                throw err.asPlannerError
            } catch {
                if FailoverRunner.isCancellation(error) { throw error }
                // A dropped connection before the first token is safe to retry.
                if !emitted.emitted, retries < Self.retryDelays.count, error is URLError {
                    try await Task.sleep(for: .seconds(Self.retryDelays[retries]))
                    retries += 1
                    continue
                }
                throw error
            }
        }
    }

    func warm(system: String) async {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: "https://openrouter.ai/api/v1/key") else { return }
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.networkServiceType = .responsiveData
        req.setValue("Bearer \(trimmed)", forHTTPHeaderField: "Authorization")
        guard let (data, resp) = try? await PlannerHTTP.session.data(for: req),
              let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let info = root["data"] as? [String: Any] else { return }
        if let remaining = info["limit_remaining"] as? Double, remaining.isFinite, remaining >= 0 {
            OpenRouterSpendTracker.shared.setCredit(remaining)
        }
    }

    private func streamOnce(
        turn: PlannerTurn,
        includeImage: Bool,
        includeReasoning: Bool,
        emitted: FailoverEmissionFlag,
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
            "provider": ["sort": "latency", "data_collection": "deny"],
            "usage": ["include": true],
            "messages": [
                ["role": "system", "content": turn.system],
                ["role": "user", "content": userContent]
            ]
        ]
        if includeReasoning {
            body["reasoning"] = ["effort": turn.thinking ? "low" : "minimal", "exclude": true]
        }
        if !turn.thinking { body["temperature"] = 0.15 }

        var req = URLRequest(url: URL(string: "https://openrouter.ai/api/v1/chat/completions")!)
        req.httpMethod = "POST"
        req.networkServiceType = .responsiveData
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("https://github.com/tamtom/phonedive", forHTTPHeaderField: "HTTP-Referer")
        req.setValue("PhoneDive", forHTTPHeaderField: "X-Title")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let stepStart = ProcessInfo.processInfo.systemUptime
        let (bytes, resp) = try await PlannerHTTP.hedgedBytes(
            for: req,
            hedgeAfter: turn.thinking ? nil : .milliseconds(2200)
        )
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(code) else {
            let detail = await readErrorDetail(from: bytes)
            throw OpenRouterHTTPError(code: code, detail: detail)
        }
        defer { OpenRouterSpendTracker.shared.recordStep(seconds: ProcessInfo.processInfo.systemUptime - stepStart) }
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard line.hasPrefix("data:") else { continue }
            let payload = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" { break }
            guard let data = payload.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            if let cost = (obj["usage"] as? [String: Any])?["cost"] as? Double {
                OpenRouterSpendTracker.shared.add(cost)
            }
            // A stream can fail after the 200 status. OpenRouter then sends an error object.
            if let err = obj["error"] as? [String: Any] {
                let msg = err["message"] as? String ?? L10n.t("planner.openrouter_error")
                let errCode = err["code"] as? Int ?? 0
                if !emitted.emitted, errCode != 0 { throw OpenRouterHTTPError(code: errCode, detail: msg) }
                throw PlannerError(msg)
            }
            guard let choices = obj["choices"] as? [[String: Any]],
                  let delta = choices.first?["delta"] as? [String: Any],
                  let text = delta["content"] as? String, !text.isEmpty else { continue }
            emitted.mark()
            await onText(text)
        }
    }
}

// MARK: - 6. Failover Planner (primary + ordered backups)

/// Runs a turn on the primary planner. If the primary fails before it emits any text, the same turn runs on the next backup.
/// It never runs a backup after the primary emitted text, because that would repeat the output.
struct FailoverPlanner: Planner {
    /// The primary planner first, then the backups in order.
    let candidates: [any Planner]
    /// Called on a failover with the failed name, the next name, and the error text.
    let onFailover: @Sendable (_ failed: String, _ next: String, _ reason: String) -> Void
    private let sticky = FailoverStartIndex()

    init(
        primary: any Planner,
        fallbacks: [any Planner],
        onFailover: @escaping @Sendable (_ failed: String, _ next: String, _ reason: String) -> Void = { _, _, _ in }
    ) {
        self.candidates = [primary] + fallbacks
        self.onFailover = onFailover
    }

    var name: String { candidates.map(\.name).joined(separator: " → ") }

    func stream(turn: PlannerTurn, onText: @escaping @MainActor @Sendable (String) async -> Void) async throws {
        let order = FailoverRunner.order(count: candidates.count, start: sticky.current)
        let list = candidates
        let notify = onFailover
        let used = try await FailoverRunner.run(
            order: order,
            attempt: { index, flag in
                try await list[index].stream(turn: turn) { chunk in
                    if !chunk.isEmpty { flag.mark() }
                    await onText(chunk)
                }
            },
            onFailover: { failed, next, error in
                notify(list[failed].name, list[next].name, error.localizedDescription)
            }
        )
        sticky.set(used)
    }

    func warm(system: String) async {
        if let first = candidates.first { await first.warm(system: system) }
    }

    func end(taskID: String) async {
        for planner in candidates { await planner.end(taskID: taskID) }
    }
}
