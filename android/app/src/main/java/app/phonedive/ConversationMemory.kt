package app.phonedive

/** One request of the user and what the agent did for it. */
data class ConversationTurn(
    val userText: String,
    val app: String,
    val summary: String,
    val agentMessage: String? = null,
    val atMs: Long = System.currentTimeMillis(),
)

/**
 * The short-term memory that all providers share, so "yes, install it" keeps its meaning after a provider change.
 *
 * The text goes to the model with every step of a task, so its size is a direct cost.
 * The newest turns keep their detail. Older turns are short. [MAX_CHARS] limits the total.
 */
class ConversationMemory {
    private val turns = ArrayDeque<ConversationTurn>()

    val size: Int @Synchronized get() = turns.size

    /** Adds a turn. A turn with the same start time replaces the last one: a Live turn grows while it runs. */
    @Synchronized
    fun record(turn: ConversationTurn) {
        if (turns.lastOrNull()?.atMs == turn.atMs) turns.removeLast()
        turns.addLast(turn)
        while (turns.size > MAX_TURNS) turns.removeFirst()
    }

    /** The memory as prompt text, oldest first. Empty when there is nothing recent. */
    @Synchronized
    fun promptBlock(nowMs: Long = System.currentTimeMillis()): String {
        val lines = ArrayList<String>()
        var used = 0
        for ((age, turn) in turns.filter { nowMs - it.atMs <= MAX_AGE_MS }.asReversed().withIndex()) {
            val line = line(turn, detailed = age < DETAILED_TURNS)
            if (used + line.length > MAX_CHARS) break
            used += line.length
            lines += line
        }
        if (lines.isEmpty()) return ""
        return "Recent conversation (oldest first; use it only to resolve \"it\", \"that\", \"yes\" or a follow-up; do not repeat these actions):\n" +
            lines.asReversed().joinToString("")
    }

    private fun line(t: ConversationTurn, detailed: Boolean) = buildString {
        fun clip(s: String, n: Int) = s.replace('\n', ' ').trim().take(n)
        append("- User: \"").append(clip(t.userText, if (detailed) 160 else 80)).append('"')
        if (t.app.isNotBlank()) append(" | App: ").append(clip(t.app, 40))
        if (t.summary.isNotBlank()) append(" | Actions: ").append(clip(t.summary, if (detailed) 160 else 60))
        if (!t.agentMessage.isNullOrBlank()) append(" | Agent: \"").append(clip(t.agentMessage, if (detailed) 160 else 60)).append('"')
        append('\n')
    }

    companion object {
        const val MAX_TURNS = 12
        const val DETAILED_TURNS = 4
        const val MAX_AGE_MS = 30 * 60_000L
        const val MAX_CHARS = 2400
    }
}

/** Collects one Live turn from the separate transcript, tool and reply events. */
class LiveTurnRecorder {
    private var startedAt = System.currentTimeMillis()
    private var user = ""
    private val actions = ArrayList<String>()
    private var said = ""
    private var confirmAnswer = false

    /** The user starts to speak or type. The answer to a confirm card belongs to the turn that asked. */
    @Synchronized
    fun begin(isConfirmAnswer: Boolean = false, nowMs: Long = System.currentTimeMillis()) {
        confirmAnswer = isConfirmAnswer
        if (isConfirmAnswer) return
        startedAt = nowMs
        user = ""
        actions.clear()
        said = ""
    }

    @Synchronized
    fun heard(text: String) { if (!confirmAnswer) user = text }

    @Synchronized
    fun did(commands: String) {
        val one = commands.lines().filter { it.isNotBlank() }.joinToString("; ")
        if (one.isNotEmpty()) actions += one
    }

    @Synchronized
    fun answered(text: String) { said = text }

    /** The turn so far, or null when there is nothing useful to remember. */
    @Synchronized
    fun turn(app: String): ConversationTurn? {
        if (user.isEmpty() || (actions.isEmpty() && said.isEmpty())) return null
        return ConversationTurn(user, app, actions.takeLast(4).joinToString("; "), said.ifEmpty { null }, startedAt)
    }
}

/**
 * The size limit of a Live session. The server counts the full session again on each turn,
 * so without a limit the cost of a turn grows up to about 105,000 tokens.
 * At [TRIGGER_TOKENS] the server drops the oldest content down to [TARGET_TOKENS].
 * The system instruction always stays, and it holds the [ConversationMemory] text.
 */
object LiveContextLimit {
    const val TRIGGER_TOKENS = 32_000
    const val TARGET_TOKENS = 16_000
}
