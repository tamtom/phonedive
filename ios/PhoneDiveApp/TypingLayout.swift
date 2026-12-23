import Foundation

/// iOS interprets physical HID key usages using the active hardware keyboard layout.
/// Ships 115 iOS 27.2-verified CLDR layouts (including 5 Arabic layouts) so PhoneDive
/// can type international text natively over HID without touching the clipboard.
public struct TypingLayout: Decodable, Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let keys: [String: [UInt16]]

    public static let preference = "keyboard_layout_id"
    public static let defaultID = "en-t-k0-osx"
    public static let screen = Self(id: "screen", name: "On-screen keyboard", keys: [:])

    private static func resourceURL() -> URL? {
        #if SWIFT_PACKAGE
        if let url = Bundle.module.url(forResource: "KeyboardLayouts", withExtension: "json") {
            return url
        }
        #endif
        return Bundle.main.url(forResource: "KeyboardLayouts", withExtension: "json")
    }

    public static let layouts: [Self] = {
        guard let file = resourceURL(),
              let data = try? Data(contentsOf: file),
              let maps = try? JSONDecoder().decode([Self].self, from: data) else { return [] }
        return maps.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }()

    public static func selected(_ id: String) -> Self {
        if id == screen.id { return screen }
        if let found = layouts.first(where: { $0.id == id }) { return found }
        return layouts.first(where: { $0.id == defaultID }) ?? screen
    }

    public static var current: Self {
        selected(UserDefaults.standard.string(forKey: preference) ?? defaultID)
    }

    /// Normalizes smart punctuation models frequently emit (`’`, `“`, `—`, `…`, NBSP)
    /// into plain keyboard equivalents before layout stroke lookup.
    public static func plain(_ text: String) -> String {
        var result = text
        for (fancy, simple) in [
            ("\u{2018}", "'"),
            ("\u{2019}", "'"),
            ("\u{201C}", "\""),
            ("\u{201D}", "\""),
            ("\u{2013}", "-"),
            ("\u{2014}", "-"),
            ("\u{2026}", "..."),
            ("\u{00A0}", " "),
            ("\r\n", "\n"),
            ("\r", "\n"),
        ] {
            result = result.replacingOccurrences(of: fancy, with: simple)
        }
        return result
    }

    /// Converts every scalar in `text` to 16-bit HID layout words (`usage | shift<<8 | option<<9`).
    /// Returns `nil` if any scalar cannot be typed on this layout (never partially drops characters).
    public func strokes(for text: String, allowControlKeys: Bool = true) -> [UInt16]? {
        guard id != Self.screen.id else { return nil }
        var result: [UInt16] = []
        result.reserveCapacity(text.unicodeScalars.count)
        for scalar in text.precomposedStringWithCanonicalMapping.unicodeScalars {
            if allowControlKeys {
                if scalar == "\n" {
                    result.append(0x0028)
                    continue
                }
                if scalar == "\t" {
                    result.append(0x002B)
                    continue
                }
            }
            guard let sequence = keys[String(scalar)], !sequence.isEmpty else { return nil }
            result.append(contentsOf: sequence)
        }
        return result.isEmpty ? nil : result
    }

    /// Splits `text` into bounded HID stroke chunks without breaking grapheme clusters or dead-key sequences.
    public func chunkedStrokes(for text: String, maxChunkStrokes: Int = 128, allowControlKeys: Bool = true) -> [[UInt16]]? {
        guard id != Self.screen.id, maxChunkStrokes >= 4 else { return nil }
        let normalized = text.precomposedStringWithCanonicalMapping
        var chunks: [[UInt16]] = []
        var current: [UInt16] = []
        for ch in normalized {
            guard let charStrokes = strokes(for: String(ch), allowControlKeys: allowControlKeys) else {
                return nil
            }
            if !current.isEmpty && current.count + charStrokes.count > maxChunkStrokes {
                chunks.append(current)
                current = []
            }
            current.append(contentsOf: charStrokes)
        }
        if !current.isEmpty {
            chunks.append(current)
        }
        return chunks.isEmpty ? nil : chunks
    }

    /// Short prompt hint describing how text typing behaves for the active layout.
    public var instructions: String {
        if id == Self.screen.id {
            return "To type, tap the keys and suggestions of the keyboard on screen. If none shows, ask the owner to open it."
        }
        return (id == Self.defaultID ? "" : "Text is typed on a \(name) keyboard. ")
            + "If text can't be typed, tap its keys on the keyboard on screen."
    }

    /// Explains which exact characters cannot be typed on this layout.
    public func refusal(_ text: String) -> String {
        let missing = text.precomposedStringWithCanonicalMapping.filter {
            $0 != "\n" && $0 != "\t" && strokes(for: String($0)) == nil
        }
        guard !missing.isEmpty else { return "This text can't be typed." }
        var unique: [String] = []
        for ch in missing {
            let s = String(ch)
            if !unique.contains(s) {
                unique.append(s)
                if unique.count == 6 { break }
            }
        }
        let letters = unique.joined(separator: " ")
        return "Nothing was typed. The \(name) keyboard doesn't have \(letters). Use plain letters if that is just as good, or tap the keys on screen."
    }
}
