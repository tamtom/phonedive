import Foundation
import Observation
import UIKit

struct MacroStep: Codable, Identifiable, Sendable {
    var id = UUID()
    let verb: String        // "open" | "tap" | "type" | "enter" | "scroll" | "back" | "home" | "teleport"
    var label: String = ""
    var text: String = ""
    var word: String = ""
    var gridX: Int = -1
    var gridY: Int = -1
}

struct SkillMacro: Codable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var trigger: String
    var steps: [MacroStep]
    var taughtByUser: Bool = false
    var runs: Int = 0
    var createdAt: Date = Date()
}

/// On-device Skill Memory (zero-LLM instant replay) + Per-App Personal Notes (parity with Android `Memory.kt`).
@MainActor
@Observable
final class MemoryStore {
    private(set) var macros: [SkillMacro] = []
    private(set) var appNotes: [String: String] = [:]

    private var macrosURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("macros.json")
    }
    private var notesURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("app_notes.json")
    }

    init() { load() }

    func load() {
        if let data = try? Data(contentsOf: macrosURL),
           let decoded = try? JSONDecoder().decode([SkillMacro].self, from: data) {
            macros = decoded
        }
        if let data = try? Data(contentsOf: notesURL),
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            appNotes = decoded
        }
    }

    private func saveMacros() {
        if let data = try? JSONEncoder().encode(macros) {
            try? data.write(to: macrosURL, options: .atomic)
        }
    }

    private func saveNotes() {
        if let data = try? JSONEncoder().encode(appNotes) {
            try? data.write(to: notesURL, options: .atomic)
        }
    }

    func saveMacro(_ macro: SkillMacro) {
        guard !macro.steps.isEmpty else { return }
        let normTrig = Words.norm(macro.trigger)
        macros.removeAll { Words.norm($0.trigger) == normTrig || $0.name.caseInsensitiveCompare(macro.name) == .orderedSame }
        macros.insert(macro, at: 0)
        if macros.count > 60 { macros = Array(macros.prefix(60)) }
        saveMacros()
    }

    func deleteMacro(id: UUID) {
        macros.removeAll { $0.id == id }
        saveMacros()
    }

    func matchMacro(_ spoken: String) -> SkillMacro? {
        let q = Words.norm(spoken)
        guard q.count >= 3 else { return nil }
        return macros.first { Words.norm($0.trigger) == q || Words.norm($0.name) == q }
    }

    func bumpRuns(id: UUID) {
        if let idx = macros.firstIndex(where: { $0.id == id }) {
            macros[idx].runs += 1
            saveMacros()
        }
    }

    func setAppNote(app: String, note: String) {
        let k = app.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !k.isEmpty else { return }
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { appNotes.removeValue(forKey: k) }
        else { appNotes[k] = String(trimmed.prefix(400)) }
        saveNotes()
    }

    func noteFor(appName: String) -> String? {
        var parts: [String] = []
        if let g = appNotes["global"] { parts.append(g) }
        if let specific = appNotes[appName.lowercased()], !parts.contains(specific) { parts.append(specific) }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }
}

/// Opt-in iOS Phone Brain: Clipboard context + automatic 4–8 digit OTP extraction.
enum PhoneBrain {
    private static let otpRx = try! NSRegularExpression(pattern: #"\b(\d{4,8})\b"#)

    @MainActor
    static func readClipboard() -> String {
        guard let text = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else {
            return "Clipboard is empty."
        }
        return String(text.prefix(1200))
    }

    @MainActor
    static func latestOTP() -> String? {
        guard let text = UIPasteboard.general.string, !text.isEmpty else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = otpRx.firstMatch(in: text, range: range),
              let r = Range(match.range(at: 1), in: text) else { return nil }
        return "Clipboard OTP: \(text[r])"
    }
}
