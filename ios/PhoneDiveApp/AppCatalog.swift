import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Comprehensive iOS app catalog (50+ Apple & 3rd-party apps with Arabic & English aliases)
/// + direct AppService launcher via Rust FFI + bilingual instant Teleportation engine.
enum AppCatalog {
    struct Entry {
        let canonical: String
        let bundleID: String
        let aliases: [String]
    }

    static let entries: [Entry] = [
        // Built-in Apple apps
        Entry(canonical: "Settings", bundleID: "com.apple.Preferences", aliases: ["settings", "preferences", "الاعدادات", "الضبط"]),
        Entry(canonical: "Clock", bundleID: "com.apple.mobiletimer", aliases: ["clock", "timer", "alarm", "alarms", "الساعه", "المنبه", "المؤقت"]),
        Entry(canonical: "Calculator", bundleID: "com.apple.calculator", aliases: ["calculator", "calc", "الحاسبه", "الاله الحاسبه", "اله حاسبه"]),
        Entry(canonical: "Calendar", bundleID: "com.apple.mobilecal", aliases: ["calendar", "التقويم", "الرزنامه"]),
        Entry(canonical: "Camera", bundleID: "com.apple.camera", aliases: ["camera", "الكاميرا", "كاميرا"]),
        Entry(canonical: "Contacts", bundleID: "com.apple.MobileAddressBook", aliases: ["contacts", "جهات الاتصال", "الاسماء"]),
        Entry(canonical: "Files", bundleID: "com.apple.DocumentsApp", aliases: ["files", "الملفات"]),
        Entry(canonical: "Mail", bundleID: "com.apple.mobilemail", aliases: ["mail", "apple mail", "الايميل", "البريد"]),
        Entry(canonical: "Maps", bundleID: "com.apple.Maps", aliases: ["maps", "apple maps", "الخرائط", "خرايط ابل"]),
        Entry(canonical: "Messages", bundleID: "com.apple.MobileSMS", aliases: ["messages", "imessage", "sms", "الرسائل", "المسجات"]),
        Entry(canonical: "Music", bundleID: "com.apple.Music", aliases: ["music", "apple music", "الموسيقى"]),
        Entry(canonical: "Notes", bundleID: "com.apple.mobilenotes", aliases: ["notes", "الملاحظات", "النوتس"]),
        Entry(canonical: "Phone", bundleID: "com.apple.mobilephone", aliases: ["phone", "dialer", "الهاتف", "المكالمات"]),
        Entry(canonical: "Photos", bundleID: "com.apple.mobileslideshow", aliases: ["photos", "gallery", "الصور", "الاستوديو"]),
        Entry(canonical: "Reminders", bundleID: "com.apple.reminders", aliases: ["reminders", "التذكيرات"]),
        Entry(canonical: "Safari", bundleID: "com.apple.mobilesafari", aliases: ["safari", "browser", "سفاري", "المتصفح"]),
        Entry(canonical: "Shortcuts", bundleID: "com.apple.shortcuts", aliases: ["shortcuts", "الاختصارات"]),
        Entry(canonical: "App Store", bundleID: "com.apple.AppStore", aliases: ["app store", "appstore", "store", "اب ستور", "المتجر"]),
        Entry(canonical: "Weather", bundleID: "com.apple.weather", aliases: ["weather", "الطقس"]),
        Entry(canonical: "Voice Memos", bundleID: "com.apple.VoiceMemos", aliases: ["voice memos", "recorder", "المذكرات الصوتيه", "المسجل"]),
        Entry(canonical: "Stocks", bundleID: "com.apple.stocks", aliases: ["stocks", "الاسهم"]),
        Entry(canonical: "Translate", bundleID: "com.apple.Translate", aliases: ["translate", "الترجمه"]),
        Entry(canonical: "Health", bundleID: "com.apple.Health", aliases: ["health", "صحتي", "الصحه"]),
        Entry(canonical: "Wallet", bundleID: "com.apple.Passbook", aliases: ["wallet", "apple pay", "المحفظه"]),
        Entry(canonical: "FaceTime", bundleID: "com.apple.facetime", aliases: ["facetime", "فيس تايم"]),
        Entry(canonical: "Podcasts", bundleID: "com.apple.podcasts", aliases: ["podcasts", "بودكاست"]),
        Entry(canonical: "Books", bundleID: "com.apple.iBooks", aliases: ["books", "الكتب"]),
        Entry(canonical: "Passwords", bundleID: "com.apple.Passwords", aliases: ["passwords", "كلمات السر"]),
        Entry(canonical: "Compass", bundleID: "com.apple.compass", aliases: ["compass", "البوصله"]),
        Entry(canonical: "Measure", bundleID: "com.apple.measure", aliases: ["measure", "القياس"]),
        Entry(canonical: "Home", bundleID: "com.apple.Home", aliases: ["home", "المنزل"]),
        Entry(canonical: "Journal", bundleID: "com.apple.journal", aliases: ["journal", "اليوميات"]),

        // Popular 3rd-party iOS apps
        Entry(canonical: "WhatsApp", bundleID: "net.whatsapp.WhatsApp", aliases: ["whatsapp", "whats app", "واتساب", "واتس", "الواتس", "الواتساب"]),
        Entry(canonical: "WhatsApp Business", bundleID: "net.whatsapp.WhatsAppSMB", aliases: ["whatsapp business", "واتساب اعمال", "واتساب بزنس"]),
        Entry(canonical: "Instagram", bundleID: "com.burbn.instagram", aliases: ["instagram", "insta", "ig", "انستقرام", "انستغرام", "انستا"]),
        Entry(canonical: "YouTube", bundleID: "com.google.ios.youtube", aliases: ["youtube", "yt", "يوتيوب", "اليوتيوب"]),
        Entry(canonical: "Spotify", bundleID: "com.spotify.client", aliases: ["spotify", "سبوتيفاي"]),
        Entry(canonical: "X", bundleID: "com.atebits.Tweetie2", aliases: ["x", "twitter", "تويتر", "اكس"]),
        Entry(canonical: "Telegram", bundleID: "ph.telegra.Telegraph", aliases: ["telegram", "تليجرام", "تيليجرام", "تلغرام"]),
        Entry(canonical: "ChatGPT", bundleID: "com.openai.chat", aliases: ["chatgpt", "chat gpt", "شات جي بي تي", "تشات جي بي تي"]),
        Entry(canonical: "Claude", bundleID: "com.anthropic.claude", aliases: ["claude", "كلود"]),
        Entry(canonical: "Gemini", bundleID: "com.google.Gemini", aliases: ["gemini", "جيمناي"]),
        Entry(canonical: "Chrome", bundleID: "com.google.chrome.ios", aliases: ["chrome", "google chrome", "كروم", "جوجل كروم"]),
        Entry(canonical: "Google Maps", bundleID: "com.google.Maps", aliases: ["google maps", "خرايط جوجل", "خرائط جوجل", "خرائط قوقل", "جوجل مابس"]),
        Entry(canonical: "Gmail", bundleID: "com.google.Gmail", aliases: ["gmail", "جيميل"]),
        Entry(canonical: "TikTok", bundleID: "com.zhiliaoapp.musically", aliases: ["tiktok", "tik tok", "تيك توك", "تيكتوك"]),
        Entry(canonical: "Snapchat", bundleID: "com.toyopagroup.picaboo", aliases: ["snapchat", "snap", "سناب", "سناب شات"]),
        Entry(canonical: "LinkedIn", bundleID: "com.linkedin.LinkedIn", aliases: ["linkedin", "لينكد ان", "لينكدان"]),
        Entry(canonical: "Uber", bundleID: "com.ubercab.UberClient", aliases: ["uber", "اوبر"]),
        Entry(canonical: "Careem", bundleID: "com.careem.acma", aliases: ["careem", "كريم"]),
        Entry(canonical: "Talabat", bundleID: "com.talabat.talabat", aliases: ["talabat", "طلبات"]),
        Entry(canonical: "Slack", bundleID: "com.tinyspeck.chatlyio", aliases: ["slack", "سلاك"]),
        Entry(canonical: "Discord", bundleID: "com.hammerandchisel.discord", aliases: ["discord", "ديسكورد"]),
        Entry(canonical: "Notion", bundleID: "notion.id", aliases: ["notion", "نوشن"]),
        Entry(canonical: "Netflix", bundleID: "com.netflix.Netflix", aliases: ["netflix", "نتفلكس"]),
        Entry(canonical: "Amazon", bundleID: "com.amazon.Amazon", aliases: ["amazon", "امازون"]),
        Entry(canonical: "Facebook", bundleID: "com.facebook.Facebook", aliases: ["facebook", "fb", "فيسبوك", "فيس بوك"]),
        Entry(canonical: "Messenger", bundleID: "com.facebook.Messenger", aliases: ["messenger", "مسنجر", "ماسنجر"]),
        Entry(canonical: "Threads", bundleID: "com.burbn.barcelona", aliases: ["threads", "ثريدز"]),
        Entry(canonical: "CapCut", bundleID: "com.lemon.lvoverseas", aliases: ["capcut", "كاب كت"]),
        Entry(canonical: "Google", bundleID: "com.google.GoogleMobile", aliases: ["google", "جوجل", "قوقل"]),
        Entry(canonical: "Google Drive", bundleID: "com.google.Drive", aliases: ["google drive", "drive", "درايف", "جوجل درايف"]),
        Entry(canonical: "Zoom", bundleID: "us.zoom.videomeetings", aliases: ["zoom", "زوم"])
    ]

