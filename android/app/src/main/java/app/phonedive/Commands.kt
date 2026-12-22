package app.phonedive

/**
 * Expanded streaming line grammar for PhoneDive 10x.
 * Each line runs the instant its newline arrives while the model continues streaming.
 *
 *   tap #N | tap "Label" | tap X Y     long #N|"Label"|X Y      double #N|"Label"|X Y
 *   drag #A #B | drag X1 Y1 X2 Y2
 *   swipe X1 Y1 X2 Y2 [MS]             scroll down|up|left|right [#N]
 *   scroll_until "target" [dir]        wait_for "target" [ms]
 *   type "text" [#N | -> "Field"]      replace "text" [#N | -> "Field"]
 *   type_enter "text" [#N | -> "Field"]
 *   search "query"                     appsearch "App" -> "query"
 *   key clear|backspace|search|select_all|copy|paste|undo|tab|enter
 *   enter | hide_keyboard | back | home | recents | notifications | quicksettings
 *   open "App"                         open "App" -> "TabLabel"
 *   list_apps ["query"]                device_info
 *   settings "wifi|bluetooth|..."      default "camera|browser|maps|..."
 *   maps "query"                       navigate "place"         yt "query"
 *   playstore "query"                  websearch "query"        url "https://..."
 *   whatsapp "phone_or_name" ["msg"]   sms "num" ["body"]       mail "to" ["subj"] ["body"]
 *   call "num"                         set_clip "text"          volume up|down|mute
 *   timer SECONDS ["label"]            alarm HOUR MIN ["label"]
 *   read_notifs                        read_clip
 *   point #N "label"                   arrow #A #B "label"      box #N "label"
 *   draw color width x1 y1 x2 y2 ...                            clear
 *   look   wait MS   answer "text" [#N]   ask "q"   confirm "what"   ignore   done ["evidence"]   note "..."
 */
data class Cmd(
    val verb: String,
    val ref: Int? = null,
    val ref2: Int? = null,
    val nums: List<Int> = emptyList(),
    val text: String? = null,
    val word: String? = null,
    val extra: String? = null,
    val raw: String,
) {
    val mutating get() = verb in MUTATING

    companion object {
        val MUTATING = setOf(
            "tap", "long", "double", "drag", "swipe", "scroll", "scroll_until", "wait_for",
            "type", "replace", "type_enter", "search", "appsearch", "key", "enter", "hide_keyboard",
            "back", "home", "recents", "notifications", "quicksettings",
            "open", "settings", "default", "maps", "navigate", "yt", "playstore", "websearch",
            "whatsapp", "sms", "mail", "call", "set_clip", "volume", "timer", "alarm", "url"
        )
        val SCREEN_CHANGING = setOf(
            "tap", "long", "double", "drag", "scroll_until", "type_enter", "search", "appsearch",
            "enter", "hide_keyboard", "back", "home", "recents", "notifications", "quicksettings",
            "open", "settings", "default", "maps", "navigate", "yt", "playstore", "websearch",
            "whatsapp", "sms", "mail", "call", "timer", "alarm", "url"
        )
    }
}

object Grammar {
    /**
     * Splits a batch into commands at new lines, and at `|` or `;` outside quotes.
     * Models often write `back | tap 951 525` on one line.
     */
    fun splitCommands(raw: String): List<String> {
        val out = ArrayList<String>()
        val current = StringBuilder()
        var inQuote = false
        fun flush() {
            current.toString().trim().takeIf { it.isNotEmpty() }?.let { out += it }
            current.setLength(0)
        }
        for (ch in raw) {
            if (ch == '"' || ch == '“' || ch == '”') inQuote = !inQuote
            if (!inQuote && (ch == '\n' || ch == '|' || ch == ';')) flush() else current.append(ch)
        }
        flush()
        return out
    }

    private val aliases = mapOf(
        "click" to "tap", "press" to "tap", "touch" to "tap", "select" to "tap",
        "longpress" to "long", "long_press" to "long", "hold" to "long",
        "doubletap" to "double", "double_tap" to "double",
        "fling" to "swipe", "write" to "type", "input" to "type",
        "clear_type" to "replace", "rewrite" to "replace", "replace_text" to "replace",
        "type_submit" to "type_enter", "submit_text" to "type_enter",
        "scrolluntil" to "scroll_until", "find" to "scroll_until",
        "waitfor" to "wait_for",
        "hidekeyboard" to "hide_keyboard", "dismiss_keyboard" to "hide_keyboard",
        "app_search" to "appsearch", "in_app_search" to "search",
        "copy_text" to "set_clip", "set_clipboard" to "set_clip",
        "email" to "mail", "dial" to "call",
        "apps" to "list_apps", "status" to "device_info", "battery" to "device_info",
        "launch" to "open", "go_back" to "back", "goback" to "back",
        "finish" to "done", "say" to "answer", "reply" to "answer",
        "screenshot" to "look", "sleep" to "wait",
        "show" to "point", "highlight" to "point", "submit" to "enter",
        "youtube" to "yt", "google" to "websearch",
        "notifs" to "read_notifs", "clipboard" to "read_clip", "noop" to "ignore",
    )
    private val bare = setOf(
        "enter", "hide_keyboard", "back", "home", "recents", "notifications", "quicksettings",
        "clear", "look", "ignore", "read_notifs", "read_clip", "device_info"
    )
    private val stringVerbs = setOf(
        "url", "settings", "default", "maps", "navigate", "yt", "playstore", "websearch",
        "search", "set_clip", "call", "volume", "ask", "confirm", "done", "note", "key"
    )
    private val bullet = Regex("^(?:[-*•]+|\\d+[.)])\\s+")
    private val call = Regex("^([a-zA-Z_]+)\\((.*)\\)$")

