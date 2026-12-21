package app.phonedive

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.SystemClock

/** Finds an installed app by the name the user or the model says, in English or Arabic. */
class Apps(private val context: Context) {
    @Volatile private var cache: List<Triple<String, String, ComponentName>> = emptyList() // (normLabel, rawLabel, component)
    @Volatile private var labelCache: List<String> = emptyList()
    @Volatile private var loadedAt = 0L
    @Volatile private var loading = false

    private val arabic = mapOf(
        "واتساب" to "whatsapp", "واتس" to "whatsapp", "الواتس" to "whatsapp", "الواتساب" to "whatsapp",
        "يوتيوب" to "youtube", "اليوتيوب" to "youtube", "انستغرام" to "instagram", "انستقرام" to "instagram",
        "انستا" to "instagram", "الانستا" to "instagram", "كروم" to "chrome", "جوجل كروم" to "chrome",
        "جوجل" to "google", "قوقل" to "google", "الخرائط" to "maps", "خرائط" to "maps", "خرائط جوجل" to "maps",
        "الكاميرا" to "camera", "كاميرا" to "camera", "الاعدادات" to "settings", "اعدادات" to "settings",
        "الرسائل" to "messages", "رسائل" to "messages", "تيليجرام" to "telegram", "تلجرام" to "telegram",
        "تيلجرام" to "telegram", "فيسبوك" to "facebook", "الفيس" to "facebook", "تيك توك" to "tiktok",
        "تيكتوك" to "tiktok", "سبوتيفاي" to "spotify", "جيميل" to "gmail", "الجيميل" to "gmail",
        "الساعه" to "clock", "التقويم" to "calendar", "الصور" to "photos", "المعرض" to "gallery",
        "الاستوديو" to "gallery", "جهات الاتصال" to "contacts", "الاسماء" to "contacts", "الهاتف" to "phone",
        "التلفون" to "phone", "تويتر" to "x", "اكس" to "x", "شات جي بي تي" to "chatgpt", "تشات جي بي تي" to "chatgpt",
        "كلود" to "claude", "الحاسبه" to "calculator", "الاله الحاسبه" to "calculator", "سناب" to "snapchat",
        "سناب شات" to "snapchat", "نتفلكس" to "netflix", "ديب سيك" to "deepseek", "جيمناي" to "gemini",
        "الملفات" to "files", "ملفات" to "files", "المتجر" to "play store", "بلاي ستور" to "play store",
        "جوجل بلاي" to "play store", "قوقل بلاي" to "play store", "متجر بلاي" to "play store", "متجر جوجل" to "play store",
        "لينكدان" to "linkedin", "لينكد ان" to "linkedin", "ثريدز" to "threads", "تيمز" to "teams", "زووم" to "zoom",
        // Popular MENA / Jordan / Gulf & travel/delivery/finance apps
        "المسافر" to "almosafer", "مسافر" to "almosafer", "ال مسافر" to "almosafer",
        "طلبات" to "talabat", "كريم" to "careem", "اوبر" to "uber", "ان درايف" to "indrive", "اندرايف" to "indrive",
        "جاهز" to "jahez", "نون" to "noon", "هنقرستيشن" to "hungerstation", "هنجرستيشن" to "hungerstation",
        "امازون" to "amazon", "بوكينج" to "booking", "بوكينق" to "booking", "بوكنج" to "booking",
        "اير بي ان بي" to "airbnb", "تمارا" to "tamara", "تابي" to "tabby", "ويز" to "waze",
        "طيران الامارات" to "emirates", "الامارات" to "emirates", "الملكيه" to "royal jordanian", "الملكيه الاردنيه" to "royal jordanian",
        "طيران ناس" to "flynas", "فلاي ناس" to "flynas", "الخطوط السعوديه" to "saudia", "ارامكس" to "aramex",
        "زين" to "zain", "اورانج" to "orange", "اورنج" to "orange", "امنيه" to "umniah",
        "البنك العربي" to "arab bank", "بنك الاتحاد" to "etihad", "الراجحي" to "alrajhi",
        "توكلنا" to "tawakkalna", "ابشر" to "absher", "سند" to "sanad", "السوق المفتوح" to "opensooq",
        "اس تي سي" to "stc", "اس تي سي باي" to "stc pay", "انستاباي" to "instapay",
    )

    /** Loading all app labels takes about 400 ms, so it happens on a background thread. */
    fun preload() {
        if (loading) return
        loading = true
        Thread { runCatching { load() }; loading = false }.start()
    }