    /// Popular regional (MENA/Jordan/Gulf) & global app names mapped from Arabic/phonetic spellings
    /// to their exact canonical App Store/Spotlight spelling (without guessing unverified bundle IDs).
    static let searchAliases: [(canonical: String, aliases: [String])] = [
        ("Almosafer", ["almosafer", "al mosafer", "almusafer", "al musafer", "almosafir", "almusafir", "mosafer", "musafer", "المسافر", "مسافر", "ال مسافر"]),
        ("Booking", ["booking", "booking.com", "بوكينج", "بوكينق", "بوكنج"]),
        ("Airbnb", ["airbnb", "air bnb", "اير بي ان بي", "ايربي ان بي"]),
        ("Noon", ["noon", "نون"]),
        ("HungerStation", ["hungerstation", "hunger station", "هنقرستيشن", "هنجرستيشن", "هنقر ستيشن"]),
        ("Jahez", ["jahez", "jahiz", "جاهز"]),
        ("Tamara", ["tamara", "تمارا"]),
        ("Tabby", ["tabby", "تابي"]),
        ("inDrive", ["indrive", "in drive", "ان درايف", "اندرايف"]),
        ("Waze", ["waze", "ويز"]),
        ("Emirates", ["emirates", "fly emirates", "طيران الامارات", "الامارات"]),
        ("Royal Jordanian", ["royal jordanian", "الملكيه", "الملكيه الاردنيه"]),
        ("flynas", ["flynas", "fly nas", "طيران ناس", "فلاي ناس"]),
        ("Saudia", ["saudia", "الخطوط السعوديه", "السعوديه"]),
        ("Aramex", ["aramex", "ارامكس"]),
        ("Zain", ["zain", "زين"]),
        ("Orange", ["orange", "اورانج", "اورنج"]),
        ("Umniah", ["umniah", "امنيه"]),
        ("Arab Bank", ["arab bank", "البنك العربي", "العربي"]),
        ("Bank al Etihad", ["bank al etihad", "etihad", "بنك الاتحاد", "الاتحاد"]),
        ("AlRajhi", ["alrajhi", "al rajhi", "الراجحي", "مصرف الراجحي"]),
        ("stc pay", ["stc pay", "stcpay", "اس تي سي باي"]),
        ("Tawakkalna", ["tawakkalna", "توكلنا"]),
        ("Absher", ["absher", "ابشر"]),
        ("Sanad", ["sanad", "سند"]),
        ("OpenSooq", ["opensooq", "open sooq", "السوق المفتوح", "اوبن سوق"]),
        ("Talabat", ["talabat", "talbat", "طلبات"]),
        ("Careem", ["careem", "karim", "كريم"]),
        ("Uber", ["uber", "اوبر"])
    ]

