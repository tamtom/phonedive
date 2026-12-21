import Testing
@testable import PhoneDiveLogic

@Suite("PhoneDive Command Grammar")
struct CommandGrammarTests {
    @Test("Parses deterministic tools, named targets, and aliases")
    func parsesValidCommands() {
        #expect(Grammar.parse("tap \"Send\"")?.verb == "tap")
        #expect(Grammar.parse("tap \"Send\"")?.text == "Send")
        #expect(Grammar.parse("tap #3")?.ref == 3)
        #expect(Grammar.parse("tap 500 300")?.nums == [500, 300])
        #expect(Grammar.parse("tap Settings")?.text == "Settings")
        #expect(Grammar.parse("long \"مرحبا\"")?.text == "مرحبا")
        #expect(Grammar.parse("double \"Like\"")?.text == "Like")
        #expect(Grammar.parse("open \"WhatsApp\" -> \"Chats\"")?.word == "Chats")
        #expect(Grammar.parse("open App Store")?.text == "App Store")
        #expect(Grammar.parse("appsearch \"Almosafer\" -> \"Riyadh\"")?.word == "Riyadh")
        #expect(Grammar.parse("appsearch Almosafer -> Riyadh")?.word == "Riyadh")
        #expect(Grammar.parse("search \"Dubai hotels\"")?.text == "Dubai hotels")
        #expect(Grammar.parse("type \"hello world\" -> \"Search\"")?.word == "Search")
        #expect(Grammar.parse("replace \"Almosafer\" #2")?.ref == 2)
        #expect(Grammar.parse("type_enter \"Amman flights\" -> \"Search\"")?.verb == "type_enter")
        #expect(Grammar.parse("scroll_until \"Privacy\" down")?.word == "down")
        #expect(Grammar.parse("wait_for \"Results\" 5000")?.nums == [5000])
        #expect(Grammar.parse("whatsapp \"+962791234567\" \"مرحبا\"")?.word == "مرحبا")
        #expect(Grammar.parse("mail \"a@b.com\" \"Hi\" \"Body\"")?.extra == "Body")
        #expect(Grammar.parse("call \"+962791234567\"")?.text == "+962791234567")
        #expect(Grammar.parse("set_clip \"123456\"")?.text == "123456")
        #expect(Grammar.parse("hide_keyboard")?.verb == "hide_keyboard")
        #expect(Grammar.parse("device_info")?.verb == "device_info")
        #expect(Grammar.parse("status")?.verb == "device_info")
        #expect(Grammar.parse("list_apps \"المسافر\"")?.text == "المسافر")
        #expect(Grammar.parse("list_apps")?.text == "")
        #expect(Grammar.parse("find \"Battery\" up")?.verb == "scroll_until")
        #expect(Grammar.parse("rewrite \"Fixed\" #3")?.verb == "replace")
        #expect(Grammar.parse("email \"a@b.com\" \"Subj\"")?.verb == "mail")
        #expect(Grammar.parse("back")?.verb == "back")
    }

    @Test("Rejects natural-language prose and trailing garbage")
    func rejectsProse() {
        #expect(Grammar.parse("open WhatsApp and send hi") == nil)
        #expect(Grammar.parse("open \"WhatsApp\" and say hello") == nil)
        #expect(Grammar.parse("open Almosafer to book a flight") == nil)
        #expect(Grammar.parse("tap the blue button please") == nil)
        #expect(Grammar.parse("tap #3 then type hello") == nil)
        #expect(Grammar.parse("back to the home screen") == nil)
        #expect(Grammar.parse("scroll down until you see it") == nil)
        #expect(Grammar.parse("type hello and press enter") == nil)
        #expect(Grammar.parse("call +962791234567 and tell him hi") == nil)
        #expect(Grammar.parse("appsearch Almosafer") == nil)
    }
}

@Suite("PhoneDive Bilingual Arabic-English App Matching")
struct BilingualAppMatchingTests {
    private let installed: [AppCatalog.InstalledApp] = [
        "Al Ameed Coffee", "Starbucks Coffee", "Caribou Coffee", "Dimitri's Coffee",
        "Almosafer", "Shawarmer", "Bank of Jordan", "Jordan Islamic Bank", "Bank al Etihad",
        "Arab Bank", "Zain Cash", "Carrefour", "McDonald's", "Mrsool", "Jahez", "Shahid",
        "Dukkan", "CapCut", "Media", "Phone", "PhoneDive", "HungerStation", "AlRajhi"
    ].map { AppCatalog.InstalledApp(name: $0, bundleID: "id.\($0)") }

