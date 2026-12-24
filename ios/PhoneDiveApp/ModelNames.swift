import Foundation

/// Readable names for model IDs, for example "gemini-4-live" → "Gemini 4 Live".
public enum ModelNames {
    public static func display(_ id: String, provider: String) -> String {
        let last = id.split(separator: "/").last.map(String.init) ?? ""
        let words = last.split(whereSeparator: { $0 == "-" || $0 == "_" }).map { word -> String in
            switch word.lowercased() {
            case "gpt": "GPT"
            case "deepseek": "DeepSeek"
            default: word.prefix(1).uppercased() + word.dropFirst()
            }
        }.joined(separator: " ")
        return provider == "claude" && !words.hasPrefix("Claude") ? "Claude \(words)" : words
    }
}