    /// Phonetic skeleton normalizing Arabic-to-English transliteration differences (`o/u`, `i/e`, `k/c/q`, `ph/f`, spaces).
    static func phoneticKey(_ raw: String) -> String {
        let s = Words.norm(raw)
            .replacingOccurrences(of: "ph", with: "f")
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "_", with: "")
        var out = ""
        out.reserveCapacity(s.count)
        var prev: Character? = nil
        for ch in s {
            let mapped: Character
            switch ch {
            case "u": mapped = "o"
            case "e", "y": mapped = "i"
            case "c", "q": mapped = "k"
            case "z": mapped = "s"
            default: mapped = ch
            }
            if mapped != prev {
                out.append(mapped)
                prev = mapped
            }
        }
        return out
    }

    static func editDistance(_ a: String, _ b: String) -> Int {
        let s = Array(a), t = Array(b)
        if s.isEmpty { return t.count }
        if t.isEmpty { return s.count }
        var prev = Array(0...t.count)
        var curr = Array(repeating: 0, count: t.count + 1)
        for i in 1...s.count {
            curr[0] = i
            for j in 1...t.count {
                let cost = s[i - 1] == t[j - 1] ? 0 : 1
                curr[j] = min(prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + cost)
            }
            swap(&prev, &curr)
        }
        return prev[t.count]
    }

    private static func fuzzyMatches(_ query: String, _ target: String) -> Bool {
        let nq = Words.norm(query)
        let nt = Words.norm(target)
        guard !nq.isEmpty, !nt.isEmpty else { return false }
        if nq == nt { return true }
        let pq = phoneticKey(nq), pt = phoneticKey(nt)
        if pq == pt { return true }
        if pq.count >= 4 && pt.count >= 4 {
            let dist = editDistance(pq, pt)
            let maxDist = pq.count >= 7 ? 2 : 1
            if dist <= maxDist { return true }
        }
        return false
    }

    struct InstalledApp: Sendable, Hashable {
        let name: String
        let bundleID: String
    }

    /// General Arabic <-> English consonant-skeleton + concept-word + token-overlap matcher
    /// (e.g. "بن العميد" -> "Al Ameed Coffee", "قهوة ديمتريز" -> "Dimitri's Coffee", "المسافر" -> "Almosafer").
    struct BilingualScore {
        let totalPoints: Int
        let distinctiveMatches: Int
        let distinctiveTotal: Int
        let matchedQueryTokens: Int
        let totalQueryTokens: Int
        let appTokenCount: Int

        var isConfident: Bool {
            guard totalQueryTokens > 0, distinctiveTotal > 0, distinctiveMatches > 0 else { return false }
            let ratio = Double(distinctiveMatches) / Double(distinctiveTotal)
            return ratio >= 0.65 && totalPoints >= 3
        }
    }

    private static let wrapperPrefixes = ["تطبيق ", "برنامج ", "ابلكيشن ", "اب ", "the ", "app ", "application "]
    private static let wrapperSuffixes = [" تطبيق", " برنامج", " app", " application"]
    private static let stopTokens: Set<String> = ["of", "the", "for", "and", "in", "by", "my", "on", "to", "في", "من", "على"]

    private static let categorySynonyms: [String: Set<String>] = [
        "بن": ["coffee", "cafe", "roastery", "beans"],
        "قهوه": ["coffee", "cafe", "roastery"],
        "كوفي": ["coffee", "cafe"],
        "كافيه": ["cafe", "coffee"],
        "بنك": ["bank", "banking"],
        "مصرف": ["bank", "banking"],
        "طيران": ["airlines", "airways", "air", "fly", "flights"],
        "خطوط": ["airlines", "airways", "air"],
        "توصيل": ["delivery", "express"],
        "مطعم": ["restaurant", "food", "eat"],
        "مطاعم": ["restaurant", "food", "eat"],
        "صيدليه": ["pharmacy", "med", "pharma"],
        "سوق": ["market", "store", "shop", "sooq", "souq", "mall"],
        "متجر": ["store", "shop", "market", "mall"],
        "كاش": ["cash", "pay", "wallet"],
        "باي": ["pay", "wallet"],
        "محفظه": ["wallet", "pay"],
        "دفع": ["pay", "payment"],
        "موبايل": ["mobile"],
        "جوال": ["mobile"],
        "بزنس": ["business"],
        "اعمال": ["business"],
        "سفر": ["travel", "flights", "trip"],
        "رحلات": ["flights", "travel", "trip"],
        "اخبار": ["news"],
        "طقس": ["weather"],
        "رياضه": ["sports", "sport"],
        "كوره": ["football", "soccer", "sport"],
        "سياره": ["car", "ride", "drive"],
        "تاكسي": ["taxi", "ride", "cab"],
        "صحه": ["health", "medical"],
        "طبي": ["medical", "clinic", "health"],
        "بيت": ["house", "home", "beit"],
        "البيت": ["house", "home", "beit"],
        "ماء": ["water"],
        "مياه": ["water"],
        "قران": ["quran"],
        "القران": ["quran"],
        "صلاه": ["prayer", "salat"],
        "اذان": ["athan", "azan", "prayer"],
        "coffee": ["coffee", "cafe"],
        "cafe": ["cafe", "coffee"],
        "bank": ["bank", "banking"],
        "airlines": ["airlines", "airways", "air", "fly"],
        "pharmacy": ["pharmacy", "pharma"],
        "store": ["store", "shop", "market"],
        "delivery": ["delivery", "express"],
        "mobile": ["mobile"],
        "business": ["business"]
    ]

    private static let distinctiveSynonyms: [String: Set<String>] = [
        "اردن": ["jordan", "jordanian", "jo"],
        "الاردن": ["jordan", "jordanian", "jo"],
        "اردني": ["jordanian", "jordan"],
        "الاردني": ["jordanian", "jordan"],
        "اردنيه": ["jordanian", "jordan"],
        "الاردنيه": ["jordanian", "jordan"],
        "سعودي": ["saudi", "saudia", "ksa"],
        "السعودي": ["saudi", "saudia", "ksa"],
        "السعوديه": ["saudia", "saudi", "ksa"],
        "امارات": ["emirates", "uae"],
        "الامارات": ["emirates", "uae"],
        "عربي": ["arab", "arabi", "arabic"],
        "العربي": ["arab", "arabi", "arabic"],
        "العربيه": ["arab", "arabic", "arabi"],
        "اسلامي": ["islamic"],
        "الاسلامي": ["islamic"],
        "الاسلاميه": ["islamic"],
        "ملكي": ["royal"],
        "الملكيه": ["royal"],
        "وطني": ["national", "watani"],
        "الوطني": ["national", "watani"],
        "تجاري": ["commercial", "tijari"],
        "التجاري": ["commercial", "tijari"],
        "اسكان": ["housing", "iskan"],
        "الاسكان": ["housing", "iskan"],
        "اتحاد": ["etihad", "union"],
        "الاتحاد": ["etihad", "union"],
        "مفتوح": ["open"],
        "المفتوح": ["open"],
        "السوق": ["sooq", "souq", "market"]
    ]

    static func stripWrappers(_ norm: String) -> String {
        var s = norm.trimmingCharacters(in: .whitespacesAndNewlines)
        var changed = true
        while changed {
            changed = false
            for p in wrapperPrefixes where s.hasPrefix(p) {
                s = String(s.dropFirst(p.count)).trimmingCharacters(in: .whitespaces)
                changed = true
            }
            for suf in wrapperSuffixes where s.hasSuffix(suf) {
                s = String(s.dropLast(suf.count)).trimmingCharacters(in: .whitespaces)
                changed = true
            }
        }
        return s
    }

    static func consonantSkeleton(_ rawWord: String) -> String {
        let w = Words.norm(rawWord).replacingOccurrences(of: " ", with: "")
        guard !w.isEmpty else { return "" }
        let pre: String
        if Words.hasArabic(w) {
            pre = w
        } else {
            pre = w
                .replacingOccurrences(of: "tion", with: "xn")
                .replacingOccurrences(of: "sion", with: "xn")
                .replacingOccurrences(of: "sh", with: "x")
                .replacingOccurrences(of: "ch", with: "x")
                .replacingOccurrences(of: "kh", with: "k")
                .replacingOccurrences(of: "gh", with: "j")
                .replacingOccurrences(of: "ph", with: "f")
                .replacingOccurrences(of: "th", with: "t")
                .replacingOccurrences(of: "ck", with: "k")
                .replacingOccurrences(of: "qu", with: "k")
                .replacingOccurrences(of: "wh", with: "w")
        }
        var dedup: [Character] = []
        dedup.reserveCapacity(pre.count)
        for ch in pre where dedup.last != ch { dedup.append(ch) }
        guard let first = dedup.first else { return "" }
        var out = ""
        out.reserveCapacity(dedup.count)
        if "aeiouاع".contains(first) { out.append("A") }
        for (i, ch) in dedup.enumerated() {
            if i == dedup.count - 1 && dedup.count >= 3 && (ch == "h" || ch == "ه") { continue }
            switch ch {
            case "ب", "b", "p": out.append("b")
            case "ت", "ط", "ث", "t": out.append("t")
            case "ج", "غ", "g", "j": out.append("j")
            case "ح", "ه", "h": out.append("h")
            case "خ", "ك", "ق", "c", "k", "q": out.append("k")
            case "د", "ذ", "ض", "ظ", "d": out.append("d")
            case "ر", "r": out.append("r")
            case "ز", "س", "ص", "s", "z": out.append("s")
            case "ش", "x": out.append("x")
            case "ف", "f", "v": out.append("f")
            case "ل", "l": out.append("l")
            case "م", "m": out.append("m")
            case "ن", "n": out.append("n")
            case "0"..."9": out.append(ch)
            default: break
            }
        }
        return out
    }

    private struct TokenRepr {
        let raw: String
        let isGeneric: Bool
        let words: Set<String>
        let skeletons: Set<String>
    }

    private static func tokenizeBilingual(_ text: String) -> [TokenRepr] {
        let rawParts = stripWrappers(Words.norm(text)).split(separator: " ").map(String.init)
        guard !rawParts.isEmpty else { return [] }
        var merged: [String] = []
        for p in rawParts {
            if p == "s", let last = merged.last, !Words.hasArabic(last) {
                merged[merged.count - 1] = last + "s"
            } else {
                merged.append(p)
            }
        }
        var out: [TokenRepr] = []
        var i = 0
        while i < merged.count {
            let cur = merged[i]
            if stopTokens.contains(cur) { i += 1; continue }
            if (cur == "al" || cur == "el" || cur == "ال") && i + 1 < merged.count {
                let next = merged[i + 1]
                out.append(buildTokenRepr(raw: cur + next, bare: next, hasArticle: true))
                i += 2
                continue
            }
            let arArticle = Words.hasArabic(cur) && cur.hasPrefix("ال") && cur.count >= 4
            let enArticle = !Words.hasArabic(cur) && (cur.hasPrefix("al") || cur.hasPrefix("el")) && cur.count >= 5
            let bare = (arArticle || enArticle) ? String(cur.dropFirst(2)) : nil
            out.append(buildTokenRepr(raw: cur, bare: bare, hasArticle: arArticle || enArticle))
            i += 1
        }
        return out
    }

    private static func buildTokenRepr(raw: String, bare: String?, hasArticle: Bool) -> TokenRepr {
        let isGeneric = categorySynonyms[raw] != nil || (bare != nil && categorySynonyms[bare!] != nil)
        var words: Set<String> = [raw]
        if let bare { words.insert(bare) }
        if let s = categorySynonyms[raw] { words.formUnion(s) }
        if let bare, let s = categorySynonyms[bare] { words.formUnion(s) }
        if let s = distinctiveSynonyms[raw] { words.formUnion(s) }
        if let bare, let s = distinctiveSynonyms[bare] { words.formUnion(s) }

        var skels: Set<String> = []
        if hasArticle, let bare {
            let bs = consonantSkeleton(bare)
            if !bs.isEmpty { skels.insert(bs); skels.insert("l" + bs) }
        } else {
            let sk = consonantSkeleton(raw)
            if !sk.isEmpty { skels.insert(sk) }
        }
        return TokenRepr(raw: raw, isGeneric: isGeneric, words: words, skeletons: skels)
    }

    private static func tokenSimilarity(_ q: TokenRepr, _ a: TokenRepr) -> Int {
        if !q.words.isDisjoint(with: a.words) { return q.isGeneric ? 1 : 3 }
        for qs in q.skeletons where qs.count >= 3 {
            for as_ in a.skeletons where as_.count >= 3 {
                if qs == as_ { return q.isGeneric ? 1 : 3 }
                let minLen = min(qs.count, as_.count)
                if minLen >= 4 && (qs.hasPrefix(as_) || as_.hasPrefix(qs)) { return q.isGeneric ? 1 : 2 }
                if minLen >= 5 {
                    let maxD = minLen >= 7 ? 2 : 1
                    if editDistance(qs, as_) <= maxD { return q.isGeneric ? 1 : 2 }
                }
            }
        }
        return 0
    }

    static func scoreBilingual(query: String, appLabel: String) -> BilingualScore {
        let qTokens = tokenizeBilingual(query)
        let aTokens = tokenizeBilingual(appLabel)
        guard !qTokens.isEmpty, !aTokens.isEmpty else {
            return BilingualScore(totalPoints: 0, distinctiveMatches: 0, distinctiveTotal: 0, matchedQueryTokens: 0, totalQueryTokens: qTokens.count, appTokenCount: aTokens.count)
        }
        let fullQ = consonantSkeleton(stripWrappers(Words.norm(query)).replacingOccurrences(of: " ", with: ""))
        let fullA = consonantSkeleton(stripWrappers(Words.norm(appLabel)).replacingOccurrences(of: " ", with: ""))
        var totalPoints = 0
        var distinctiveMatches = 0
        var distinctiveTotal = 0
        var matchedQueryTokens = 0
        for qt in qTokens {
            if !qt.isGeneric { distinctiveTotal += 1 }
            var best = 0
            for at in aTokens {
                let s = tokenSimilarity(qt, at)
                if s > best { best = s }
            }
            if best > 0 {
                totalPoints += best
                matchedQueryTokens += 1
                if !qt.isGeneric { distinctiveMatches += 1 }
            }
        }
        if fullQ.count >= 4 && fullA.count >= 4 {
            let maxD = min(fullQ.count, fullA.count) >= 7 ? 2 : 1
            if fullQ == fullA {
                totalPoints += 4
                if distinctiveMatches == 0 && distinctiveTotal > 0 { distinctiveMatches = distinctiveTotal }
                if matchedQueryTokens == 0 { matchedQueryTokens = qTokens.count }
            } else if editDistance(fullQ, fullA) <= maxD {
                totalPoints += 3
                if distinctiveMatches == 0 && distinctiveTotal > 0 { distinctiveMatches = distinctiveTotal }
                if matchedQueryTokens == 0 { matchedQueryTokens = qTokens.count }
            }
        }
        return BilingualScore(
            totalPoints: totalPoints,
            distinctiveMatches: distinctiveMatches,
            distinctiveTotal: distinctiveTotal,
            matchedQueryTokens: matchedQueryTokens,
            totalQueryTokens: qTokens.count,
            appTokenCount: aTokens.count
        )
    }

    static func resolveBundleID(for spokenName: String, installedApps: [InstalledApp] = []) -> String? {
        let trimmed = spokenName.trimmingCharacters(in: .whitespacesAndNewlines)
        // Allow direct bundle IDs like "com.apple.Maps"
        if trimmed.contains(".") && !trimmed.contains(" ") { return trimmed }
        let normRaw = stripWrappers(Words.norm(trimmed))
        let canon = canonicalSearchName(for: normRaw)
        let normCanon = stripWrappers(Words.norm(canon))
        guard !normRaw.isEmpty else { return nil }

        // 1. Prefer REAL installed apps queried directly from this iPhone via CoreDevice AppServiceClient!
        if !installedApps.isEmpty {
            let candidates = Array(Set([normRaw, normCanon])).filter { !$0.isEmpty }
            if let exact = installedApps.first(where: { app in
                let na = Words.norm(app.name)
                return candidates.contains(na) || candidates.contains(na.replacingOccurrences(of: " ", with: ""))
            }) {
                return exact.bundleID
            }
            if let fuzzy = installedApps.first(where: { app in
                candidates.contains(where: { fuzzyMatches($0, app.name) })
            }) {
                return fuzzy.bundleID
            }
            if let partial = installedApps.first(where: { app in
                let na = Words.norm(app.name)
                let nb = app.bundleID.lowercased()
                return candidates.contains(where: { q in
                    (q.count >= 3 && (na.contains(q) || nb.contains(q.replacingOccurrences(of: " ", with: ""))))
                        || (na.count >= 4 && q.contains(na))
                })
            }) {
                return partial.bundleID
            }
            // General Arabic <-> English consonant-skeleton + concept-word match against REAL installed apps!
            var bestApp: (BilingualScore, InstalledApp)? = nil
            for app in installedApps {
                for q in candidates {
                    let sc = scoreBilingual(query: q, appLabel: app.name)
                    guard sc.isConfident else { continue }
                    let better = bestApp == nil
                        || sc.distinctiveMatches > bestApp!.0.distinctiveMatches
                        || (sc.distinctiveMatches == bestApp!.0.distinctiveMatches && sc.totalPoints > bestApp!.0.totalPoints)
                        || (sc.distinctiveMatches == bestApp!.0.distinctiveMatches && sc.totalPoints == bestApp!.0.totalPoints && sc.appTokenCount < bestApp!.0.appTokenCount)
                        || (sc.distinctiveMatches == bestApp!.0.distinctiveMatches && sc.totalPoints == bestApp!.0.totalPoints && sc.appTokenCount == bestApp!.0.appTokenCount && app.name.count < bestApp!.1.name.count)
                    if better { bestApp = (sc, app) }
                }
            }
            if let bestApp { return bestApp.1.bundleID }
        }

        // 2. Built-in known Apple + popular 3rd-party bundle ID catalog
        if let exact = entries.first(where: { Words.norm($0.canonical) == normRaw || $0.aliases.contains(normRaw) }) {
            return exact.bundleID
        }
        if let fuzzy = entries.first(where: {
            fuzzyMatches(normRaw, $0.canonical) || $0.aliases.contains(where: { fuzzyMatches(normRaw, $0) })
        }) {
            return fuzzy.bundleID
        }
        if normRaw.count >= 3, let partial = entries.first(where: {
            Words.norm($0.canonical).contains(normRaw) || $0.aliases.contains(where: { $0.count >= 3 && ($0.contains(normRaw) || normRaw.contains($0)) })
        }) {
            return partial.bundleID
        }
        return nil
    }

    /// Maps Arabic or phonetically misspelled app names (e.g. "المسافر", "Almusafer", "Al Mosafer")
    /// to their canonical App Store / Spotlight spelling ("Almosafer") before typing into Spotlight.
    static func canonicalSearchName(for spokenName: String) -> String {
        let trimmed = spokenName.trimmingCharacters(in: .whitespacesAndNewlines)
        let norm = Words.norm(trimmed)
        guard !norm.isEmpty else { return trimmed }
        if let entry = entries.first(where: {
            Words.norm($0.canonical) == norm || $0.aliases.contains(norm)
                || fuzzyMatches(norm, $0.canonical) || $0.aliases.contains(where: { fuzzyMatches(norm, $0) })
        }) {
            return entry.canonical
        }
        if let alias = searchAliases.first(where: {
            Words.norm($0.canonical) == norm || $0.aliases.contains(norm)
                || fuzzyMatches(norm, $0.canonical) || $0.aliases.contains(where: { fuzzyMatches(norm, $0) })
        }) {
            return alias.canonical
        }
        return trimmed
    }

    /// Searches REAL installed iPhone apps (when available) + known catalog spellings for the `list_apps` tool.
    static func searchNames(query: String, installedApps: [InstalledApp] = [], limit: Int = 20) -> [String] {
        let sourceNames: [String] = !installedApps.isEmpty
            ? Array(Set(installedApps.map(\.name))).sorted()
            : Array(Set(entries.map(\.canonical) + searchAliases.map(\.canonical))).sorted()
        let q = stripWrappers(Words.norm(query))
        guard !q.isEmpty else { return Array(sourceNames.prefix(limit)) }
        let canon = canonicalSearchName(for: q)
        let normCanon = stripWrappers(Words.norm(canon))
        let pkQ = phoneticKey(normCanon.isEmpty ? q : normCanon)
        var scored: [(Int, String)] = []
        for name in sourceNames {
            let nn = Words.norm(name)
            let bi = scoreBilingual(query: q, appLabel: name)
            if name.caseInsensitiveCompare(canon) == .orderedSame || nn == q || nn == normCanon {
                scored.append((0, name))
            } else if nn.hasPrefix(q) || nn.contains(q) || (!normCanon.isEmpty && nn.contains(normCanon)) {
                scored.append((1, name))
            } else if bi.isConfident {
                scored.append((2 - min(1, bi.distinctiveMatches / 2), name))
            } else if fuzzyMatches(q, name) || (!normCanon.isEmpty && fuzzyMatches(normCanon, name)) {
                scored.append((2, name))
            } else if bi.totalPoints >= 2 {
                scored.append((3, name))
            } else {
                let d = editDistance(pkQ, phoneticKey(name))
                if d <= 3 { scored.append((4 + d, name)) }
                else if bi.totalPoints >= 1 { scored.append((8, name)) }
            }
        }
        return scored.sorted { $0.0 < $1.0 || ($0.0 == $1.0 && $0.1 < $1.1) }.prefix(limit).map(\.1)
    }

    /// Formats a rich `list_apps` tool response, falling back to ALL installed iPhone apps when query has 0 direct hits.
    static func formatListResponse(query: String, installedApps: [InstalledApp], limit: Int = 25) -> String {
        let matches = searchNames(query: query, installedApps: installedApps, limit: limit)
        let srcLabel = installedApps.isEmpty ? "Known apps" : "Installed apps on this iPhone (\(installedApps.count) total)"
        if !matches.isEmpty {
            return "\(srcLabel): \(matches.joined(separator: ", ")). Use `open \"ExactName\"`."
        }
        if !installedApps.isEmpty {
            let all = Array(Set(installedApps.map(\.name))).sorted().prefix(80)
            return "No direct match for \"\(query)\". All installed apps on this iPhone (\(installedApps.count) total): \(all.joined(separator: ", ")). Pick the matching app and call `open \"ExactName\"`."
        }
        let canon = query.isEmpty ? "" : canonicalSearchName(for: query)
        return "No match for \"\(query)\" in \(srcLabel). Try calling `open \"\(canon.isEmpty ? query : canon)\"` directly."
    }
}

