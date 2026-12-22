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
    var isDrawing: Bool { Self.drawingVerbs.contains(verb) }

    static let drawingVerbs: Set<String> = ["stroke", "circle"]

    static let mutatingVerbs: Set<String> = [
        "tap", "long", "double", "drag", "swipe", "stroke", "circle", "scroll", "scroll_until", "pinch",
        "type", "replace", "type_enter", "search", "appsearch", "key", "enter", "hide_keyboard",
        "back", "home", "recents", "spotlight", "notifications", "quicksettings",
        "open", "settings", "maps", "navigate", "yt", "appstore", "playstore",
        "websearch", "whatsapp", "sms", "mail", "call", "shortcut", "timer", "alarm", "url", "set_clip"
    ]

    static let screenChangingVerbs: Set<String> = [
        "tap", "long", "double", "drag", "pinch", "scroll", "swipe", "scroll_until", "type_enter", "search", "appsearch",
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
        "fling": "swipe", "zoom": "pinch", "write": "type", "input": "type",
        "draw": "stroke", "sketch": "stroke", "trace": "stroke", "path": "stroke",
        "draw_stroke": "stroke", "draw_path": "stroke", "polyline": "stroke", "curve": "stroke",
        "oval": "circle", "ellipse": "circle",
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

    private static let proseConnectors: Set<String> = [
        "and", "then", "please", "because", "after", "before", "while", "when", "that", "which",
        "with", "into", "onto", "should", "would", "could", "the", "this", "these", "those",
        "to", "for", "from", "say", "send", "click", "tap", "open", "type", "write", "delete",
        "scroll", "search", "message", "msg", "call", "button", "icon"
    ]

    private static func hasProseConnector(_ tokens: [Token]) -> Bool {
        for t in tokens {
            let lower = t.text.lowercased()
            if proseConnectors.contains(lower) { return true }
            if t.text.contains(",") || t.text.contains(";") || t.text.contains("?") || t.text.contains("!") {
                return true
            }
        }
        return false
    }

    private static func cleanUnquotedPhrase(_ tokens: [Token], maxWords: Int) -> String? {
        guard !tokens.isEmpty, tokens.count <= maxWords, !hasProseConnector(tokens) else { return nil }
        let joined = tokens.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return joined.isEmpty ? nil : joined
    }

    private static func parseCoordNums(_ tokens: [Token]) -> [Int]? {
        guard !tokens.isEmpty else { return nil }
        var out: [Int] = []
        out.reserveCapacity(tokens.count * 2)
        for t in tokens {
            guard !t.quoted else { return nil }
            let parts = t.text.split(separator: ",", omittingEmptySubsequences: true)
            guard !parts.isEmpty else { return nil }
            for p in parts {
                guard p.count <= 6, let n = Int(p) else { return nil }
                out.append(n)
            }
        }
        return out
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

        if ["tap", "long", "double", "drag", "swipe"].contains(verb),
           nums.prefix(verb == "drag" || verb == "swipe" ? 4 : 2).contains(where: { !(0...1000).contains($0) }) { return nil }
        switch verb {
        case "tap", "long", "point", "box":
            if let ref {
                guard words.isEmpty && nums.isEmpty else { return nil }
                return Cmd(verb: verb, ref: ref, text: quoted, raw: s)
            }
            if nums.count >= 2 {
                guard words.isEmpty && nums.count == 2 else { return nil }
                return Cmd(verb: verb, nums: Array(nums.prefix(2)), text: quoted, raw: s)
            }
            if let quoted, !quoted.isEmpty {
                guard words.isEmpty && nums.isEmpty else { return nil }
                return Cmd(verb: verb, text: quoted, raw: s)
            }
            guard nums.isEmpty, let label = cleanUnquotedPhrase(words, maxWords: 2) else { return nil }
            return Cmd(verb: verb, text: label, raw: s)
        case "double":
            if let ref {
                guard words.isEmpty && nums.isEmpty && quotes.isEmpty else { return nil }
                return Cmd(verb: verb, ref: ref, raw: s)
            }
            if nums.count >= 2 {
                guard words.isEmpty && nums.count == 2 && quotes.isEmpty else { return nil }
                return Cmd(verb: verb, nums: Array(nums.prefix(2)), raw: s)
            }
            if let quoted, !quoted.isEmpty {
                guard words.isEmpty && nums.isEmpty else { return nil }
                return Cmd(verb: verb, text: quoted, raw: s)
            }
            guard nums.isEmpty, let label = cleanUnquotedPhrase(words, maxWords: 2) else { return nil }
            return Cmd(verb: verb, text: label, raw: s)
        case "drag", "arrow":
            if let ref, let ref2 {
                guard words.isEmpty && nums.isEmpty else { return nil }
                return Cmd(verb: verb, ref: ref, ref2: ref2, text: quoted, raw: s)
            }
            if nums.count >= 4 {
                guard words.isEmpty && nums.count == 4 else { return nil }
                return Cmd(verb: verb, nums: Array(nums.prefix(4)), text: quoted, raw: s)
            }
            return nil
        case "swipe":
            guard words.isEmpty && quotes.isEmpty && (nums.count == 4 || nums.count == 5) else { return nil }
            return Cmd(verb: verb, nums: Array(nums.prefix(5)), raw: s)
        case "stroke":
            guard let coords = parseCoordNums(rest), coords.count >= 4, coords.count <= 256, coords.count % 2 == 0 else {
                return nil
            }
            return Cmd(verb: "stroke", nums: coords, raw: s)
        case "circle":
            guard let coords = parseCoordNums(rest), coords.count == 3 || coords.count == 4,
                  coords[2] > 0, (coords.count < 4 || coords[3] > 0) else {
                return nil
            }
            return Cmd(verb: "circle", nums: coords, raw: s)
        case "scroll":
            guard quotes.isEmpty && nums.isEmpty && words.count <= 1 else { return nil }
            let dir = words.first?.text.lowercased() ?? "down"
            return ["down", "up", "left", "right"].contains(dir) ? Cmd(verb: verb, ref: ref, word: dir, raw: s) : nil
        case "pinch":
            guard quotes.isEmpty && (nums.isEmpty || nums.count == 2) && words.count <= 1 else { return nil }
            let mode = words.first?.text.lowercased() ?? "out"
            return ["in", "out"].contains(mode) ? Cmd(verb: verb, nums: nums, word: mode, raw: s) : nil
        case "scroll_until":
            let dirs: Set<String> = ["down", "up", "left", "right"]
            let dirTokens = words.filter { dirs.contains($0.text.lowercased()) }
            let nonDirWords = words.filter { !dirs.contains($0.text.lowercased()) }
            guard dirTokens.count <= 1 && nums.isEmpty else { return nil }
            let dirWord = dirTokens.first?.text.lowercased() ?? "down"
            if let quoted, !quoted.isEmpty {
                guard nonDirWords.isEmpty else { return nil }
                return Cmd(verb: verb, text: quoted, word: dirWord, raw: s)
            }
            guard let target = cleanUnquotedPhrase(nonDirWords, maxWords: 3) else { return nil }
            return Cmd(verb: verb, text: target, word: dirWord, raw: s)
        case "wait_for":
            guard nums.count <= 1 else { return nil }
            if let quoted, !quoted.isEmpty {
                guard words.isEmpty else { return nil }
                return Cmd(verb: verb, nums: nums.first.map { [$0] } ?? [6000], text: quoted, raw: s)
            }
            guard let target = cleanUnquotedPhrase(words, maxWords: 3) else { return nil }
            return Cmd(verb: verb, nums: nums.first.map { [$0] } ?? [6000], text: target, raw: s)
        case "type", "replace", "type_enter":
            if let quoted {
                let extraWords = words.filter { $0.text != "->" }
                guard extraWords.isEmpty && nums.isEmpty else { return nil }
                if quotes.count == 1 && words.contains(where: { $0.text == "->" }) { return nil }
                let targetField = quotes.count > 1 ? quotes[1] : nil
                return quoted.isEmpty ? nil : Cmd(verb: verb, ref: ref, text: quoted, word: targetField, raw: s)
            }
            // Allow bare single-token shorthand only (never swallow prose sentences)
            let nonRef = rest.filter { !$0.text.hasPrefix("#") }
            guard nonRef.count == 1, !hasProseConnector(nonRef) else { return nil }
            return Cmd(verb: verb, ref: ref, text: nonRef[0].text, raw: s)
        case "open":
            if let quoted {
                let extraWords = words.filter { $0.text != "->" }
                guard extraWords.isEmpty && nums.isEmpty else { return nil }
                if quotes.count == 1 && words.contains(where: { $0.text == "->" }) { return nil }
                let second = quotes.count > 1 ? quotes[1] : nil
                return quoted.isEmpty ? nil : Cmd(verb: verb, text: quoted, word: second, raw: s)
            }
            guard nums.isEmpty && !words.contains(where: { $0.text == "->" }),
                  let appName = cleanUnquotedPhrase(words, maxWords: 3) else { return nil }
            return Cmd(verb: verb, text: appName, raw: s)
        case "appsearch":
            if quotes.count >= 2 {
                let extraWords = words.filter { $0.text != "->" }
                guard extraWords.isEmpty && nums.isEmpty && !quotes[0].isEmpty && !quotes[1].isEmpty else { return nil }
                return Cmd(verb: verb, text: quotes[0], word: quotes[1], raw: s)
            }
            guard quotes.isEmpty, let arrowIdx = words.firstIndex(where: { $0.text == "->" }) else { return nil }
            let lhs = Array(words[..<arrowIdx])
            let rhs = Array(words[(arrowIdx + 1)...])
            guard let appName = cleanUnquotedPhrase(lhs, maxWords: 3),
                  let query = cleanUnquotedPhrase(rhs, maxWords: 4) else { return nil }
            return Cmd(verb: verb, text: appName, word: query, raw: s)
        case "whatsapp", "sms":
            if let quoted {
                guard words.isEmpty && nums.isEmpty && !quoted.isEmpty else { return nil }
                let body = quotes.count > 1 ? quotes[1] : nil
                return Cmd(verb: verb, text: quoted, word: body, raw: s)
            }
            guard rest.count == 1 && !hasProseConnector(rest) else { return nil }
            return Cmd(verb: verb, text: rest[0].text, raw: s)
        case "mail":
            if !quotes.isEmpty {
                guard words.isEmpty && nums.isEmpty else { return nil }
                let to = quotes[0]
                let subject = quotes.count > 1 ? quotes[1] : nil
                let body = quotes.count > 2 ? quotes[2] : nil
                return (to.isEmpty && subject == nil && body == nil) ? nil : Cmd(verb: verb, text: to, word: subject, extra: body, raw: s)
            }
            guard rest.count == 1 && rest[0].text.contains("@") else { return nil }
            return Cmd(verb: verb, text: rest[0].text, raw: s)
        case "list_apps":
            if let quoted {
                guard words.isEmpty && nums.isEmpty else { return nil }
                return Cmd(verb: verb, text: quoted, raw: s)
            }
            if rest.isEmpty { return Cmd(verb: verb, text: "", raw: s) }
            guard nums.isEmpty, let q = cleanUnquotedPhrase(words, maxWords: 3) else { return nil }
            return Cmd(verb: verb, text: q, raw: s)
        case "answer":
            let txt = quoted ?? rest.filter { !$0.text.hasPrefix("#") }.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            return txt.isEmpty ? nil : Cmd(verb: verb, ref: ref, text: txt, raw: s)
        case "timer":
            guard words.isEmpty && nums.count == 1 else { return nil }
            return Cmd(verb: verb, nums: [nums[0]], text: quoted, raw: s)
        case "alarm":
            guard words.isEmpty && nums.count == 2 else { return nil }
            return Cmd(verb: verb, nums: Array(nums.prefix(2)), text: quoted, raw: s)
        case "wait":
            guard words.isEmpty && quotes.isEmpty && nums.count <= 1 else { return nil }
            return Cmd(verb: verb, nums: [nums.first ?? 500], raw: s)
        case let v where bareVerbs.contains(v):
            guard rest.isEmpty else { return nil }
            return Cmd(verb: v, raw: s)
        case "url", "settings", "key", "call":
            if let quoted {
                guard words.isEmpty && nums.isEmpty && !quoted.isEmpty else { return nil }
                return Cmd(verb: verb, text: quoted, raw: s)
            }
            guard rest.count == 1 && !hasProseConnector(rest) else { return nil }
            return Cmd(verb: verb, text: rest[0].text, raw: s)
        case let v where stringVerbs.contains(v):
            if let quoted {
                guard words.isEmpty && nums.isEmpty else { return nil }
                if quoted.isEmpty && v != "done" { return nil }
                return Cmd(verb: v, text: quoted, raw: s)
            }
            if v == "ask" || v == "confirm" || v == "done" || v == "note" {
                let txt = rest.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespaces)
                if txt.isEmpty && v != "done" { return nil }
                return Cmd(verb: v, text: txt, raw: s)
            }
            guard let txt = cleanUnquotedPhrase(rest, maxWords: 5) else { return nil }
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

// MARK: - 0-LLM Instant Voice Commands

/// A short spoken or typed command that PhoneDive runs at once, with no AI call.
/// The whole utterance must match. A longer task such as "open WhatsApp and wait for reply" never matches.
public enum QuickCommand: String, Equatable, Sendable, CaseIterable {
    case stop
    case wait
    case resume
    case quiet
    case talk
    case home
    case back
    case scrollDown = "scroll_down"
    case scrollUp = "scroll_up"
    case closeApp = "close_app"
    case status
}

public enum QuickCommandMatcher {
    /// The phrases for each command in English and in Arabic. `Words.norm` normalizes them when the table loads.
    static let phrases: [QuickCommand: [String]] = [
        .stop: [
            "stop", "stop it", "stop stop", "cancel", "cancel it", "never mind", "nevermind", "forget it", "abort",
            "وقف", "وقف وقف", "اوقف", "اوقفها", "الغي", "الغيها", "الغاء", "كنسل", "ستوب", "خلص", "خلاص", "بس"
        ],
        .wait: [
            "wait", "wait a second", "wait a moment", "hold on", "hang on", "pause", "one second", "one sec",
            "just a second", "just a sec", "give me a second",
            "استنى", "استني", "انتظر", "لحظه", "لحظة", "ثانيه", "ثانية", "دقيقه", "دقيقة"
        ],
        .resume: [
            "go on", "continue", "carry on", "resume", "keep going", "go ahead and continue",
            "كمل", "كملي", "كمل كمل", "يلا كمل", "استمر", "استمري"
        ],
        .quiet: [
            "be quiet", "quiet", "stop talking", "mute", "silence", "be silent", "voice off",
            "اسكت", "اسكتي", "صامت", "بدون صوت", "بلا صوت", "اكتم الصوت"
        ],
        .talk: [
            "talk to me", "speak", "speak to me", "unmute", "voice on", "start talking",
            "احكي", "احكي معي", "احكي معاي", "تحدث", "تكلم", "تكلم معي"
        ],
        .home: [
            "home", "go home", "home screen", "go to home", "go to the home screen",
            "الرئيسية", "الصفحة الرئيسية", "روح للرئيسية", "ارجع للرئيسية"
        ],
        .back: [
            "back", "go back", "رجوع", "ارجع", "للخلف", "ارجع للخلف"
        ],
        .scrollDown: [
            "scroll down", "page down", "انزل", "نزل", "انزل لتحت"
        ],
        .scrollUp: [
            "scroll up", "page up", "اطلع", "اصعد", "اطلع لفوق"
        ],
        .closeApp: [
            "close this app", "close it", "close the app", "close app", "quit app", "quit this app", "quit the app",
            "سكر التطبيق", "سكر هالتطبيق", "سكر هذا التطبيق", "اغلق التطبيق", "اقفل التطبيق", "سكره"
        ],
        .status: [
            "what are you doing", "what did you do", "what have you done", "status", "what is the status",
            "شو بتعمل", "شو عم تعمل", "شو عملت", "ماذا تفعل", "ماذا فعلت", "وين وصلت", "شو صار"
        ]
    ]

    /// Words that may stand next to a command without changing its meaning.
    private static let politeWords: Set<String> = ["please", "pls", "plz", "من فضلك", "لو سمحت", "ممكن"]

    private static let lookup: [String: QuickCommand] = {
        var table: [String: QuickCommand] = [:]
        for command in QuickCommand.allCases {
            for phrase in phrases[command] ?? [] {
                let key = Words.norm(phrase)
                if !key.isEmpty, table[key] == nil { table[key] = command }
            }
        }
        return table
    }()

    /// Every normalized phrase with its command. Tests use it to check that no phrase has two meanings.
    static var allNormalizedPhrases: [(phrase: String, command: QuickCommand)] {
        QuickCommand.allCases.flatMap { command in
            (phrases[command] ?? []).map { (Words.norm($0), command) }
        }
    }

    /// Returns the command when the whole utterance is exactly one command phrase. Otherwise `nil`.
    public static func match(_ raw: String) -> QuickCommand? {
        var text = Words.norm(raw)
        guard !text.isEmpty, text.count <= 40 else { return nil }
        if let hit = lookup[text] { return hit }
        // Remove one polite word at the start or at the end, then try again.
        for word in politeWords {
            let polite = Words.norm(word)
            if text.hasPrefix(polite + " ") {
                text = String(text.dropFirst(polite.count + 1))
                break
            }
            if text.hasSuffix(" " + polite) {
                text = String(text.dropLast(polite.count + 1))
                break
            }
        }
        return lookup[text]
    }
}

/// Decides what a new request does while a task runs: change this task (steer), or wait for its end (queue).
/// The words of the user win over the setting: "after that, ..." always waits, and "no, I mean ..." always steers.
struct BusyRequest: Equatable, Sendable {
    let queue: Bool
    /// The request without the "after that" words.
    let text: String

    /// The number of spoken words and the normalized text. "you're" is one word, but its normalized text has two.
    private static func phrase(_ p: String) -> (Int, String) { (p.split(separator: " ").count, Words.norm(p)) }
    private static let queueStarts = ["and then after that", "and after that", "after that", "after you finish", "when you finish", "once you finish", "when you are done", "when you're done", "once you're done", "once you are done", "when done", "and then", "then", "later", "وبعد ما تخلص", "بعد ما تخلص", "لما تخلص", "بس تخلص", "وبعد هيك", "بعد هيك", "بعد ذلك", "وبعدين", "بعدين", "وبعدها", "بعدها", "ثم"].map(phrase)
    private static let queueEnds = ["after you finish", "when you finish", "once you finish", "when you are done", "when you're done", "once you're done", "once you are done", "after that", "بعد ما تخلص", "لما تخلص", "بس تخلص"].map(phrase)
    private static let steerStarts = ["no", "actually", "wait", "sorry", "i mean", "i meant", "not that", "instead", "لا", "قصدي", "اقصد", "بدل", "مش"].map(Words.norm)

    static func route(_ raw: String, queueByDefault: Bool) -> BusyRequest {
        let words = raw.split(whereSeparator: \.isWhitespace).map(String.init)
        for (n, phrase) in queueStarts {
            guard words.count > n, Words.norm(words.prefix(n).joined(separator: " ")) == phrase else { continue }
            return BusyRequest(queue: true, text: words.dropFirst(n).joined(separator: " "))
        }
        for (n, phrase) in queueEnds {
            guard words.count > n, Words.norm(words.suffix(n).joined(separator: " ")) == phrase else { continue }
            return BusyRequest(queue: true, text: words.dropLast(n).joined(separator: " "))
        }
        let norm = Words.norm(raw)
        let steers = steerStarts.contains { norm == $0 || norm.hasPrefix($0 + " ") }
        return BusyRequest(queue: queueByDefault && !steers, text: raw)
    }
}

// MARK: - Smooth Canvas Finger Drawing Trajectory (Pure / Testable)

/// Pure, UIKit-free touch trajectory generator for multi-stroke finger drawing
/// on any iOS drawing app (Apple Notes Markup, Freeform, Excalidraw, Sketchbook, etc.).
public enum StrokeTrajectory {
    public struct Point: Equatable, Sendable {
        public let nx: Double
        public let ny: Double

        public init(nx: Double, ny: Double) {
            self.nx = nx
            self.ny = ny
        }
    }

    public struct Plan: Equatable, Sendable {
        public let points: [Point]
        public let stepDelayMs: Int

        public init(points: [Point], stepDelayMs: Int) {
            self.points = points
            self.stepDelayMs = stepDelayMs
        }
    }

    private struct Px {
        let x: Double
        let y: Double
    }

    private static let minXFrac = 0.015
    private static let maxXFrac = 0.985
    private static let minYFrac = 0.055 // stay clear of Dynamic Island / status bar
    private static let maxYFrac = 0.965 // stay clear of iOS Home indicator
    private static let maxPoints = 48

    private static func clampPx(_ x: Double, _ y: Double, w: Double, h: Double) -> Px {
        Px(
            x: min(max(x, w * minXFrac), w * maxXFrac),
            y: min(max(y, h * minYFrac), h * maxYFrac)
        )
    }

    /// Converts 0...1000 grid coordinate pairs into a smooth HID stroke plan with sharp-corner preservation.
    public static func buildPolyline(gridNums: [Int], width: Double, height: Double) -> Plan? {
        guard gridNums.count >= 4, gridNums.count % 2 == 0, width > 4, height > 4 else { return nil }
        var raw: [Px] = []
        raw.reserveCapacity(gridNums.count / 2)
        var i = 0
        while i + 1 < gridNums.count {
            let gx = Double(min(max(gridNums[i], 0), 1000)) / 1000.0
            let gy = Double(min(max(gridNums[i + 1], 0), 1000)) / 1000.0
            let p = clampPx(gx * width, gy * height, w: width, h: height)
            if let last = raw.last {
                if hypot(p.x - last.x, p.y - last.y) >= 1.5 { raw.append(p) }
            } else {
                raw.append(p)
            }
            i += 2
        }
        guard !raw.isEmpty else { return nil }
        if raw.count == 1 {
            let p0 = raw[0]
            let p1 = clampPx(p0.x + 2.0, p0.y, w: width, h: height)
            return makePlan(from: [p0, p1], width: width, height: height)
        }
        if raw.count == 2 {
            let seg = subdivideSegment(raw[0], raw[1], spacingPx: 16.0, minSteps: 4, maxSteps: 28)
            return makePlan(from: seg, width: width, height: height)
        }

        // Split into smooth sub-chains at sharp bends (>= ~81 deg, e.g. triangular cat ears).
        var chains: [[Px]] = []
        var start = 0
        for idx in 1..<(raw.count - 1) {
            if isSharpCorner(raw[idx - 1], raw[idx], raw[idx + 1]) {
                chains.append(Array(raw[start...idx]))
                start = idx
            }
        }
        chains.append(Array(raw[start...]))

        var dense: [Px] = []
        for chain in chains {
            let smoothed = smoothChain(chain, w: width, h: height)
            for pt in smoothed {
                if let last = dense.last {
                    if hypot(pt.x - last.x, pt.y - last.y) >= 1.0 { dense.append(pt) }
                } else {
                    dense.append(pt)
                }
            }
        }
        let sampled = resamplePreservingEnds(dense, spacingPx: 16.0, maxCount: maxPoints)
        return makePlan(from: sampled, width: width, height: height)
    }

    /// Builds a closed geometric circle (3-arg: `ry == nil`) or exact 0...1000 grid ellipse (4-arg: `ry != nil`).
    public static func buildCircle(
        cx: Int,
        cy: Int,
        rx: Int,
        ry: Int?,
        width: Double,
        height: Double
    ) -> Plan? {
        guard width > 4, height > 4, rx > 0, (ry ?? 1) > 0 else { return nil }
        let cpx = Double(min(max(cx, 10), 990)) / 1000.0 * width
        let cpy = Double(min(max(cy, 55), 960)) / 1000.0 * height
        let rxPx: Double
        let ryPx: Double
        if let ry {
            rxPx = Double(min(max(rx, 5), 480)) / 1000.0 * width
            ryPx = Double(min(max(ry, 5), 480)) / 1000.0 * height
        } else {
            let r = Double(min(max(rx, 5), 480)) / 1000.0 * min(width, height)
            rxPx = r
            ryPx = r
        }
        let circPx = Double.pi * (3.0 * (rxPx + ryPx) - sqrt(max(1.0, (3.0 * rxPx + ryPx) * (rxPx + 3.0 * ryPx))))
        let steps = min(max(Int(round(circPx / 18.0)), 20), 40)
        // Slight +10 degree overlap past 360 so PencilKit / Freeform closes the loop cleanly.
        let totalAngle = (2.0 * Double.pi) + (10.0 * Double.pi / 180.0)
        var pts: [Px] = []
        pts.reserveCapacity(steps + 1)
        for i in 0...steps {
            let a = (-Double.pi / 2.0) + (totalAngle * Double(i) / Double(steps))
            let x = cpx + rxPx * cos(a)
            let y = cpy + ryPx * sin(a)
            pts.append(clampPx(x, y, w: width, h: height))
        }
        return makePlan(from: pts, width: width, height: height)
    }

    private static func makePlan(from pts: [Px], width: Double, height: Double) -> Plan? {
        guard pts.count >= 2 else { return nil }
        var totalLen = 0.0
        for i in 1..<pts.count {
            totalLen += hypot(pts[i].x - pts[i - 1].x, pts[i].y - pts[i - 1].y)
        }
        let targetMs = min(max(totalLen * 0.42, 95.0), 520.0)
        let steps = max(1, pts.count - 1)
        let delayMs = min(max(Int(round(targetMs / Double(steps))), 8), 16)
        let normalized = pts.map { Point(nx: $0.x / width, ny: $0.y / height) }
        return Plan(points: normalized, stepDelayMs: delayMs)
    }

    private static func isSharpCorner(_ prev: Px, _ curr: Px, _ next: Px) -> Bool {
        let ax = curr.x - prev.x, ay = curr.y - prev.y
        let bx = next.x - curr.x, by = next.y - curr.y
        let la = hypot(ax, ay), lb = hypot(bx, by)
        guard la > 1e-3, lb > 1e-3 else { return false }
        let dot = (ax * bx + ay * by) / (la * lb)
        return dot < 0.15
    }

    private static func subdivideSegment(_ a: Px, _ b: Px, spacingPx: Double, minSteps: Int, maxSteps: Int) -> [Px] {
        let len = hypot(b.x - a.x, b.y - a.y)
        let steps = min(max(Int(round(len / spacingPx)), minSteps), maxSteps)
        return (0...steps).map { i in
            let t = Double(i) / Double(steps)
            return Px(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        }
    }

    private static func smoothChain(_ pts: [Px], w: Double, h: Double) -> [Px] {
        if pts.count == 2 {
            return subdivideSegment(pts[0], pts[1], spacingPx: 16.0, minSteps: 3, maxSteps: 18)
        }
        guard pts.count >= 3 else { return pts }
        var out: [Px] = [pts[0]]
        let subSteps = 4
        for i in 0..<(pts.count - 1) {
            let p1 = pts[i]
            let p2 = pts[i + 1]
            let p0 = i > 0 ? pts[i - 1] : Px(x: 2.0 * p1.x - p2.x, y: 2.0 * p1.y - p2.y)
            let p3 = i + 2 < pts.count ? pts[i + 2] : Px(x: 2.0 * p2.x - p1.x, y: 2.0 * p2.y - p1.y)
            for s in 1...subSteps {
                let t = Double(s) / Double(subSteps)
                let t2 = t * t
                let t3 = t2 * t
                let x = 0.5 * ((2.0 * p1.x) + (-p0.x + p2.x) * t +
                    (2.0 * p0.x - 5.0 * p1.x + 4.0 * p2.x - p3.x) * t2 +
                    (-p0.x + 3.0 * p1.x - 3.0 * p2.x + p3.x) * t3)
                let y = 0.5 * ((2.0 * p1.y) + (-p0.y + p2.y) * t +
                    (2.0 * p0.y - 5.0 * p1.y + 4.0 * p2.y - p3.y) * t2 +
                    (-p0.y + 3.0 * p1.y - 3.0 * p2.y + p3.y) * t3)
                out.append(clampPx(x, y, w: w, h: h))
            }
        }
        return out
    }

    private static func resamplePreservingEnds(_ pts: [Px], spacingPx: Double, maxCount: Int) -> [Px] {
        guard pts.count > 2 else { return pts }
        var out: [Px] = [pts[0]]
        var acc = 0.0
        for i in 1..<(pts.count - 1) {
            let prev = pts[i - 1]
            let curr = pts[i]
            acc += hypot(curr.x - prev.x, curr.y - prev.y)
            let sharp = isSharpCorner(prev, curr, pts[i + 1])
            if acc >= spacingPx || sharp {
                out.append(curr)
                acc = 0.0
            }
        }
        out.append(pts[pts.count - 1])
        if out.count <= maxCount { return out }
        var capped: [Px] = []
        capped.reserveCapacity(maxCount)
        let last = out.count - 1
        for i in 0..<maxCount {
            let idx = min(last, max(0, Int(round(Double(i) * Double(last) / Double(maxCount - 1)))))
            capped.append(out[idx])
        }
        return capped
    }
}
