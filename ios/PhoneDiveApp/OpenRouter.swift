import Foundation

/// One OpenRouter model from the live catalog or from the offline presets.
public struct OpenRouterModelInfo: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    /// USD for one million prompt tokens. `nil` means unknown. `0` means free.
    public let pricingPromptPerMillion: Double?
    public let contextLength: Int
    public let supportsVision: Bool

    public init(id: String, name: String, pricingPromptPerMillion: Double? = nil, contextLength: Int = 0, supportsVision: Bool = true) {
        self.id = id
        self.name = name
        self.pricingPromptPerMillion = pricingPromptPerMillion
        self.contextLength = contextLength
        self.supportsVision = supportsVision
    }

    public var isFree: Bool { (pricingPromptPerMillion ?? 1) <= 0 }
}

/// Three simple speed-vs-accuracy presets for OpenRouter (matching Mobile Dive's 3-stop selector).
public enum OpenRouterPreset: String, CaseIterable, Identifiable, Sendable {
    case fastest
    case balanced
    case careful

    public var id: String { rawValue }

    public var modelID: String {
        switch self {
        case .fastest: "deepseek/deepseek-v4.1-flash-1214"
        case .balanced: "google/gemini-2.5-flash"
        case .careful: "anthropic/claude-sonnet-4"
        }
    }

    public var backupModelID: String {
        switch self {
        case .fastest: "google/gemini-2.5-flash"
        case .balanced: "openai/gpt-4o-mini"
        case .careful: "google/gemini-2.5-flash"
        }
    }

    public static func matching(modelID: String) -> OpenRouterPreset? {
        allCases.first { $0.modelID == modelID }
    }
}

/// The offline presets and the pure helpers for the OpenRouter model catalog.
/// The network call lives in `Planners.swift`, so this file stays testable with `swift test`.
public enum OpenRouterCatalog {
    public static let defaultModel = "deepseek/deepseek-v4.1-flash-1214"

    /// Fast vision models that work with no network. The prices are unknown until the live refresh.
    public static let presets: [OpenRouterModelInfo] = [
        OpenRouterModelInfo(id: defaultModel, name: "DeepSeek V4.1 Flash"),
        OpenRouterModelInfo(id: "google/gemini-2.5-flash", name: "Gemini 2.5 Flash"),
        OpenRouterModelInfo(id: "openai/gpt-4o-mini", name: "GPT-4o mini"),
        OpenRouterModelInfo(id: "anthropic/claude-sonnet-4", name: "Claude Sonnet 4"),
        OpenRouterModelInfo(id: "qwen/qwen2.5-vl-72b-instruct", name: "Qwen2.5 VL 72B"),
        OpenRouterModelInfo(id: "meta-llama/llama-4-maverick", name: "Llama 4 Maverick")
    ]

    public static let presetIDs: [String] = presets.map(\.id)

    public static func isPreset(_ id: String) -> Bool { presetIDs.contains(id) }

    /// A concise price such as `$0.03/M`. A free model gives `freeText`. An unknown price gives `nil`.
    public static func priceText(_ perMillion: Double?, freeText: String = "Free") -> String? {
        guard let price = perMillion else { return nil }
        if price <= 0 { return freeText }
        if price < 0.01 { return String(format: "$%.3f/M", price) }
        if price < 10 { return String(format: "$%.2f/M", price) }
        return String(format: "$%.0f/M", price)
    }