#if canImport(UIKit)
/// Calls our upgraded Rust `phonedive_launch_bundle` & `phonedive_installed_apps_copy` FFI over the active paired AppService channel.
@MainActor
final class PairedLauncher {
    private var pendingID: UInt64?

    var isAvailable: Bool { phonedive_launch_available() }

    func refreshInstalledApps() {
        _ = phonedive_refresh_apps()
    }

    /// Reads the REAL user-visible installed iOS apps list cached from `AppServiceClient::list_apps`.
    func installedApps() -> [AppCatalog.InstalledApp] {
        guard phonedive_launch_available() else { return [] }
        let needed = phonedive_installed_apps_copy(nil, 0)
        guard needed > 0 else { return [] }
        var buf = [UInt8](repeating: 0, count: Int(needed))
        let copied = buf.withUnsafeMutableBufferPointer { ptr -> Int32 in
            guard let base = ptr.baseAddress else { return -1 }
            return phonedive_installed_apps_copy(base, ptr.count)
        }
        guard copied > 0, let raw = String(bytes: buf.prefix(Int(copied)), encoding: .utf8) else { return [] }
        var apps: [AppCatalog.InstalledApp] = []
        for line in raw.split(separator: "\n") {
            let parts = line.split(separator: "\t", maxSplits: 1)
            if parts.count == 2 {
                apps.append(AppCatalog.InstalledApp(name: String(parts[0]), bundleID: String(parts[1])))
            }
        }
        return apps
    }

