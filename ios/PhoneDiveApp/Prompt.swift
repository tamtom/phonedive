import Foundation

/// One request and its execution history, dedup set, and learned macro trace.
@MainActor
final class AgentTask {
    let id: String
    var text: String
    var added: [String] = []
    var log: [String] = []
    var notes: [String] = []
    var attempted: Set<String> = []
    var trace: [MacroStep] = []
    var approved = false
    var lookNext = false
    var stuck = 0
    var extraContext: String?

    init(id: String = UUID().uuidString, text: String) {
        self.id = id
        self.text = text
    }
}

enum Prompt {
    static func systemPrompt(for provider: AIProvider = .chatgpt, languageMode: String) -> String {
        let profile = ModelPromptProfile(rawValue: provider.rawValue) ?? .chatgpt
        return ModelPrompts.systemPrompt(for: profile, languageMode: VoiceLanguages.normalize(languageMode))
    }

    static func systemPrompt(languageMode: String) -> String {
        systemPrompt(for: .chatgpt, languageMode: languageMode)
    }

    @MainActor
    static func turn(task: AgentTask, obs: ScreenObservation, turnNumber: Int, appNote: String? = nil) -> String {
        var out = ""
        if let appNote, !appNote.isEmpty {
            out += "User notes for \(obs.appHint):\n\(appNote)\n\n"
        }
        out += "Screen: \(obs.width)x\(obs.height) | App hint: \(obs.appHint)\n"
        if obs.imageBase64 != nil {
            out += obs.somAnnotated
                ? "Crisp screenshot attached WITH Set-of-Marks #N tags.\n"
                : "Crisp screenshot attached.\n"
        } else {
            out += "No screenshot this turn (write look if needed).\n"
        }
        out += "Visible OCR Elements (#id \"label\" (x,y) on 0-1000 grid):\n"
        out += obs.describe()
        out += "\nRequest: \(task.text)\n"
        if !task.added.isEmpty {
            out += "User steered while working (newest wins):\n"
            for s in task.added { out += "- \(s)\n" }
        }
        if let extra = task.extraContext, !extra.isEmpty {
            out += "Phone Brain context:\n\(extra)\n"
        }
        if !task.notes.isEmpty {
            out += "Notes:\n"
            for n in task.notes { out += "- \(n)\n" }
        }
        if !task.log.isEmpty {
            out += "History (oldest first):\n"
            for h in task.log.suffix(20) { out += "- \(h)\n" }
        }
        if task.stuck > 0 {
            out += "NOTE: The screen barely changed after the last action. Check the screenshot carefully and try a different coordinate or approach.\n"
        }
        out += "Turn \(turnNumber). Output next command lines:"
        return out
    }

    static func visual(_ text: String) -> Bool {
        let low = text.lowercased()
        let hints = [
            "photo", "image", "picture", "color", "colour", "icon", "video", "chart", "graph", "map",
            "look", "see", "describe", "what is this", "on screen", "screenshot",
            "صورة", "صور", "لون", "ايقونة", "فيديو", "خريطة", "شوف", "اوصف", "شو هاد", "شو هذا", "عالشاشة"
        ]
        return hints.contains { low.contains($0) }
    }

    static func confirmQuestion(lang: String, what: String) -> String {
        let clean = what.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "?\u{061F}")))
        return L10n.f("prompt.question_mark", lang: lang, clean)
    }

    static func riskyTap(lang: String, label: String) -> String {
        L10n.f("prompt.confirm_label", lang: lang, label)
    }

    static func yes(lang: String) -> String { L10n.t("common.yes", lang: lang) }
    static func no(lang: String) -> String { L10n.t("common.no", lang: lang) }
    static func stopped(lang: String) -> String { L10n.t("status.stopped", lang: lang) }
    static func declined(lang: String) -> String { L10n.t("status.cancelled", lang: lang) }
    static func problem(lang: String, msg: String) -> String { L10n.f("prompt.error", lang: lang, msg) }
}

/// Risk gate matching Android `Safety.risk(...)` — intercepts send, pay, buy, delete, install, call, post, password.
enum SafetyGuard {
    private static let riskyKeywords: [String] = [
        "send", "pay", "buy", "purchase", "checkout", "place order", "confirm payment",
        "delete", "remove", "erase", "uninstall", "post", "publish", "tweet", "share now",
        "install", "get", "download", "call", "dial", "transfer", "wire", "submit order",
        "ارسال", "ابعث", "ابعت", "دفع", "ادفع", "شراء", "اشتري", "حذف", "احذف", "مسح",
        "نشر", "انشر", "تثبيت", "تنزيل", "نزل", "احصل", "اتصال", "اتصل", "تحويل", "تأكيد الطلب"
    ]

    /// Groups related multi-step risky buttons (e.g. WhatsApp "Delete" -> "Delete for Everyone" -> "Confirm Delete")
    /// under one approval category so the user only confirms ONCE per 25-second window instead of 3 times in a row!
    static func category(for risk: String) -> String {
        let n = Words.norm(risk)
        if ["delete", "remove", "erase", "uninstall", "حذف", "احذف", "امسح", "مسح"].contains(where: { n.contains($0) }) { return "delete" }
        if ["send", "ارسال", "ارسل", "ابعث", "ابعت"].contains(where: { n.contains($0) }) { return "send" }
        if ["pay", "buy", "purchase", "checkout", "order", "transfer", "wire", "دفع", "ادفع", "شراء", "اشتري", "تحويل", "تأكيد الطلب"].contains(where: { n.contains($0) }) { return "pay" }
        if ["post", "publish", "tweet", "share", "نشر", "انشر"].contains(where: { n.contains($0) }) { return "post" }
        if ["install", "download", "get", "تثبيت", "تنزيل", "نزل", "احصل"].contains(where: { n.contains($0) }) { return "install" }
        if ["call", "dial", "اتصال", "اتصل"].contains(where: { n.contains($0) }) { return "call" }
        return n
    }

    static func risk(for cmd: Cmd, observation: ScreenObservation?) -> String? {
        if cmd.verb == "confirm" {
            return "!" + (cmd.text ?? "Proceed")
        }
        if cmd.verb == "call" {
            return "!Call \(cmd.text ?? "number")"
        }
        guard ["tap", "double", "long"].contains(cmd.verb) else { return nil }
        let label: String?
        if let ref = cmd.ref {
            label = observation?.element(ref)?.label
        } else if let txt = cmd.text, !txt.isEmpty {
            label = txt
        } else if cmd.nums.count >= 2 {
            label = observation?.nearestElement(gridX: cmd.nums[0], gridY: cmd.nums[1])?.label
        } else {
            label = nil
        }
        guard let label, !label.isEmpty else { return nil }
        let norm = Words.norm(label)
        if riskyKeywords.contains(where: { norm == $0 || norm.hasPrefix($0 + " ") || norm.hasSuffix(" " + $0) }) {
            return label
        }
        return nil
    }
}
