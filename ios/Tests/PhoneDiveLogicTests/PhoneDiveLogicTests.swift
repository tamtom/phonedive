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

@Suite("PhoneDive Model-Specific System Prompts (iOS)")
struct ModelPromptsTests {
    @Test("All 6 model profiles produce distinct, model-tailored prompts with zero Android leakage")
    func distinctTailoredPrompts() {
        let prompts = Dictionary(uniqueKeysWithValues: ModelPromptProfile.allCases.map {
            ($0, ModelPrompts.systemPrompt(for: $0, languageMode: "en", quietAfterActions: true))
        })

        // All 6 prompts must be unique
        #expect(Set(prompts.values).count == 6)

        // Architecture-specific contracts (zero hardcoded Arabic!)
        #expect(prompts[.geminiLive]!.contains("LANGUAGE LOCK (STRICT ENGLISH"))
        #expect(prompts[.geminiLive]!.contains("[Screen #N]"))
        #expect(prompts[.geminiLive]!.contains("STALE SCREEN"))
        #expect(prompts[.openaiRealtime]!.contains("# Role & Objective"))
        #expect(prompts[.openaiRealtime]!.contains("input_image"))
        #expect(prompts[.chatgpt]!.contains("# Output Contract"))
        #expect(prompts[.deepseek]!.contains("NEVER emit `look`"))
        #expect(prompts[.geminiFlash]!.contains("NEVER wrap in ``` markdown fences"))
        #expect(prompts[.claude]!.contains("<output_contract>"))
        #expect(prompts[.claude]!.contains("Reply with the single word: ready"))

        // Zero hardcoded Arabic script in any prompt or Live tool description
        for (profile, prompt) in prompts {
            #expect(!Words.hasArabic(prompt), "iOS prompt \(profile) should not contain hardcoded Arabic")
        }
        #expect(!Words.hasArabic(ModelPrompts.listAppsDescription))

        // Zero Android-only verb leakage in any iOS prompt or Live tool description
        let androidOnly = ["playstore", "read_notifs", "volume up", "point #N", "App Drawer"]
        for (profile, prompt) in prompts {
            for forbidden in androidOnly {
                #expect(!prompt.contains(forbidden), "iOS prompt \(profile) leaked Android token: \(forbidden)")
            }
        }
        for forbidden in androidOnly {
            #expect(!ModelPrompts.runCommandsDescription.contains(forbidden))
        }
    }

    @Test("Language locks support any language (en, ar, es, fr, auto) and quietAfterActions toggle")
    func languageAndQuietToggles() {
        for profile in ModelPromptProfile.allCases {
            let en = ModelPrompts.systemPrompt(for: profile, languageMode: "en", quietAfterActions: true)
            let ar = ModelPrompts.systemPrompt(for: profile, languageMode: "ar", quietAfterActions: true)
            let es = ModelPrompts.systemPrompt(for: profile, languageMode: "es", quietAfterActions: true)
            let fr = ModelPrompts.systemPrompt(for: profile, languageMode: "fr", quietAfterActions: true)
            let auto = ModelPrompts.systemPrompt(for: profile, languageMode: "auto", quietAfterActions: true)
            #expect(Set([en, ar, es, fr, auto]).count == 5)
            #expect(es.localizedCaseInsensitiveContains("Spanish"))
            #expect(fr.localizedCaseInsensitiveContains("French"))
            #expect(ar.localizedCaseInsensitiveContains("Arabic"))
        }
        #expect(VoiceLanguages.iso639Code(for: "es-MX") == "es")
        #expect(VoiceLanguages.bcp47Locale(for: "es") == "es-ES")
        #expect(VoiceLanguages.iso639Code(for: "auto") == nil)
        #expect(VoiceLanguages.normalize(nil) == "en")
        for live in [ModelPromptProfile.geminiLive, .openaiRealtime] {
            let quiet = ModelPrompts.systemPrompt(for: live, languageMode: "en", quietAfterActions: true)
            let talk = ModelPrompts.systemPrompt(for: live, languageMode: "en", quietAfterActions: false)
            #expect(quiet != talk)
            #expect(quiet.contains("ZERO"))
            #expect(talk.contains("ONE"))
        }
    }

    @Test("Every example command embedded in turn-based iOS prompts parses cleanly via Grammar.parse")
    func allPromptExamplesParseCleanly() {
        let turnProfiles: [ModelPromptProfile] = [.chatgpt, .deepseek, .geminiFlash, .claude]
        var checked = 0
        for profile in turnProfiles {
            let text = ModelPrompts.systemPrompt(for: profile, languageMode: "ar")
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            var inExamples = false
            for line in lines {
                if line.hasPrefix("# Examples") || line.hasPrefix("EXAMPLES") || line == "<examples>" {
                    inExamples = true
                    continue
                }
                if line == "</examples>" || line.hasPrefix("Remember:") || line.hasPrefix("Output raw") {
                    inExamples = false
                    continue
                }
                guard inExamples, !line.isEmpty else { continue }
                if line.hasPrefix("Request:") || line.hasPrefix("User request:") || line.hasPrefix("Input:") || line == "Output:" {
                    continue
                }
                #expect(Grammar.parse(line) != nil, "Example line in \(profile) failed Grammar.parse: \(line)")
                checked += 1
            }
        }
        #expect(checked >= 15)
    }

    @Test("AdaptiveThinking keeps routine turns fast and escalates stuck, sparse, failed, or deep turns")
    func adaptiveThinkingPolicy() {
        // Routine turn: off for ~300ms TTFT
        #expect(!AdaptiveThinking.shouldThink(mode: "auto", turnNumber: 1, stuckCount: 0, elementCount: 14, lastLog: nil))
        #expect(!AdaptiveThinking.shouldThink(mode: "auto", turnNumber: 3, stuckCount: 0, elementCount: 8, lastLog: "open \"Almosafer\" -> opened"))

        // Escalations in auto mode
        #expect(AdaptiveThinking.shouldThink(mode: "auto", turnNumber: 2, stuckCount: 1, elementCount: 12, lastLog: nil))
        #expect(AdaptiveThinking.shouldThink(mode: "auto", turnNumber: 4, stuckCount: 0, elementCount: 12, lastLog: nil))
        #expect(AdaptiveThinking.shouldThink(mode: "auto", turnNumber: 1, stuckCount: 0, elementCount: 3, lastLog: nil))
        #expect(AdaptiveThinking.shouldThink(mode: "auto", turnNumber: 2, stuckCount: 0, elementCount: 12, lastLog: "tap #5 -> element #5 not found"))

        // Explicit overrides
        #expect(!AdaptiveThinking.shouldThink(mode: "off", turnNumber: 10, stuckCount: 3, elementCount: 0, lastLog: "failed"))
        #expect(AdaptiveThinking.shouldThink(mode: "low", turnNumber: 1, stuckCount: 0, elementCount: 30, lastLog: nil))

        // ChatGPT effort escalation never downgrades higher user choices
        #expect(AdaptiveThinking.effectiveChatGptEffort(baseEffort: "none", thinking: false) == "none")
        #expect(AdaptiveThinking.effectiveChatGptEffort(baseEffort: "none", thinking: true) == "low")
        #expect(AdaptiveThinking.effectiveChatGptEffort(baseEffort: "minimal", thinking: true) == "low")
        #expect(AdaptiveThinking.effectiveChatGptEffort(baseEffort: "medium", thinking: true) == "medium")
        #expect(AdaptiveThinking.effectiveChatGptEffort(baseEffort: "high", thinking: true) == "high")
    }
}