    func cancel() {
        if let id = pendingID { _ = phonedive_launch_poll(id, true) }
        pendingID = nil
    }

    func launch(bundleID: String) async -> (ok: Bool, note: String) {
        guard phonedive_launch_available() else {
            return (false, "AppService unavailable (connect phone control first)")
        }
        let id = bundleID.withCString { phonedive_launch_bundle($0) }
        guard id != 0 else { return (false, "launch rejected for \(bundleID)") }
        pendingID = id
        defer {
            if pendingID == id { cancel() }
        }
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(2500))
        while pendingID == id {
            if Task.isCancelled { return (false, "cancelled") }
            switch phonedive_launch_poll(id, false) {
            case 1:
                let ms = phonedive_launch_ms(id, true)
                return (true, "launched \(bundleID)\(ms >= 0 ? " in \(ms)ms" : "")")
            case -2: return (false, "AppService not ready")
            case -3: return (false, "iOS rejected launch of \(bundleID)")
            case -4: return (false, "launch timed out")
            case 0:
                if ContinuousClock.now >= deadline { return (false, "launch timed out") }
                try? await Task.sleep(for: .milliseconds(15))
            default:
                return (false, "launch expired")
            }
        }
        return (false, "cancelled")
    }
}

/// Instant bilingual iOS URL-scheme & direct-app Teleportation engine (0 LLM calls, 0.1–0.4s!).
enum Teleport {
    struct Match {
        let cmdLine: String
        let completesTask: Bool
    }

