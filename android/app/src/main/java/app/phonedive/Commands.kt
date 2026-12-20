package app.phonedive

/**
 * Expanded streaming line grammar for PhoneDive 10x.
 * Each line runs the instant its newline arrives while the model continues streaming.
 *
 *   tap #N | tap X Y            long #N | long X Y         double #N | double X Y
 *   drag #A #B | drag X1 Y1 X2 Y2
 *   swipe X1 Y1 X2 Y2 [MS]      scroll down|up|left|right [#N]
 *   type "text" [#N]            key backspace|search|select_all|copy|paste|undo|tab|enter
 *   enter                       back | home | recents | notifications | quicksettings
 *   open "App"                  open "App" -> "TabLabel"
 *   settings "wifi|bluetooth|..."    default "camera|browser|maps|..."
 *   maps "query"                navigate "place"           yt "query"
 *   playstore "query"           websearch "query"          url "https://..."
 *   timer SECONDS ["label"]     alarm HOUR MIN ["label"]
 *   read_notifs                 read_clip
 *   point #N "label"            arrow #A #B "label"        box #N "label"
 *   draw color width x1 y1 x2 y2 ...                       clear
 *   look   wait MS   answer "text" [#N]   ask "q"   confirm "what"   ignore   done ["evidence"]   note "..."
 */
data class Cmd(
    val verb: String,
    val ref: Int? = null,
    val ref2: Int? = null,
    val nums: List<Int> = emptyList(),
    val text: String? = null,
    val word: String? = null,
    val raw: String,
) {
    val mutating get() = verb in MUTATING

    companion object {
        val MUTATING = setOf(
            "tap", "long", "double", "drag", "swipe", "scroll", "type", "key", "enter",
            "back", "home", "recents", "notifications", "quicksettings",
            "open", "settings", "default", "maps", "navigate", "yt", "playstore", "websearch", "timer", "alarm", "url"
        )
        val SCREEN_CHANGING = setOf(
            "tap", "long", "double", "drag", "enter", "back", "home", "recents", "notifications", "quicksettings",
            "open", "settings", "default", "maps", "navigate", "yt", "playstore", "websearch", "timer", "alarm", "url"
        )
    }
}

object Grammar {
    private val aliases = mapOf(
        "click" to "tap", "press" to "tap", "touch" to "tap", "select" to "tap",
        "longpress" to "long", "long_press" to "long", "hold" to "long",
        "doubletap" to "double", "double_tap" to "double",
        "fling" to "swipe", "write" to "type", "input" to "type",
        "launch" to "open", "go_back" to "back", "goback" to "back",
        "finish" to "done", "say" to "answer", "reply" to "answer",
        "screenshot" to "look", "sleep" to "wait",
        "show" to "point", "highlight" to "point", "submit" to "enter",
        "youtube" to "yt", "google" to "websearch", "search" to "websearch",
        "notifs" to "read_notifs", "clipboard" to "read_clip", "noop" to "ignore",
    )
    private val bare = setOf(
        "enter", "back", "home", "recents", "notifications", "quicksettings",
        "clear", "look", "ignore", "read_notifs", "read_clip"
    )
    private val stringVerbs = setOf(
        "url", "settings", "default", "maps", "navigate", "yt", "playstore", "websearch",
        "ask", "confirm", "done", "note", "key"
    )
    private val bullet = Regex("^(?:[-*•]+|\\d+[.)])\\s+")
    private val call = Regex("^([a-zA-Z_]+)\\((.*)\\)$")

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
            "tap", "long", "point", "box" ->
                if (ref != null) Cmd(verb, ref = ref, text = quoted, raw = s)
                else if (nums.size >= 2) Cmd(verb, nums = nums.take(2), text = quoted, raw = s) else null
            "double" ->
                if (ref != null) Cmd(verb, ref = ref, raw = s)
                else if (nums.size >= 2) Cmd(verb, nums = nums.take(2), raw = s) else null
            "drag", "arrow" ->
                if (ref != null && ref2 != null) Cmd(verb, ref = ref, ref2 = ref2, text = quoted, raw = s)
                else if (nums.size >= 4) Cmd(verb, nums = nums.take(4), text = quoted, raw = s) else null
            "draw" -> {
                // draw color width x1 y1 x2 y2 ... (0-1000 grid)
                val color = words.firstOrNull()?.text ?: "blue"
                if (nums.size >= 5) Cmd(verb, word = color, nums = nums, raw = s) else null
            }
            "swipe" -> if (nums.size >= 4) Cmd(verb, nums = nums.take(5), raw = s) else null
            "scroll" -> {
                val dir = words.firstOrNull()?.text?.lowercase() ?: "down"
                if (dir in setOf("down", "up", "left", "right")) Cmd(verb, ref = ref, word = dir, raw = s) else null
            }
            "type" -> {
                val text = quoted ?: rest.filter { !it.text.startsWith("#") }.joinToString(" ") { it.text }.ifEmpty { null }
                text?.let { Cmd(verb, ref = ref, text = it, raw = s) }
            }
            "open" -> {
                // Supports both: open "Clock" AND compound: open "Clock" -> "Stopwatch"
                val appName = quoted ?: words.filter { it.text != "->" }.joinToString(" ").trim()
                val targetTab = quotes.getOrNull(1)
                if (appName.isEmpty()) null else Cmd(verb, text = appName, word = targetTab, raw = s)
            }
            "answer" -> {
                val text = quoted ?: rest.filter { !it.text.startsWith("#") }.joinToString(" ") { it.text }.trim()
                if (text.isEmpty()) null else Cmd(verb, ref = ref, text = text, raw = s)
            }
            "timer" -> if (nums.isNotEmpty()) Cmd(verb, nums = listOf(nums[0]), text = quoted, raw = s) else null
            "alarm" -> if (nums.size >= 2) Cmd(verb, nums = nums.take(2), text = quoted, raw = s) else null
            "wait" -> Cmd(verb, nums = listOf(nums.firstOrNull() ?: 500), raw = s)
            in bare -> Cmd(verb, raw = s)
            in stringVerbs -> {
                val text = quoted ?: rest.joinToString(" ") { it.text }.trim()
                if (text.isEmpty() && verb != "done") null else Cmd(verb, text = text, raw = s)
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
