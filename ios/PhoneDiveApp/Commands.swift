import Foundation

/// Streaming line command grammar for PhoneDive (1:1 parity with Android `Commands.kt` + iOS `appstore`, `shortcut`, `spotlight`).
struct Cmd: Equatable, Sendable {
    let verb: String
    let ref: Int?
    let ref2: Int?
    let nums: [Int]
    let text: String?
    let word: String?
    let extra: String?
    let raw: String

    init(
        verb: String,
        ref: Int? = nil,
        ref2: Int? = nil,
        nums: [Int] = [],
        text: String? = nil,
        word: String? = nil,
        extra: String? = nil,
        raw: String
    ) {
        self.verb = verb
        self.ref = ref
        self.ref2 = ref2
        self.nums = nums
        self.text = text
        self.word = word
        self.extra = extra
        self.raw = raw
    }

    var mutating: Bool { Self.mutatingVerbs.contains(verb) }
    var screenChanging: Bool { Self.screenChangingVerbs.contains(verb) }

    static let mutatingVerbs: Set<String> = [
        "tap", "long", "double", "drag", "swipe", "scroll", "scroll_until",
        "type", "replace", "type_enter", "search", "appsearch", "key", "enter", "hide_keyboard",
        "back", "home", "recents", "spotlight", "notifications", "quicksettings",
        "open", "settings", "maps", "navigate", "yt", "appstore", "playstore",
        "websearch", "whatsapp", "sms", "mail", "call", "shortcut", "timer", "alarm", "url", "set_clip"
    ]

    static let screenChangingVerbs: Set<String> = [
        "tap", "long", "double", "drag", "scroll_until", "type_enter", "search", "appsearch",
        "enter", "hide_keyboard", "back", "home", "recents", "spotlight",
        "notifications", "quicksettings", "open", "settings", "maps", "navigate", "yt",
        "appstore", "playstore", "websearch", "whatsapp", "sms", "mail", "call", "shortcut", "timer", "alarm", "url"
    ]
}

enum Grammar {
    private static let aliases: [String: String] = [
        "click": "tap", "press": "tap", "touch": "tap", "select": "tap",
        "longpress": "long", "long_press": "long", "hold": "long",
        "doubletap": "double", "double_tap": "double",
        "fling": "swipe", "write": "type", "input": "type",
        "submit_text": "type_enter", "type_submit": "type_enter",
        "clear_type": "replace", "rewrite": "replace",
        "scrolluntil": "scroll_until", "find": "scroll_until",
        "waitfor": "wait_for",
        "hidekeyboard": "hide_keyboard", "dismiss_keyboard": "hide_keyboard",
        "launch": "open", "go_back": "back", "goback": "back",
        "finish": "done", "say": "answer", "reply": "answer",
        "screenshot": "look", "sleep": "wait",
        "submit": "enter", "youtube": "yt", "google": "websearch",
        "playstore": "appstore", "clipboard": "read_clip", "notifs": "read_notifs",
        "copy_text": "set_clip", "email": "mail", "dial": "call",
        "apps": "list_apps", "status": "device_info",
        "noop": "ignore", "run_shortcut": "shortcut"
    ]

    private static let bareVerbs: Set<String> = [
        "enter", "back", "home", "recents", "spotlight", "notifications", "quicksettings",
        "hide_keyboard", "clear", "look", "ignore", "read_notifs", "read_clip", "device_info"
    ]

    private static let stringVerbs: Set<String> = [
        "url", "settings", "maps", "navigate", "yt", "appstore", "websearch",
        "shortcut", "ask", "confirm", "done", "note", "key", "search", "set_clip", "call"
    ]

