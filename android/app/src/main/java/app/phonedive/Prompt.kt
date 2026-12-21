package app.phonedive

/** One request and its execution history, dedup set, and learned macro trace. */
class Task(val id: String, var text: String) {
    val added = ArrayList<String>()
    val log = ArrayList<String>()
    val notes = ArrayList<String>()
    val attempted = HashSet<Pair<Int, String>>() // (screenFingerprint, rawCmd) loop breaker!
    val trace = ArrayList<MacroStep>()
    var approved = false
    var lookNext = false
    var stuck = 0
    var extraContext: String? = null
}

object Prompt {
    fun systemPrompt(provider: String = "chatgpt", languageMode: String): String =
        ModelPrompts.systemPrompt(provider = provider, languageMode = languageMode)

    fun systemPrompt(languageMode: String): String =
        systemPrompt(provider = "chatgpt", languageMode = languageMode)

    /**
     * Prompt-cache-first ordering: stable app notes & current screen come in predictable layout,
     * with dynamic turn state cleanly separated so DeepSeek ($0.003/1M) & Claude/ChatGPT cache hits stay high.
     */
    fun turn(task: Task, obs: Observation, n: Int, appNote: String? = null): String = buildString {
        if (!appNote.isNullOrBlank()) {
            append("User notes for ${obs.app}:\n").append(appNote).append("\n\n")
        }
        append("App: ").append(obs.app)
        if (obs.pkg.isNotEmpty() && obs.pkg != obs.app) append(" (").append(obs.pkg).append(')')
        append(" | Keyboard: ").append(if (obs.keyboard) "open" else "closed")
        if (obs.sensitiveSystemDialog) append(" | SYSTEM PERMISSION/INSTALL DIALOG (do not tap)")
        append('\n')
        append(when {
            obs.image != null && obs.somAnnotated -> "Crisp screenshot attached WITH Set-of-Marks #N tags.\n"
            obs.image != null -> "Crisp screenshot attached.\n"
            else -> "No screenshot this turn (write look if needed).\n"
        })
        append("Elements (#id role \"label\" = \"value\" (x,y) [state]):\n")
        append(obs.describe())
        append("\nRequest: ").append(task.text).append('\n')
        if (task.added.isNotEmpty()) {
            append("User steered while working (newest wins):\n")
            task.added.forEach { append("- ").append(it).append('\n') }
        }
        if (!task.extraContext.isNullOrBlank()) {
            append("Phone Brain context:\n").append(task.extraContext).append('\n')
        }
        if (task.notes.isNotEmpty()) {
            append("Notes:\n")
            task.notes.forEach { append("- ").append(it).append('\n') }
        }
        if (task.log.isNotEmpty()) {
            append("History (oldest first):\n")
            task.log.takeLast(20).forEach { append("- ").append(it).append('\n') }
        }
        if (task.stuck > 0) {
            append("NOTE: The accessibility tree did not change after the last action. Check the screenshot first — some apps (calculator, canvas, games) hide updates from accessibility. Only try a different approach if the screenshot shows no progress.\n")
        }
        append("Turn ").append(n).append(". Output next command lines:")
    }

    fun confirmQuestion(arabic: Boolean, what: String): String {
        val clean = what.trim().trimEnd('?', '؟').trim()
        return if (arabic) "$clean؟" else "$clean?"
    }
    fun riskyTap(arabic: Boolean, label: String) = if (arabic) "تأكيد «$label»؟" else "Confirm \"$label\"?"
    fun stopped(arabic: Boolean) = if (arabic) "تم الإيقاف" else "Stopped"
    fun declined(arabic: Boolean) = if (arabic) "تم الإلغاء" else "Cancelled"
    fun tookOver(arabic: Boolean) = if (arabic) "بانتظار انتهائك" else "Paused"
    fun problem(arabic: Boolean, msg: String) = if (arabic) "خطأ: $msg" else "Error: $msg"
    fun yes(arabic: Boolean) = if (arabic) "نعم" else "Yes"
    fun no(arabic: Boolean) = if (arabic) "لا" else "No"

    private val visual = Regex("(?i)\\b(see|look|image|photo|picture|color|colour|icon|screen|video|draw|sketch)\\b|صوره|صورة|شوف|شكل|لون|الشاشه|الشاشة|فيديو|ارسم")
    fun visual(text: String) = visual.containsMatchIn(text)
}