    /// Reads the JSON of `GET /api/v1/models`. A bad entry is skipped. The result lists the presets first.
    public static func parseModels(_ data: Data) -> [OpenRouterModelInfo] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = root["data"] as? [[String: Any]] else { return [] }
        var live: [OpenRouterModelInfo] = []
        for item in items {
            guard let id = item["id"] as? String, !id.isEmpty else { continue }
            let name = (item["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? id
            let arch = item["architecture"] as? [String: Any]
            let inputs = (arch?["input_modalities"] as? [String]) ?? []
            let vision = inputs.contains("image")
            var price: Double?
            if let pricing = item["pricing"] as? [String: Any] {
                if let text = pricing["prompt"] as? String, let perToken = Double(text) {
                    price = perToken * 1_000_000
                } else if let number = pricing["prompt"] as? Double {
                    price = number * 1_000_000
                }
            }
            if let value = price, value < 0 { price = nil }
            let context = (item["context_length"] as? Int) ?? Int((item["context_length"] as? Double) ?? 0)
            live.append(OpenRouterModelInfo(
                id: id, name: name, pricingPromptPerMillion: price,
                contextLength: context, supportsVision: vision
            ))
        }
        return sorted(live)
    }

    /// Puts the presets first in preset order. Live data replaces the preset details. The rest sort by name.
    public static func sorted(_ live: [OpenRouterModelInfo]) -> [OpenRouterModelInfo] {
        let liveByID = Dictionary(live.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let head: [OpenRouterModelInfo] = presets.map { preset in
            guard let hit = liveByID[preset.id] else { return preset }
            // Keep the curated name when the live name is long.
            return OpenRouterModelInfo(
                id: hit.id, name: preset.name, pricingPromptPerMillion: hit.pricingPromptPerMillion,
                contextLength: hit.contextLength, supportsVision: hit.supportsVision || preset.supportsVision
            )
        }
        let tail = live
            .filter { !isPreset($0.id) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return head + tail
    }

    /// Filters by a search text. The text matches the model id and the model name.
    public static func filter(_ models: [OpenRouterModelInfo], query: String, visionOnly: Bool) -> [OpenRouterModelInfo] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return models.filter { model in
            if visionOnly && !model.supportsVision { return false }
            if needle.isEmpty { return true }
            return model.id.lowercased().contains(needle) || model.name.lowercased().contains(needle)
        }
    }

    /// The text for a model id. It shows the catalog name when the id is known.
    public static func displayName(for id: String, in models: [OpenRouterModelInfo]) -> String {
        if let hit = models.first(where: { $0.id == id }) { return hit.name }
        if let hit = presets.first(where: { $0.id == id }) { return hit.name }
        return id
    }
}

/// Pure evaluation helper for the synthetic off-center keypad OpenRouter model probe.
/// Kept in `OpenRouter.swift` (no UIKit) so `PhoneDiveLogicTests` can unit-test every verdict.
public enum OpenRouterProbeEvaluator {
    public enum Verdict: Equatable, Sendable {
        case hit
        case wrongScalePixels
        case missed(String)
    }

    /// Normalized rect (`0...1`) of key `(column, row)` on the 3×4 keypad.
    /// Key `"6"` sits at `(column: 2, row: 1)` -> `x: 0.68...0.92, y: 0.52...0.62` (off-center so
    /// 0–1000 grid coordinates and raw pixel coordinates land in distinct regions).
    public static func spot(column: Int, row: Int) -> CGRect {
        CGRect(
            x: 0.08 + 0.30 * Double(column),
            y: 0.40 + 0.12 * Double(row),
            width: 0.24,
            height: 0.10
        )
    }

    public static let targetColumn = 2
    public static let targetRow = 1

    public static func evaluate(replyText: String, imageWidth: Int, imageHeight: Int) -> Verdict {
        let target = spot(column: targetColumn, row: targetRow)
        let lines = replyText.split(whereSeparator: \.isNewline).map {
            String($0).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "`")))
        }
        for line in lines where !line.isEmpty {
            guard let cmd = Grammar.parse(line), cmd.verb == "tap", cmd.nums.count >= 2 else { continue }
            let rawX = Double(cmd.nums[0])
            let rawY = Double(cmd.nums[1])
            let gridPt = CGPoint(x: rawX / 1000.0, y: rawY / 1000.0)
            if target.contains(gridPt) {
                return .hit
            }
            if imageWidth > 0 && imageHeight > 0 {
                let pixelPt = CGPoint(x: rawX / Double(imageWidth), y: rawY / Double(imageHeight))
                if target.contains(pixelPt) {
                    return .wrongScalePixels
                }
            }
            return .missed(line)
        }
        let preview = replyText.trimmingCharacters(in: .whitespacesAndNewlines)
        return .missed(preview.isEmpty ? "(empty reply)" : String(preview.prefix(80)))
    }
}