    private static let settingsAliases: [String: String] = [
        "wifi": "wifi", "wi fi": "wifi", "الواي فاي": "wifi", "واي فاي": "wifi", "النت": "wifi", "الانترنت": "wifi",
        "bluetooth": "bluetooth", "بلوتوث": "bluetooth", "البلوتوث": "bluetooth",
        "display": "display", "screen": "display", "الشاشه": "display", "العرض": "display", "السطوع": "display",
        "sound": "sound", "audio": "sound", "volume": "sound", "الصوت": "sound", "النغمات": "sound",
        "battery": "battery", "البطاريه": "battery", "بطاريه": "battery",
        "storage": "storage", "التخزين": "storage", "المساحه": "storage",
        "notifications": "notifications", "الاشعارات": "notifications",
        "location": "location", "gps": "location", "الموقع": "location",
        "language": "language", "اللغه": "language",
        "keyboard": "keyboard", "الكيبورد": "keyboard", "لوحه المفاتيح": "keyboard",
        "accessibility": "accessibility", "امكانيه الوصول": "accessibility",
        "vpn": "vpn", "developer": "developer", "المطور": "developer",
        "about": "about", "about phone": "about", "حول الهاتف": "about", "عن الهاتف": "about"
    ]

    static let settingsURLs: [String: String] = [
        "settings": "App-prefs:",
        "wifi": "App-prefs:WIFI",
        "bluetooth": "App-prefs:Bluetooth",
        "display": "App-prefs:DISPLAY",
        "sound": "App-prefs:Sounds",
        "battery": "App-prefs:BATTERY_USAGE",
        "storage": "App-prefs:General&path=STORAGE_MGMT",
        "notifications": "App-prefs:NOTIFICATIONS_ID",
        "location": "App-prefs:Privacy&path=LOCATION",
        "language": "App-prefs:General&path=INTERNATIONAL",
        "keyboard": "App-prefs:General&path=Keyboard",
        "accessibility": "App-prefs:ACCESSIBILITY",
        "vpn": "App-prefs:General&path=VPN",
        "developer": "App-prefs:Privacy&path=DEVELOPER_MODE",
        "about": "App-prefs:General&path=About"
    ]