    private val proseConnectors = setOf(
        "and", "then", "please", "because", "after", "before", "while", "when", "that", "which",
        "with", "into", "onto", "should", "would", "could", "the", "this", "these", "those",
        "to", "for", "from", "say", "send", "click", "tap", "open", "type", "write", "delete",
        "scroll", "search", "message", "msg", "call", "button", "icon"
    )
    private val strictSingleTokenVerbs = setOf("url", "settings", "default", "key", "call", "volume")
    private val freeTextMetaVerbs = setOf("ask", "confirm", "done", "note")

    private fun hasProseConnector(tokens: List<Token>): Boolean =
        tokens.any { t ->
            t.text.lowercase() in proseConnectors ||
                t.text.contains(',') || t.text.contains(';') || t.text.contains('?') || t.text.contains('!')
        }

    private fun cleanUnquotedPhrase(tokens: List<Token>, maxWords: Int): String? {
        if (tokens.isEmpty() || tokens.size > maxWords || hasProseConnector(tokens)) return null
        return tokens.joinToString(" ") { it.text }.trim().ifEmpty { null }
    }

    fun parse(input: String): Cmd? {
        var s = input.trim().trim('`').trim()
        if (s.isEmpty() || s.startsWith("```")) return null
        s = s.replace(bullet, "").replace('“', '"').replace('”', '"').replace('«', '"').replace('»', '"')
        call.matchEntire(s)?.let { m -> s = m.groupValues[1] + " " + m.groupValues[2].replace(',', ' ') }
        val tokens = tokenize(s)
        if (tokens.isEmpty()) return null
        var verb = tokens[0].text.lowercase().trimEnd(':')
        verb = aliases[verb] ?: verb
        var rest = tokens.drop(1)
        if ((verb == "tap" || verb == "go") && rest.size == 1 && !rest[0].quoted && rest[0].text.lowercase() in bare) {
            verb = rest[0].text.lowercase(); rest = emptyList()
        }
        val refs = rest.filter { !it.quoted && it.text.matches(Regex("#\\d{1,4}")) }.map { it.text.drop(1).toInt() }
        val ref = refs.getOrNull(0)
        val ref2 = refs.getOrNull(1)
        val nums = rest.filter { !it.quoted && it.text.matches(Regex("-?\\d{1,5}")) }.map { it.text.toInt() }
        val quotes = rest.filter { it.quoted }.map { it.text }
        val quoted = quotes.getOrNull(0)
        val words = rest.filter { !it.quoted && !it.text.startsWith("#") && !it.text.matches(Regex("-?\\d+")) }

        return when (verb) {
            "tap", "long", "double" -> when {
                ref != null -> if (words.isEmpty() && nums.isEmpty() && (verb != "double" || quotes.isEmpty())) Cmd(verb, ref = ref, text = if (verb == "double") null else quoted, raw = s) else null
                nums.size >= 2 -> if (words.isEmpty() && nums.size == 2 && (verb != "double" || quotes.isEmpty())) Cmd(verb, nums = nums.take(2), text = if (verb == "double") null else quoted, raw = s) else null
                quoted != null -> if (words.isEmpty() && nums.isEmpty() && quoted.isNotEmpty()) Cmd(verb, text = quoted, raw = s) else null
                nums.isEmpty() -> cleanUnquotedPhrase(words, maxWords = 2)?.let { Cmd(verb, text = it, raw = s) }
                else -> null
            }
            "point", "box" -> when {
                ref != null -> if (words.isEmpty() && nums.isEmpty()) Cmd(verb, ref = ref, text = quoted, raw = s) else null
                nums.size >= 2 -> if (words.isEmpty() && nums.size == 2) Cmd(verb, nums = nums.take(2), text = quoted, raw = s) else null
                quoted != null -> if (words.isEmpty() && nums.isEmpty() && quoted.isNotEmpty()) Cmd(verb, text = quoted, raw = s) else null
                else -> null
            }
            "drag", "arrow" -> when {
                ref != null && ref2 != null -> if (words.isEmpty() && nums.isEmpty()) Cmd(verb, ref = ref, ref2 = ref2, text = quoted, raw = s) else null
                nums.size >= 4 -> if (words.isEmpty() && nums.size == 4) Cmd(verb, nums = nums.take(4), text = quoted, raw = s) else null
                else -> null
            }
            "draw" -> {
                // draw color width x1 y1 x2 y2 ... (0-1000 grid)
                val color = words.firstOrNull()?.text ?: "blue"
                if (words.size <= 1 && quotes.isEmpty() && nums.size >= 5) Cmd(verb, word = color, nums = nums, raw = s) else null
            }
            "swipe" -> if (words.isEmpty() && quotes.isEmpty() && (nums.size == 4 || nums.size == 5)) Cmd(verb, nums = nums.take(5), raw = s) else null
            "scroll" -> {
                if (quotes.isNotEmpty() || nums.isNotEmpty() || words.size > 1) null
                else {
                    val dir = words.firstOrNull()?.text?.lowercase() ?: "down"
                    if (dir in setOf("down", "up", "left", "right")) Cmd(verb, ref = ref, word = dir, raw = s) else null
                }
            }
            "scroll_until" -> {
                val dirs = setOf("down", "up", "left", "right")
                val dirTokens = words.filter { it.text.lowercase() in dirs }
                val nonDirWords = words.filter { it.text.lowercase() !in dirs }
                if (dirTokens.size > 1 || nums.isNotEmpty()) null
                else {
                    val dir = dirTokens.firstOrNull()?.text?.lowercase() ?: "down"
                    if (quoted != null) {
                        if (nonDirWords.isEmpty() && quoted.isNotEmpty()) Cmd(verb, text = quoted, word = dir, raw = s) else null
                    } else {
                        cleanUnquotedPhrase(nonDirWords, maxWords = 3)?.let { Cmd(verb, text = it, word = dir, raw = s) }
                    }
                }
            }
            "wait_for" -> {
                if (nums.size > 1) null
                else if (quoted != null) {
                    if (words.isEmpty() && quoted.isNotEmpty()) Cmd(verb, nums = listOf(nums.firstOrNull() ?: 6000), text = quoted, raw = s) else null
                } else {
                    cleanUnquotedPhrase(words, maxWords = 3)?.let { Cmd(verb, nums = listOf(nums.firstOrNull() ?: 6000), text = it, raw = s) }
                }
            }
            "type", "replace", "type_enter" -> {
                if (quoted != null) {
                    val extraWords = words.filter { it.text != "->" }
                    if (extraWords.isNotEmpty() || nums.isNotEmpty()) null
                    else if (quotes.size == 1 && words.any { it.text == "->" }) null
                    else if (quoted.isEmpty()) null
                    else Cmd(verb, ref = ref, text = quoted, word = quotes.getOrNull(1), raw = s)
                } else {
                    val nonRef = rest.filter { !it.text.startsWith("#") }
                    if (nonRef.size == 1 && !hasProseConnector(nonRef)) Cmd(verb, ref = ref, text = nonRef[0].text, raw = s) else null
                }
            }
            "open" -> {
                // Supports both: open "Clock" AND compound: open "Clock" -> "Stopwatch"
                if (quoted != null) {
                    val extraWords = words.filter { it.text != "->" }
                    if (extraWords.isNotEmpty() || nums.isNotEmpty()) null
                    else if (quotes.size == 1 && words.any { it.text == "->" }) null
                    else if (quoted.isEmpty()) null
                    else Cmd(verb, text = quoted, word = quotes.getOrNull(1), raw = s)
                } else {
                    if (nums.isNotEmpty() || words.any { it.text == "->" }) null
                    else cleanUnquotedPhrase(words, maxWords = 3)?.let { Cmd(verb, text = it, raw = s) }
                }
            }
            "appsearch" -> {
                if (quotes.size >= 2) {
                    val extraWords = words.filter { it.text != "->" }
                    if (extraWords.isNotEmpty() || nums.isNotEmpty() || quotes[0].isEmpty() || quotes[1].isEmpty()) null
                    else Cmd(verb, text = quotes[0], word = quotes[1], raw = s)
                } else if (quotes.isEmpty()) {
                    val arrowIdx = words.indexOfFirst { it.text == "->" }
                    if (arrowIdx <= 0 || arrowIdx >= words.lastIndex || nums.isNotEmpty()) null
                    else {
                        val appName = cleanUnquotedPhrase(words.subList(0, arrowIdx), maxWords = 3)
                        val query = cleanUnquotedPhrase(words.subList(arrowIdx + 1, words.size), maxWords = 4)
                        if (appName == null || query == null) null else Cmd(verb, text = appName, word = query, raw = s)
                    }
                } else null
            }
            "whatsapp", "sms" -> {
                if (quoted != null) {
                    if (words.isEmpty() && nums.isEmpty() && quoted.isNotEmpty()) Cmd(verb, text = quoted, word = quotes.getOrNull(1), raw = s) else null
                } else {
                    if (rest.size == 1 && !hasProseConnector(rest)) Cmd(verb, text = rest[0].text, raw = s) else null
                }
            }
            "mail" -> {
                if (quotes.isNotEmpty()) {
                    if (words.isNotEmpty() || nums.isNotEmpty()) null
                    else {
                        val to = quotes[0]
                        val subj = quotes.getOrNull(1)
                        val body = quotes.getOrNull(2)
                        if (to.isEmpty() && subj == null && body == null) null else Cmd(verb, text = to, word = subj, extra = body, raw = s)
                    }
                } else {
                    if (rest.size == 1 && rest[0].text.contains("@")) Cmd(verb, text = rest[0].text, raw = s) else null
                }
            }
            "list_apps" -> {
                if (quoted != null) {
                    if (words.isEmpty() && nums.isEmpty()) Cmd(verb, text = quoted, raw = s) else null
                } else if (rest.isEmpty()) {
                    Cmd(verb, text = "", raw = s)
                } else if (nums.isEmpty()) {
                    cleanUnquotedPhrase(words, maxWords = 3)?.let { Cmd(verb, text = it, raw = s) }
                } else null
            }
            "answer" -> {
                val text = quoted ?: rest.filter { !it.text.startsWith("#") }.joinToString(" ") { it.text }.trim()
                if (text.isEmpty()) null else Cmd(verb, ref = ref, text = text, raw = s)
            }
            "timer" -> if (words.isEmpty() && nums.size == 1) Cmd(verb, nums = listOf(nums[0]), text = quoted, raw = s) else null
            "alarm" -> if (words.isEmpty() && nums.size == 2) Cmd(verb, nums = nums.take(2), text = quoted, raw = s) else null
            "wait" -> if (words.isEmpty() && quotes.isEmpty() && nums.size <= 1) Cmd(verb, nums = listOf(nums.firstOrNull() ?: 500), raw = s) else null
            in bare -> if (rest.isEmpty()) Cmd(verb, raw = s) else null
            in strictSingleTokenVerbs -> {
                if (quoted != null) {
                    if (words.isEmpty() && nums.isEmpty() && quoted.isNotEmpty()) Cmd(verb, text = quoted, raw = s) else null
                } else {
                    if (rest.size == 1 && !hasProseConnector(rest)) Cmd(verb, text = rest[0].text, raw = s) else null
                }
            }
            in stringVerbs -> {
                if (quoted != null) {
                    if (words.isEmpty() && nums.isEmpty() && (quoted.isNotEmpty() || verb == "done")) Cmd(verb, text = quoted, raw = s) else null
                } else if (verb in freeTextMetaVerbs) {
                    val text = rest.joinToString(" ") { it.text }.trim()
                    if (text.isEmpty() && verb != "done") null else Cmd(verb, text = text, raw = s)
                } else {
                    cleanUnquotedPhrase(rest, maxWords = 5)?.let { Cmd(verb, text = it, raw = s) }
                }
            }
            else -> null
        }
    }