    @Test("Matches Arabic spoken brand names to real English installed apps")
    func matchesArabicBrands() {
        #expect(AppCatalog.resolveBundleID(for: "بن العميد", installedApps: installed) == "id.Al Ameed Coffee")
        #expect(AppCatalog.resolveBundleID(for: "تطبيق بن العميد", installedApps: installed) == "id.Al Ameed Coffee")
        #expect(AppCatalog.resolveBundleID(for: "العميد", installedApps: installed) == "id.Al Ameed Coffee")
        #expect(AppCatalog.resolveBundleID(for: "قهوة العميد", installedApps: installed) == "id.Al Ameed Coffee")
        #expect(AppCatalog.resolveBundleID(for: "قهوة ديمتريز", installedApps: installed) == "id.Dimitri's Coffee")
        #expect(AppCatalog.resolveBundleID(for: "كاريبو كوفي", installedApps: installed) == "id.Caribou Coffee")
        #expect(AppCatalog.resolveBundleID(for: "ستاربكس", installedApps: installed) == "id.Starbucks Coffee")
        #expect(AppCatalog.resolveBundleID(for: "تطبيق المسافر", installedApps: installed) == "id.Almosafer")
        #expect(AppCatalog.resolveBundleID(for: "شاورمر", installedApps: installed) == "id.Shawarmer")
        #expect(AppCatalog.resolveBundleID(for: "بنك الاردن", installedApps: installed) == "id.Bank of Jordan")
        #expect(AppCatalog.resolveBundleID(for: "البنك الاسلامي الاردني", installedApps: installed) == "id.Jordan Islamic Bank")
        #expect(AppCatalog.resolveBundleID(for: "بنك الاتحاد", installedApps: installed) == "id.Bank al Etihad")
        #expect(AppCatalog.resolveBundleID(for: "البنك العربي", installedApps: installed) == "id.Arab Bank")
        #expect(AppCatalog.resolveBundleID(for: "زين كاش", installedApps: installed) == "id.Zain Cash")
        #expect(AppCatalog.resolveBundleID(for: "كارفور", installedApps: installed) == "id.Carrefour")
        #expect(AppCatalog.resolveBundleID(for: "ماكدونالدز", installedApps: installed) == "id.McDonald's")
        #expect(AppCatalog.resolveBundleID(for: "مرسول", installedApps: installed) == "id.Mrsool")
        #expect(AppCatalog.resolveBundleID(for: "جاهز", installedApps: installed) == "id.Jahez")
        #expect(AppCatalog.resolveBundleID(for: "شاهد", installedApps: installed) == "id.Shahid")
        #expect(AppCatalog.resolveBundleID(for: "دكان", installedApps: installed) == "id.Dukkan")
        #expect(AppCatalog.resolveBundleID(for: "كاب كات", installedApps: installed) == "id.CapCut")
        #expect(AppCatalog.resolveBundleID(for: "هنقرستيشن", installedApps: installed) == "id.HungerStation")
        #expect(AppCatalog.resolveBundleID(for: "الراجحي", installedApps: installed) == "id.AlRajhi")
    }

    @Test("Never false-matches different brands on generic category word or consonant collision")
    func preventsFalseMatches() {
        let withoutAmeed = installed.filter { $0.name != "Al Ameed Coffee" }
        #expect(AppCatalog.resolveBundleID(for: "بن العميد", installedApps: withoutAmeed) == nil)
        #expect(AppCatalog.resolveBundleID(for: "العميد", installedApps: withoutAmeed) == nil)
    }

    @Test("list_apps falls back to full installed list when query has zero direct hits")
    func listAppsFallbackReturnsInstalledApps() {
        let resp = AppCatalog.formatListResponse(query: "تطبيق عشوائي غير موجود", installedApps: installed, limit: 25)
        #expect(resp.contains("Al Ameed Coffee"))
        #expect(resp.contains("All installed apps"))
    }
}