    private fun load(): List<Triple<String, String, ComponentName>> {
        val pm = context.packageManager
        val main = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
        val labels = ArrayList<String>()
        val fresh = pm.queryIntentActivities(main, 0).map {
            val label = it.loadLabel(pm).toString().trim()
            if (label.length in 2..30 && label.any { c -> c in 'A'..'Z' || c in 'a'..'z' }) labels += label
            Triple(Words.norm(label), label, ComponentName(it.activityInfo.packageName, it.activityInfo.name))
        }
        labelCache = labels.distinct()
        cache = fresh
        loadedAt = SystemClock.uptimeMillis()
        return fresh
    }

    /** App names in Latin letters, as the launcher shows them. For the speech vocabulary. */
    fun labels(): List<String> = labelCache

    /** The cached list at once; a stale list refreshes in the background for the next request. */
    private fun list(): List<Triple<String, String, ComponentName>> {
        if (cache.isEmpty()) return load()
        if (SystemClock.uptimeMillis() - loadedAt > 120_000) preload()
        return cache
    }

    /** Phonetic skeleton normalizing Arabic-to-English transliteration differences (o/u, i/e, k/c/q, ph/f, spaces). */
    fun phoneticKey(raw: String): String {
        val s = Words.norm(raw)
            .replace("ph", "f")
            .replace(" ", "")
            .replace("-", "")
            .replace("_", "")
        val sb = StringBuilder(s.length)
        var prev = '\u0000'
        for (ch in s) {
            val m = when (ch) {
                'u' -> 'o'
                'e', 'y' -> 'i'
                'c', 'q' -> 'k'
                'z' -> 's'
                else -> ch
            }
            if (m != prev) {
                sb.append(m)
                prev = m
            }
        }
        return sb.toString()
    }

    fun editDistance(a: String, b: String): Int {
        if (a.isEmpty()) return b.length
        if (b.isEmpty()) return a.length
        var prev = IntArray(b.length + 1) { it }
        var curr = IntArray(b.length + 1)
        for (i in 1..a.length) {
            curr[0] = i
            for (j in 1..b.length) {
                val cost = if (a[i - 1] == b[j - 1]) 0 else 1
                curr[j] = minOf(prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + cost)
            }
            val tmp = prev; prev = curr; curr = tmp
        }
        return prev[b.length]
    }

    fun find(name: String): ComponentName? {
        var q = Words.norm(name).removePrefix("تطبيق ").removePrefix("app ").removePrefix("ال ").trim()
        if (q.isEmpty()) return null
        arabic[q]?.let { q = it }
        val qCompact = q.replace(" ", "")
        val apps = list()
        apps.firstOrNull { it.first == q }?.let { return it.third }
        apps.firstOrNull { it.first.replace(" ", "") == qCompact }?.let { return it.third }
        apps.firstOrNull { it.first.startsWith(q) }?.let { return it.third }
        if (q.length >= 3) apps.firstOrNull { it.first.contains(q) }?.let { return it.third }
        if (q.length >= 4) apps.firstOrNull { it.first.length >= 4 && q.contains(it.first) }?.let { return it.third }
        if (qCompact.length >= 3) apps.firstOrNull { it.third.packageName.lowercase().contains(qCompact) }?.let { return it.third }

        // Phonetic + Levenshtein fuzzy match (e.g., "Almusafer" / "Al Mosafer" / "Almosafir" -> "Almosafer")!
        val pq = phoneticKey(q)
        if (pq.length >= 4) {
            apps.firstOrNull { phoneticKey(it.first) == pq }?.let { return it.third }
            val maxDist = if (pq.length >= 7) 2 else 1
            var best: Pair<Int, ComponentName>? = null
            for (app in apps) {
                val pa = phoneticKey(app.first)
                if (pa.length < 4) continue
                val d = editDistance(pq, pa)
                if (d <= maxDist && (best == null || d < best.first)) {
                    best = d to app.third
                }
            }
            if (best != null) return best.second
        }
        return null
    }

