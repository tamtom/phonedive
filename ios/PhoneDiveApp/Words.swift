import Foundation

/// Text helpers for English and Jordanian/Levantine Arabic speech (1:1 parity with Android `Words.kt`).
enum Words {
    private static let tashkeel = try! NSRegularExpression(pattern: "[\\u064B-\\u065F\\u0670\\u0640]")
    private static let punctuation = try! NSRegularExpression(pattern: "[\\p{P}،؟؛«»“”…]")

    static func norm(_ text: String) -> String {
        let lower = text.lowercased()
        let r1 = NSRange(lower.startIndex..., in: lower)
        let noDiacritics = tashkeel.stringByReplacingMatches(in: lower, range: r1, withTemplate: "")
        var mapped = ""
        mapped.reserveCapacity(noDiacritics.count)
        for ch in noDiacritics {
            switch ch {
            case "أ", "إ", "آ", "ٱ": mapped.append("ا")
            case "ى": mapped.append("ي")
            case "ة": mapped.append("ه")
            case "ؤ": mapped.append("و")
            case "ئ": mapped.append("ي")
            default: mapped.append(ch)
            }
        }
        let r2 = NSRange(mapped.startIndex..., in: mapped)
        let clean = punctuation.stringByReplacingMatches(in: mapped, range: r2, withTemplate: " ")
        return clean.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func hasArabic(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x0600...0x06FF).contains($0.value) }
    }

    private static let stopWords: Set<String> = [
        "stop", "stop stop", "stop it", "cancel", "وقف", "اوقف", "بس", "خلص", "خلاص",
        "الغي", "وقف وقف", "استنى", "ستوب"
    ]

    static func isStop(_ text: String) -> Bool {
        stopWords.contains(norm(text))
    }

    private static let yesWords: Set<String> = [
        "yes", "yeah", "yep", "yup", "ok", "okay", "sure", "do it", "go", "go ahead", "confirm",
        "approve", "install", "send", "send it", "اه", "ايوه", "ايوا", "نعم", "اكيد", "تمام", "ماشي", "يلا", "موافق",
        "ابعث", "ابعت", "ارسل", "اوكي", "طبعا", "ثبت", "ثبتها", "نزل", "نزلها"
    ]

    static let strictYesWords: Set<String> = [
        "yes", "yeah", "yep", "ok", "okay", "sure", "confirm", "go ahead", "do it",
        "yes please", "send", "send it", "delete", "delete it", "proceed",
        "نعم", "اه", "ايوه", "ايوا", "اكيد", "تمام", "ماشي", "موافق", "اوكي", "يلا",
        "نعم نعم", "اه اه", "ابعث", "ابعت", "ابعثها", "ابعتها", "ارسل", "ارسلها",
        "احذف", "احذفها", "امسح", "امسحها", "حذف", "ارسال", "كمل"
    ]

    private static let noWords: Set<String> = [
        "no", "nope", "don't", "dont", "cancel", "stop", "abort", "skip", "nevermind", "never mind",
        "لا", "لاء", "بلاش", "الغي", "الغاء", "كنسل", "الغيها", "كنسلها", "وقف", "اترك", "اتركها"
    ]

    static func yesNo(_ text: String) -> Bool? {
        let t = norm(text)
        guard !t.isEmpty else { return nil }
        let parts = t.split(separator: " ").map(String.init)
        if noWords.contains(t) || noWords.contains(where: { t.hasPrefix($0 + " ") }) || parts.contains(where: { noWords.contains($0) }) {
            return false
        }
        if yesWords.contains(t) || yesWords.contains(where: { t.hasPrefix($0 + " ") }) || parts.contains(where: { yesWords.contains($0) }) {
            return true
        }
        return nil
    }

    /// Strict spoken confirmation for Live mode (negative always wins; accepts short natural confirmations
    /// like "اه احذفها", "نعم ابعثها", "yes delete it" once the confirmation card is already shown).
    static func strictSpokenConfirm(_ text: String) -> Bool? {
        let t = norm(text)
        guard !t.isEmpty else { return nil }
        if yesNo(t) == false { return false }
        if strictYesWords.contains(t) { return true }
        let parts = t.split(separator: " ").map(String.init)
        if parts.count <= 4, let first = parts.first, strictYesWords.contains(first) {
            return true
        }
        return nil
    }

    private static let resumeWords: Set<String> = ["continue", "go on", "resume", "كمل", "كملي", "كمل كمل", "يلا كمل"]
    static func isResume(_ text: String) -> Bool { resumeWords.contains(norm(text)) }
}