    class Token(val text: String, val quoted: Boolean)

    fun tokenize(s: String): List<Token> {
        val out = ArrayList<Token>()
        var i = 0
        while (i < s.length) {
            val c = s[i]
            when {
                c.isWhitespace() -> i++
                c == '"' -> {
                    val sb = StringBuilder()
                    i++
                    while (i < s.length && s[i] != '"') {
                        if (s[i] == '\\' && i + 1 < s.length) {
                            i++
                            sb.append(when (s[i]) { 'n' -> '\n'; 't' -> '\t'; else -> s[i] })
                        } else sb.append(s[i])
                        i++
                    }
                    i++
                    out += Token(sb.toString(), true)
                }
                else -> {
                    val start = i
                    while (i < s.length && !s[i].isWhitespace() && s[i] != '"') i++
                    out += Token(s.substring(start, i), false)
                }
            }
        }
        return out
    }
}

class LineSplitter {
    private val buffer = StringBuilder()
    fun feed(chunk: String): List<String> {
        buffer.append(chunk)
        val out = ArrayList<String>()
        while (true) {
            val i = buffer.indexOf("\n")
            if (i < 0) break
            buffer.substring(0, i).trim().takeIf { it.isNotEmpty() }?.let(out::add)
            buffer.delete(0, i + 1)
        }
        return out
    }
    fun flush(): List<String> = buffer.toString().trim().also { buffer.clear() }.let { if (it.isEmpty()) emptyList() else listOf(it) }
}