    private static let bulletRx = try! NSRegularExpression(pattern: #"^(?:[-*•]+|\d+[.)])\s+"#)
    private static let callRx = try! NSRegularExpression(pattern: #"^([a-zA-Z_]+)\((.*)\)$"#)

    struct Token {
        let text: String
        let quoted: Bool
    }

    static func parse(_ input: String) -> Cmd? {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "`")).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, !s.hasPrefix("```") else { return nil }
        s = bulletRx.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "")
        s = s.replacingOccurrences(of: "“", with: "\"")
            .replacingOccurrences(of: "”", with: "\"")
            .replacingOccurrences(of: "«", with: "\"")
            .replacingOccurrences(of: "»", with: "\"")

        if let m = callRx.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
           let r1 = Range(m.range(at: 1), in: s),
           let r2 = Range(m.range(at: 2), in: s) {
            s = "\(s[r1]) \(s[r2].replacingOccurrences(of: ",", with: " "))"
        }

        let tokens = tokenize(s)
        guard let first = tokens.first else { return nil }
        var verb = first.text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ":"))
        verb = aliases[verb] ?? verb
        var rest = Array(tokens.dropFirst())

        if (verb == "tap" || verb == "go") && rest.count == 1 && !rest[0].quoted && bareVerbs.contains(rest[0].text.lowercased()) {
            verb = rest[0].text.lowercased()
            rest = []
        }

        let refs = rest.compactMap { t -> Int? in
            guard !t.quoted, t.text.hasPrefix("#"), t.text.count <= 5 else { return nil }
            return Int(t.text.dropFirst())
        }
        let ref = refs.first
        let ref2 = refs.count > 1 ? refs[1] : nil
        let nums = rest.compactMap { t -> Int? in
            guard !t.quoted, !t.text.hasPrefix("#"), t.text.count <= 6 else { return nil }
            return Int(t.text)
        }
        let quotes = rest.filter(\.quoted).map(\.text)
        let quoted = quotes.first
        let words = rest.filter { !$0.quoted && !$0.text.hasPrefix("#") && Int($0.text) == nil }

        switch verb {
        case "tap", "long", "point", "box":
            if let ref { return Cmd(verb: verb, ref: ref, text: quoted, raw: s) }
            if nums.count >= 2 { return Cmd(verb: verb, nums: Array(nums.prefix(2)), text: quoted, raw: s) }
            if let quoted, !quoted.isEmpty { return Cmd(verb: verb, text: quoted, raw: s) }
            let labelFallback = words.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            return labelFallback.isEmpty ? nil : Cmd(verb: verb, text: labelFallback, raw: s)
        case "double":
            if let ref { return Cmd(verb: verb, ref: ref, raw: s) }
            if nums.count >= 2 { return Cmd(verb: verb, nums: Array(nums.prefix(2)), raw: s) }
            if let quoted, !quoted.isEmpty { return Cmd(verb: verb, text: quoted, raw: s) }
            return nil
        case "drag", "arrow":
            if let ref, let ref2 { return Cmd(verb: verb, ref: ref, ref2: ref2, text: quoted, raw: s) }
            if nums.count >= 4 { return Cmd(verb: verb, nums: Array(nums.prefix(4)), text: quoted, raw: s) }
            return nil
        case "swipe":
            return nums.count >= 4 ? Cmd(verb: verb, nums: Array(nums.prefix(5)), raw: s) : nil
        case "scroll":
            let dir = words.first?.text.lowercased() ?? "down"
            return ["down", "up", "left", "right"].contains(dir) ? Cmd(verb: verb, ref: ref, word: dir, raw: s) : nil
        case "scroll_until":
            let dirWord = words.first(where: { ["down", "up", "left", "right"].contains($0.text.lowercased()) })?.text.lowercased() ?? "down"
            let target = quoted ?? words.filter { !["down", "up", "left", "right"].contains($0.text.lowercased()) }.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            return target.isEmpty ? nil : Cmd(verb: verb, text: target, word: dirWord, raw: s)
        case "wait_for":
            let target = quoted ?? words.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            return target.isEmpty ? nil : Cmd(verb: verb, nums: nums.first.map { [$0] } ?? [6000], text: target, raw: s)
        case "type", "replace", "type_enter":
            let txt = quoted ?? rest.filter { !$0.text.hasPrefix("#") && $0.text != "->" && $0.text.lowercased() != "into" }.map(\.text).joined(separator: " ")
            let targetField = quotes.count > 1 ? quotes[1] : nil
            return txt.isEmpty ? nil : Cmd(verb: verb, ref: ref, text: txt, word: targetField, raw: s)
        case "open", "appsearch":
            let appName = quoted ?? words.filter { $0.text != "->" }.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            let second = quotes.count > 1 ? quotes[1] : nil
            if verb == "appsearch" && (second == nil || second!.isEmpty) { return nil }
            return appName.isEmpty ? nil : Cmd(verb: verb, text: appName, word: second, raw: s)
        case "whatsapp", "sms":
            let target = quoted ?? words.first?.text ?? ""
            let body = quotes.count > 1 ? quotes[1] : nil
            return target.isEmpty ? nil : Cmd(verb: verb, text: target, word: body, raw: s)
        case "mail":
            let to = quoted ?? words.first?.text ?? ""
            let subject = quotes.count > 1 ? quotes[1] : nil
            let body = quotes.count > 2 ? quotes[2] : nil
            return (to.isEmpty && subject == nil && body == nil) ? nil : Cmd(verb: verb, text: to, word: subject, extra: body, raw: s)
        case "list_apps":
            let q = quoted ?? words.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            return Cmd(verb: verb, text: q, raw: s)
        case "answer":
            let txt = quoted ?? rest.filter { !$0.text.hasPrefix("#") }.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            return txt.isEmpty ? nil : Cmd(verb: verb, ref: ref, text: txt, raw: s)
        case "timer":
            return nums.first.map { Cmd(verb: verb, nums: [$0], text: quoted, raw: s) }
        case "alarm":
            return nums.count >= 2 ? Cmd(verb: verb, nums: Array(nums.prefix(2)), text: quoted, raw: s) : nil
        case "wait":
            return Cmd(verb: verb, nums: [nums.first ?? 500], raw: s)
        case let v where bareVerbs.contains(v):
            return Cmd(verb: v, raw: s)
        case let v where stringVerbs.contains(v):
            let txt = quoted ?? rest.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            if txt.isEmpty && v != "done" { return nil }
            return Cmd(verb: v, text: txt, raw: s)
        default:
            return nil
        }
    }

    static func tokenize(_ s: String) -> [Token] {
        var out: [Token] = []
        let chars = Array(s)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c.isWhitespace {
                i += 1
            } else if c == "\"" {
                var sb = ""
                i += 1
                while i < chars.count && chars[i] != "\"" {
                    if chars[i] == "\\" && i + 1 < chars.count {
                        i += 1
                        switch chars[i] {
                        case "n": sb.append("\n")
                        case "t": sb.append("\t")
                        default: sb.append(chars[i])
                        }
                    } else {
                        sb.append(chars[i])
                    }
                    i += 1
                }
                if i < chars.count { i += 1 }
                out.append(Token(text: sb, quoted: true))
            } else {
                let start = i
                while i < chars.count && !chars[i].isWhitespace && chars[i] != "\"" { i += 1 }
                out.append(Token(text: String(chars[start..<i]), quoted: false))
            }
        }
        return out
    }
}

@MainActor
final class LineSplitter {
    private var buffer = ""

    func feed(_ chunk: String) -> [String] {
        buffer.append(chunk)
        var out: [String] = []
        while let idx = buffer.firstIndex(of: "\n") {
            let line = String(buffer[..<idx]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !line.isEmpty { out.append(line) }
            buffer.removeSubrange(...idx)
        }
        return out
    }

    func flush() -> [String] {
        let trimmed = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        buffer = ""
        return trimmed.isEmpty ? [] : [trimmed]
    }
}