    private static let trailingExtra = try! NSRegularExpression(
        pattern: #"(?i)\b(and then|then tap|then open|then play|then click|and play|and message|and send|and tell)\b|وبعدين|وشغل|وابعت|وابعث|واكبس|واختار|وقلي|واقرأ"#
    )

    static func quote(_ s: String) -> String {
        "\"\(s.replacingOccurrences(of: "\"", with: "\\\""))\""
    }

    static func matchInstant(_ rawText: String, installedApps: [AppCatalog.InstalledApp] = []) -> Match? {
        let norm = Words.norm(LocalTools.arabicDigitsToLatin(rawText))
        let hasExtra = trailingExtra.firstMatch(in: norm, range: NSRange(norm.startIndex..., in: norm)) != nil

        // Settings
        for prefix in ["open ", "go to ", "show ", "افتح اعدادات ", "افتح ضبط ", "روح على اعدادات ", "فوت على اعدادات "] {
            if norm.hasPrefix(prefix) {
                var rest = String(norm.dropFirst(prefix.count))
                if rest.hasSuffix(" settings") { rest = String(rest.dropLast(" settings".count)) }
                if rest.hasPrefix("settings ") { rest = String(rest.dropFirst("settings ".count)) }
                if let page = settingsAliases[rest.trimmingCharacters(in: .whitespaces)] {
                    return Match(cmdLine: "settings \(quote(page))", completesTask: true)
                }
            }
        }

        guard !hasExtra else { return nil }

        // Direct "open <App>" with zero extra steps
        for prefix in ["open ", "launch ", "افتح ", "افتحلي ", "افتح لي ", "شغل ", "شغللي "] {
            if norm.hasPrefix(prefix) {
                let candidate = AppCatalog.stripWrappers(String(norm.dropFirst(prefix.count)))
                if !candidate.contains(" and ") && !candidate.contains(" و") && AppCatalog.resolveBundleID(for: candidate, installedApps: installedApps) != nil {
                    return Match(cmdLine: "open \(quote(candidate))", completesTask: true)
                }
            }
        }

        // Navigate
        for prefix in ["navigate to ", "directions to ", "take me to ", "وديني على ", "وصلني على ", "خذني على ", "طريق "] {
            if norm.hasPrefix(prefix) {
                let q = String(norm.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                if q.count >= 2 { return Match(cmdLine: "navigate \(quote(q))", completesTask: true) }
            }
        }

        // YouTube search
        for prefix in ["open youtube and search for ", "open youtube and search ", "search youtube for ", "افتح يوتيوب وابحث عن ", "افتح اليوتيوب وابحث عن ", "ابحث في يوتيوب عن ", "دور في يوتيوب عن "] {
            if norm.hasPrefix(prefix) {
                let q = String(norm.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                if !q.isEmpty { return Match(cmdLine: "yt \(quote(q))", completesTask: true) }
            }
        }

        // Maps search
        for prefix in ["open maps and search for ", "open maps and search ", "open google maps and search for ", "search maps for ", "افتح الخرائط وابحث عن ", "افتح خرايط جوجل وابحث عن "] {
            if norm.hasPrefix(prefix) {
                let q = String(norm.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                if !q.isEmpty { return Match(cmdLine: "maps \(quote(q))", completesTask: true) }
            }
        }

        // App Store search
        for prefix in ["open app store and search for ", "search app store for ", "افتح اب ستور وابحث عن ", "افتح المتجر وابحث عن "] {
            if norm.hasPrefix(prefix) {
                let q = String(norm.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                if !q.isEmpty { return Match(cmdLine: "appstore \(quote(q))", completesTask: true) }
            }
        }

        // Web search
        for prefix in ["google ", "search google for ", "open safari and search for ", "افتح سفاري وابحث عن ", "ابحث في جوجل عن "] {
            if norm.hasPrefix(prefix) {
                let q = String(norm.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                if !q.isEmpty { return Match(cmdLine: "websearch \(quote(q))", completesTask: true) }
            }
        }

        return nil
    }

    /// Detect early "Open X and ..." while the user is still speaking (mirrors Android early-open).
    static func matchEarlyOpen(_ partial: String, installedApps: [AppCatalog.InstalledApp] = []) -> String? {
        let norm = Words.norm(partial)
        for prefix in ["open ", "launch ", "افتح ", "افتحلي ", "شغل "] {
            guard norm.hasPrefix(prefix) else { continue }
            let rest = String(norm.dropFirst(prefix.count))
            for sep in [" and ", " then ", " و", " وبعدين "] {
                if let r = rest.range(of: sep) {
                    let appName = AppCatalog.stripWrappers(String(rest[..<r.lowerBound]))
                    if let bundle = AppCatalog.resolveBundleID(for: appName, installedApps: installedApps) { return bundle }
                }
            }
        }
        return nil
    }

    /// Taps "Open" on the iOS prompt "PhoneDive wants to open …". Set by PhoneController.
    @MainActor static var confirmOpenPrompt: (@MainActor @Sendable () async -> Bool)?

    @MainActor
    static func openURL(_ raw: String) async -> Bool {
        guard let url = URL(string: raw) else { return false }
        // iOS opens a link only for the app in front. PhoneDive is in the background during most tasks.
        guard UIApplication.shared.applicationState == .active else { return false }
        guard let confirm = confirmOpenPrompt else {
            return await UIApplication.shared.open(url, options: [:])
        }
        // iOS can ask "PhoneDive wants to open …", and the open then waits for an answer.
        // PhoneDive taps "Open" itself, because the user already asked for this action.
        // The open never blocks the agent: after 5 s, it counts as failed.
        let box = OpenResult()
        let opened = Task { @MainActor in box.value = await UIApplication.shared.open(url, options: [:]) }
        let watcher = Task { @MainActor in _ = await confirm() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while box.value == nil && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
        watcher.cancel()
        _ = opened
        return box.value ?? false
    }

    @MainActor private final class OpenResult { var value: Bool? }

    @MainActor
    static func executeTeleport(_ cmd: Cmd, launcher: PairedLauncher) async -> (ok: Bool, note: String)? {
        let enc: (String) -> String = { $0.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? $0 }
        switch cmd.verb {
        case "settings":
            let page = (cmd.text ?? "settings").lowercased()
            if let scheme = settingsURLs[page], await openURL(scheme) {
                return (true, "opened \(page) settings")
            }
            return await launcher.launch(bundleID: "com.apple.Preferences")
        case "maps":
            let q = cmd.text ?? ""
            if await openURL("comgooglemaps://?q=\(enc(q))") {
                return (true, "searched Maps for \(q)")
            }
            if await openURL("maps://?q=\(enc(q))") {
                return (true, "searched Maps for \(q)")
            }
            return await launcher.launch(bundleID: "com.apple.Maps")
        case "navigate":
            let q = cmd.text ?? ""
            if await openURL("comgooglemaps://?daddr=\(enc(q))&directionsmode=driving") {
                return (true, "navigating to \(q)")
            }
            if await openURL("maps://?daddr=\(enc(q))&dirflg=d") {
                return (true, "navigating to \(q)")
            }
            return await launcher.launch(bundleID: "com.apple.Maps")
        case "yt":
            let q = cmd.text ?? ""
            if await openURL("youtube://results?search_query=\(enc(q))") {
                return (true, "searched YouTube for \(q)")
            }
            if await openURL("https://www.youtube.com/results?search_query=\(enc(q))") {
                return (true, "searched YouTube for \(q)")
            }
            return await launcher.launch(bundleID: "com.google.ios.youtube")
        case "appstore", "playstore":
            let q = cmd.text ?? ""
            if await openURL("itms-apps://search.itunes.apple.com/WebObjects/MZSearch.woa/wa/search?media=software&term=\(enc(q))") {
                return (true, "searched App Store for \(q)")
            }
            let launched = await launcher.launch(bundleID: "com.apple.AppStore")
            if launched.ok {
                return (true, "opened the App Store. The search link does not work from the background: tap the Search tab, then type \"\(q)\"")
            }
            return (false, "the App Store search link works only while PhoneDive is in front. Do this instead: open \"App Store\", tap the Search tab, type \"\(q)\", enter")
        case "websearch":
            let q = cmd.text ?? ""
            let ok = await openURL("https://www.google.com/search?q=\(enc(q))")
            return (ok, ok ? "searched Google for \(q)" : "could not open Safari search")
        case "shortcut":
            let name = cmd.text ?? ""
            let ok = await openURL("shortcuts://run-shortcut?name=\(enc(name))")
            return (ok, ok ? "ran Shortcut \(name)" : "could not run Shortcut \(name)")
        case "url":
            let u = cmd.text ?? ""
            let ok = await openURL(u)
            return (ok, ok ? "opened \(u)" : "could not open \(u)")
        case "sms":
            let num = (cmd.text ?? "").filter { $0.isNumber || $0 == "+" }
            let body = cmd.word ?? ""
            var raw = "sms:\(num)"
            if !body.isEmpty { raw += "&body=\(enc(body))" }
            let ok = await openURL(raw)
            return (ok, ok ? "opened Messages draft for \(cmd.text ?? "")" : "could not open Messages")
        case "mail":
            let to = (cmd.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            var params: [String] = []
            if let subj = cmd.word, !subj.isEmpty { params.append("subject=\(enc(subj))") }
            if let body = cmd.extra, !body.isEmpty { params.append("body=\(enc(body))") }
            let qs = params.isEmpty ? "" : "?\(params.joined(separator: "&"))"
            let ok = await openURL("mailto:\(to)\(qs)")
            return (ok, ok ? "opened Mail draft" : "could not open Mail")
        case "call":
            let num = (cmd.text ?? "").filter { $0.isNumber || $0 == "+" }
            guard !num.isEmpty else { return (false, "call requires a phone number") }
            let ok = await openURL("tel:\(num)")
            return (ok, ok ? "dialing \(num)" : "could not open Phone dialer")
        default:
            return nil
        }
    }
}
#endif