    /** Returns closest installed app display labels for `list_apps` tool & `open` failure suggestions. */
    fun search(query: String, limit: Int = 15): List<String> {
        val apps = list()
        var q = Words.norm(query).removePrefix("تطبيق ").removePrefix("app ").trim()
        if (q.isEmpty()) return apps.map { it.second }.distinct().sorted().take(limit)
        arabic[q]?.let { q = it }
        val pq = phoneticKey(q)
        val qCompact = q.replace(" ", "")
        val scored = ArrayList<Pair<Int, String>>()
        for ((norm, raw, comp) in apps) {
            val pNorm = phoneticKey(norm)
            val score = when {
                norm == q || norm.replace(" ", "") == qCompact -> 0
                norm.startsWith(q) || norm.contains(q) || comp.packageName.lowercase().contains(qCompact) -> 1
                pq.length >= 3 && pNorm == pq -> 2
                pq.length >= 3 && pNorm.length >= 3 -> {
                    val d = editDistance(pq, pNorm)
                    if (d <= 3) 3 + d else continue
                }
                else -> continue
            }
            scored += score to raw
        }
        return scored.sortedWith(compareBy({ it.first }, { it.second })).map { it.second }.distinct().take(limit)
    }

    fun launch(component: ComponentName): Boolean = runCatching {
        context.startActivity(Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER).setComponent(component)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED))
    }.isSuccess
}

/** Commands that need no model: they run in a few milliseconds. */
object Instant {
    private val phrases: Map<String, String> = buildMap {
        for (p in listOf("back", "go back", "ارجع", "رجوع", "ارجع لورا", "لورا", "ورا", "رجعني")) put(p, "back")
        for (p in listOf("home", "go home", "home screen", "الرئيسيه", "الشاشه الرئيسيه", "عالرئيسيه", "روح عالرئيسيه", "هوم"))
            put(p, "home")
        for (p in listOf("recent apps", "recents", "التطبيقات الاخيره", "البرامج المفتوحه")) put(p, "recents")
        for (p in listOf("notifications", "show notifications", "الاشعارات", "افتح الاشعارات", "نزل الاشعارات"))
            put(p, "notifications")
        for (p in listOf("quick settings", "الاعدادات السريعه")) put(p, "quicksettings")
        for (p in listOf("scroll down", "down", "go down", "انزل", "نزل", "لتحت", "انزل لتحت", "نزل لتحت", "سكرول لتحت"))
            put(p, "scroll down")
        for (p in listOf("scroll up", "up", "go up", "اطلع", "طلع", "لفوق", "اطلع لفوق", "طلع لفوق", "سكرول لفوق"))
            put(p, "scroll up")
        for (p in listOf("scroll right", "يمين")) put(p, "scroll right")
        for (p in listOf("scroll left", "يسار", "شمال")) put(p, "scroll left")
        for (p in listOf("enter", "search", "ابحث", "انتر")) put(p, "enter")
        for (p in listOf("clear", "clear drawings", "امسح الرسم", "شيل الرسم")) put(p, "clear")
    }
    private val repeat = setOf("again", "more", "a little more", "keep going", "كمان", "كمان مره", "زيد", "كمان شوي", "بعد")
    private val openPrefix = Regex("^(?:open|launch|start|افتح|افتحلي|افتح لي|شغل|شغللي|فوت على|روح على|ادخل على)\\s+(.+)$")

    private val leading = Regex("^(?:open|launch|go to|افتح|افتحلي|شغل|فوت على|روح على|ادخل على)\\s+(.+?)\\s+(?:and then|and|then|و بعدين|وبعدين|بعدين|و)\\s+.+$")
    private val leadingWa = Regex("^(?:افتح|افتحلي|شغل|فوت على|روح على|ادخل على)\\s+(\\S+(?:\\s\\S+)??)\\s+و\\S+.*$")

    /** "Open WhatsApp and message Sami": the app to open before the model plans the rest. */
    fun leadingOpen(text: String, apps: Apps): String? {
        val t = Words.norm(text)
        for (r in listOf(leading, leadingWa)) {
            val name = r.matchEntire(t)?.groupValues?.get(1)?.removePrefix("تطبيق ")?.removePrefix("the ")?.removePrefix("app ")?.trim() ?: continue
            if (name.split(' ').size <= 3 && apps.find(name) != null) return name
        }
        return null
    }

    /** Returns command lines, or null when the request needs the model. */
    fun match(text: String, lastScroll: String?, apps: Apps): List<String>? {
        val t = Words.norm(text)
        phrases[t]?.let { return listOf(it) }
        if (t in repeat && lastScroll != null) return listOf(lastScroll)
        openPrefix.matchEntire(t)?.let { m ->
            val name = m.groupValues[1].removePrefix("تطبيق ").removePrefix("app ").trim()
            if (name.split(' ').size <= 3 && apps.find(name) != null) return listOf("open ${Observation.quote(name)}")
        }
        return null
    }
}
