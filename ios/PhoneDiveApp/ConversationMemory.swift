import Foundation

/// One request of the user and what the agent did for it.
struct ConversationTurn: Sendable, Equatable {
    var userText: String
    var appHint: String
    var summary: String
    var agentMessage: String?
    var at: Date

    init(userText: String, appHint: String, summary: String, agentMessage: String? = nil, at: Date = Date()) {
        self.userText = userText
        self.appHint = appHint
        self.summary = summary
        self.agentMessage = agentMessage
        self.at = at
    }
}

/// The short-term memory that all providers share, so "yes, install it" keeps its meaning after a provider change.
///
/// The text goes to the model with every step of a task, so its size is a direct cost.
/// The newest turns keep their detail. Older turns are short. `maxChars` limits the total.
struct ConversationMemory: Sendable {
    static let maxTurns = 12
    static let detailedTurns = 4
    static let maxAge: TimeInterval = 30 * 60
    static let maxChars = 2400

    private(set) var turns: [ConversationTurn] = []

    /// Adds a turn. A turn with the same start time replaces the last one: a Live turn grows while it runs.
    mutating func record(_ turn: ConversationTurn) {
        if let last = turns.last, last.at == turn.at {
            turns[turns.count - 1] = turn
        } else {
            turns.append(turn)
        }
        if turns.count > Self.maxTurns { turns.removeFirst(turns.count - Self.maxTurns) }
    }

    /// The memory as prompt text, oldest first. Empty when there is nothing recent.
    func promptBlock(now: Date = Date()) -> String {
        let fresh = turns.filter { now.timeIntervalSince($0.at) <= Self.maxAge }
        var lines: [String] = []
        var used = 0
        for (age, turn) in fresh.reversed().enumerated() {
            let line = Self.line(turn, detailed: age < Self.detailedTurns)
            if used + line.count > Self.maxChars { break }
            used += line.count
            lines.append(line)
        }
        guard !lines.isEmpty else { return "" }
        return "Recent conversation (oldest first; use it only to resolve \"it\", \"that\", \"yes\" or a follow-up; do not repeat these actions):\n"
            + lines.reversed().joined()
    }

    private static func line(_ t: ConversationTurn, detailed: Bool) -> String {
        func clip(_ s: String, _ n: Int) -> String {
            String(s.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces).prefix(n))
        }
        var out = "- User: \"\(clip(t.userText, detailed ? 160 : 80))\""
        if !t.appHint.isEmpty { out += " | App: \(clip(t.appHint, 40))" }
        if !t.summary.isEmpty { out += " | Actions: \(clip(t.summary, detailed ? 160 : 60))" }
        if let msg = t.agentMessage, !msg.isEmpty { out += " | Agent: \"\(clip(msg, detailed ? 160 : 60))\"" }
        return out + "\n"
    }
}

/// Collects one Live turn from the separate transcript, tool and reply events.
struct LiveTurnRecorder: Sendable {
    private var startedAt = Date()
    private var user = ""
    private var actions: [String] = []
    private var said = ""
    private var isConfirmAnswer = false

    /// The user starts to speak or type. The answer to a confirm card belongs to the turn that asked.
    mutating func begin(confirmAnswer: Bool = false, now: Date = Date()) {
        isConfirmAnswer = confirmAnswer
        guard !confirmAnswer else { return }
        startedAt = now
        user = ""
        actions = []
        said = ""
    }

    mutating func heard(_ text: String) {
        if !isConfirmAnswer { user = text }
    }

    mutating func did(_ commands: String) {
        let one = commands.split(separator: "\n").joined(separator: "; ")
        if !one.isEmpty { actions.append(one) }
    }

    mutating func answered(_ text: String) {
        said = text
    }

    /// The turn so far, or nil when there is nothing useful to remember.
    func turn(appHint: String) -> ConversationTurn? {
        guard !user.isEmpty, !(actions.isEmpty && said.isEmpty) else { return nil }
        return ConversationTurn(userText: user, appHint: appHint, summary: actions.suffix(4).joined(separator: "; "),
                                agentMessage: said.isEmpty ? nil : said, at: startedAt)
    }
}

/// The size limit of a Live session. The server counts the full session again on each turn,
/// so without a limit the cost of a turn grows up to about 105,000 tokens.
/// At `triggerTokens` the server drops the oldest content down to `targetTokens`.
/// The system instruction always stays, and it holds the `ConversationMemory` text.
enum LiveContextLimit {
    static let triggerTokens = 32_000
    static let targetTokens = 16_000
}
