import CoreGraphics
import Foundation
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
        #expect(Grammar.parse("pinch in")?.verb == "pinch")
        #expect(Grammar.parse("pinch in")?.word == "in")
        #expect(Grammar.parse("pinch 400 500 out")?.nums == [400, 500])
        #expect(Grammar.parse("zoom out")?.verb == "pinch")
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
    @Test("All 7 model profiles produce distinct, model-tailored prompts with zero Android leakage")
    func distinctTailoredPrompts() {
        let prompts = Dictionary(uniqueKeysWithValues: ModelPromptProfile.allCases.map {
            ($0, ModelPrompts.systemPrompt(for: $0, languageMode: "en", quietAfterActions: true))
        })

        // All 7 prompts must be unique
        #expect(Set(prompts.values).count == 7)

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
        #expect(prompts[.openrouter]!.contains("# Output Contract"))
        #expect(prompts[.openrouter]!.contains("# Model-Neutral Output"))
        #expect(prompts[.openrouter] != prompts[.chatgpt])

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
        let turnProfiles: [ModelPromptProfile] = [.chatgpt, .deepseek, .geminiFlash, .claude, .openrouter]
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
        // Routine turns 1..7: off for ~300ms TTFT
        #expect(!AdaptiveThinking.shouldThink(mode: "auto", turnNumber: 1, stuckCount: 0, elementCount: 14, lastLog: nil))
        #expect(!AdaptiveThinking.shouldThink(mode: "auto", turnNumber: 4, stuckCount: 0, elementCount: 8, lastLog: "open \"Almosafer\" -> opened"))

        // Escalations in auto mode
        #expect(AdaptiveThinking.shouldThink(mode: "auto", turnNumber: 2, stuckCount: 1, elementCount: 12, lastLog: nil))
        #expect(AdaptiveThinking.shouldThink(mode: "auto", turnNumber: 8, stuckCount: 0, elementCount: 12, lastLog: nil))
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


@Suite("PhoneDive 0-LLM Quick Commands")
struct QuickCommandTests {
    @Test("Matches English commands")
    func englishCommands() {
        #expect(QuickCommandMatcher.match("stop") == .stop)
        #expect(QuickCommandMatcher.match("Cancel") == .stop)
        #expect(QuickCommandMatcher.match("never mind") == .stop)
        #expect(QuickCommandMatcher.match("Wait") == .wait)
        #expect(QuickCommandMatcher.match("hold on") == .wait)
        #expect(QuickCommandMatcher.match("pause") == .wait)
        #expect(QuickCommandMatcher.match("one second") == .wait)
        #expect(QuickCommandMatcher.match("go on") == .resume)
        #expect(QuickCommandMatcher.match("Continue.") == .resume)
        #expect(QuickCommandMatcher.match("carry on") == .resume)
        #expect(QuickCommandMatcher.match("resume") == .resume)
        #expect(QuickCommandMatcher.match("be quiet") == .quiet)
        #expect(QuickCommandMatcher.match("stop talking") == .quiet)
        #expect(QuickCommandMatcher.match("mute") == .quiet)
        #expect(QuickCommandMatcher.match("silence") == .quiet)
        #expect(QuickCommandMatcher.match("talk to me") == .talk)
        #expect(QuickCommandMatcher.match("speak") == .talk)
        #expect(QuickCommandMatcher.match("unmute") == .talk)
        #expect(QuickCommandMatcher.match("voice on") == .talk)
        #expect(QuickCommandMatcher.match("home") == .home)
        #expect(QuickCommandMatcher.match("go home") == .home)
        #expect(QuickCommandMatcher.match("back") == .back)
        #expect(QuickCommandMatcher.match("go back") == .back)
        #expect(QuickCommandMatcher.match("scroll down") == .scrollDown)
        #expect(QuickCommandMatcher.match("scroll up") == .scrollUp)
        #expect(QuickCommandMatcher.match("close this app") == .closeApp)
        #expect(QuickCommandMatcher.match("close it") == .closeApp)
        #expect(QuickCommandMatcher.match("quit app") == .closeApp)
        #expect(QuickCommandMatcher.match("what are you doing") == .status)
        #expect(QuickCommandMatcher.match("what did you do") == .status)
        #expect(QuickCommandMatcher.match("status") == .status)
    }

    @Test("Matches Arabic commands, with diacritics and punctuation")
    func arabicCommands() {
        #expect(QuickCommandMatcher.match("وقف") == .stop)
        #expect(QuickCommandMatcher.match("الغي") == .stop)
        #expect(QuickCommandMatcher.match("استنى") == .wait)
        #expect(QuickCommandMatcher.match("انتظر") == .wait)
        #expect(QuickCommandMatcher.match("لحظة") == .wait)
        #expect(QuickCommandMatcher.match("كمل") == .resume)
        #expect(QuickCommandMatcher.match("استمر") == .resume)
        #expect(QuickCommandMatcher.match("اسكت") == .quiet)
        #expect(QuickCommandMatcher.match("صامت") == .quiet)
        #expect(QuickCommandMatcher.match("بدون صوت") == .quiet)
        #expect(QuickCommandMatcher.match("احكي") == .talk)
        #expect(QuickCommandMatcher.match("تحدث") == .talk)
        #expect(QuickCommandMatcher.match("الرئيسية") == .home)
        #expect(QuickCommandMatcher.match("رجوع") == .back)
        #expect(QuickCommandMatcher.match("انزل") == .scrollDown)
        #expect(QuickCommandMatcher.match("اطلع") == .scrollUp)
        #expect(QuickCommandMatcher.match("سكر التطبيق") == .closeApp)
        #expect(QuickCommandMatcher.match("اغلق التطبيق") == .closeApp)
        #expect(QuickCommandMatcher.match("شو بتعمل؟") == .status)
        #expect(QuickCommandMatcher.match("ماذا تفعل") == .status)
        #expect(QuickCommandMatcher.match("لَحْظَة") == .wait)
    }

    @Test("Never hijacks a longer task or a near miss")
    func negativeCases() {
        #expect(QuickCommandMatcher.match("open WhatsApp and wait for reply") == nil)
        #expect(QuickCommandMatcher.match("wait for the video to load then tap play") == nil)
        #expect(QuickCommandMatcher.match("stop the music") == nil)
        #expect(QuickCommandMatcher.match("go back to the home screen and open Settings") == nil)
        #expect(QuickCommandMatcher.match("scroll down to the bottom of the page") == nil)
        #expect(QuickCommandMatcher.match("close this app and open Safari") == nil)
        #expect(QuickCommandMatcher.match("send a message to Sara") == nil)
        #expect(QuickCommandMatcher.match("افتح واتساب وانتظر الرد") == nil)
        #expect(QuickCommandMatcher.match("وقف الموسيقى") == nil)
        #expect(QuickCommandMatcher.match("") == nil)
        #expect(QuickCommandMatcher.match("   ") == nil)
        #expect(QuickCommandMatcher.match("what are you doing in Settings tomorrow at five") == nil)
    }

    @Test("Allows one polite word next to a command")
    func politeWord() {
        #expect(QuickCommandMatcher.match("please stop") == .stop)
        #expect(QuickCommandMatcher.match("go home please") == .home)
        #expect(QuickCommandMatcher.match("please open Settings") == nil)
    }

    @Test("No phrase has two meanings")
    func phrasesAreUnique() {
        var seen: [String: QuickCommand] = [:]
        for entry in QuickCommandMatcher.allNormalizedPhrases {
            if let previous = seen[entry.phrase] {
                #expect(previous == entry.command, "\(entry.phrase) maps to \(previous) and \(entry.command)")
            }
            seen[entry.phrase] = entry.command
        }
        for command in QuickCommand.allCases {
            #expect(!(QuickCommandMatcher.phrases[command] ?? []).isEmpty, "\(command) has no phrases")
        }
    }
}

@Suite("PhoneDive OpenRouter Catalog")
struct OpenRouterCatalogTests {
    @Test("Presets work offline, with the default first")
    func presets() {
        #expect(OpenRouterCatalog.presets.count == 6)
        #expect(OpenRouterCatalog.presets.first?.id == "deepseek/deepseek-v4.1-flash-1214")
        #expect(OpenRouterCatalog.defaultModel == OpenRouterCatalog.presets.first?.id)
        #expect(OpenRouterCatalog.presets.allSatisfy { $0.supportsVision })
        #expect(Set(OpenRouterCatalog.presetIDs).count == 6)
        for id in ["google/gemini-2.5-flash", "openai/gpt-4o-mini", "anthropic/claude-sonnet-4",
                   "qwen/qwen2.5-vl-72b-instruct", "meta-llama/llama-4-maverick"] {
            #expect(OpenRouterCatalog.isPreset(id))
        }
    }

    @Test("Formats a concise price")
    func prices() {
        #expect(OpenRouterCatalog.priceText(0) == "Free")
        #expect(OpenRouterCatalog.priceText(0, freeText: "مجاني") == "مجاني")
        #expect(OpenRouterCatalog.priceText(0.03) == "$0.03/M")
        #expect(OpenRouterCatalog.priceText(0.003) == "$0.003/M")
        #expect(OpenRouterCatalog.priceText(2.5) == "$2.50/M")
        #expect(OpenRouterCatalog.priceText(15) == "$15/M")
        #expect(OpenRouterCatalog.priceText(nil) == nil)
    }

    @Test("Parses the live catalog, detects vision, and sorts the presets first")
    func parse() {
        let json = """
        {"data":[
          {"id":"zeta/text-only","name":"Zeta Text","context_length":8000,
           "architecture":{"input_modalities":["text"]},"pricing":{"prompt":"0.0000005"}},
          {"id":"alpha/vision-model","name":"Alpha Vision","context_length":128000,
           "architecture":{"input_modalities":["text","image"]},"pricing":{"prompt":"0.00000003"}},
          {"id":"openai/gpt-4o-mini","name":"OpenAI: GPT-4o mini","context_length":128000,
           "architecture":{"input_modalities":["text","image"]},"pricing":{"prompt":"0.00000015"}},
          {"id":"free/model:free","name":"Free One","architecture":{"input_modalities":["text"]},"pricing":{"prompt":"0"}},
          {"name":"No id"}
        ]}
        """.data(using: .utf8)!
        let models = OpenRouterCatalog.parseModels(json)
        // Six presets first, in preset order, then the rest by name.
        #expect(Array(models.prefix(6).map(\.id)) == OpenRouterCatalog.presetIDs)
        #expect(models.dropFirst(6).map(\.id) == ["alpha/vision-model", "free/model:free", "zeta/text-only"])
        let alpha = models.first { $0.id == "alpha/vision-model" }!
        #expect(alpha.supportsVision)
        #expect(alpha.contextLength == 128000)
        #expect(OpenRouterCatalog.priceText(alpha.pricingPromptPerMillion) == "$0.03/M")
        let zeta = models.first { $0.id == "zeta/text-only" }!
        #expect(!zeta.supportsVision)
        let free = models.first { $0.id == "free/model:free" }!
        #expect(free.isFree)
        // Live data replaces the preset details.
        let mini = models.first { $0.id == "openai/gpt-4o-mini" }!
        #expect(OpenRouterCatalog.priceText(mini.pricingPromptPerMillion) == "$0.15/M")
        #expect(mini.name == "GPT-4o mini")
        #expect(OpenRouterCatalog.parseModels(Data("not json".utf8)).isEmpty)
    }

    @Test("Filters by id, name, and vision")
    func filtering() {
        let models = OpenRouterCatalog.presets + [
            OpenRouterModelInfo(id: "zeta/text-only", name: "Zeta Text", supportsVision: false)
        ]
        #expect(OpenRouterCatalog.filter(models, query: "", visionOnly: true).count == 6)
        #expect(OpenRouterCatalog.filter(models, query: "", visionOnly: false).count == 7)
        #expect(OpenRouterCatalog.filter(models, query: "gemini", visionOnly: true).map(\.id) == ["google/gemini-2.5-flash"])
        #expect(OpenRouterCatalog.filter(models, query: "CLAUDE", visionOnly: true).map(\.id) == ["anthropic/claude-sonnet-4"])
        #expect(OpenRouterCatalog.filter(models, query: "zeta", visionOnly: true).isEmpty)
        #expect(OpenRouterCatalog.filter(models, query: "zeta", visionOnly: false).count == 1)
        #expect(OpenRouterCatalog.displayName(for: "openai/gpt-4o-mini", in: []) == "GPT-4o mini")
        #expect(OpenRouterCatalog.displayName(for: "my/custom", in: []) == "my/custom")
    }
}

@Suite("PhoneDive Planner Failover")
struct FailoverRunnerTests {
    struct Boom: Error {}

    @Test("Uses the primary when it works")
    func primaryWorks() async throws {
        var calls: [Int] = []
        let used = try await FailoverRunner.run(order: [0, 1, 2]) { index, flag in
            calls.append(index)
            flag.mark()
        }
        #expect(used == 0)
        #expect(calls == [0])
    }

    @Test("Retries on the next planner when the primary fails before any text")
    func failsBeforeText() async throws {
        var calls: [Int] = []
        var logged: [(Int, Int)] = []
        let used = try await FailoverRunner.run(order: [0, 1, 2], attempt: { index, flag in
            calls.append(index)
            if index < 2 { throw Boom() }
            flag.mark()
        }, onFailover: { failed, next, _ in logged.append((failed, next)) })
        #expect(used == 2)
        #expect(calls == [0, 1, 2])
        #expect(logged.map(\.0) == [0, 1])
        #expect(logged.map(\.1) == [1, 2])
    }

    @Test("Never retries after the primary emitted text")
    func failsAfterText() async {
        var calls: [Int] = []
        do {
            try await FailoverRunner.run(order: [0, 1]) { index, flag in
                calls.append(index)
                flag.mark()
                throw Boom()
            }
            Issue.record("expected an error")
        } catch {
            #expect(error is Boom)
        }
        #expect(calls == [0])
    }

    @Test("Never swallows a cancel")
    func cancelStops() async {
        var calls: [Int] = []
        do {
            try await FailoverRunner.run(order: [0, 1]) { index, _ in
                calls.append(index)
                throw CancellationError()
            }
            Issue.record("expected a cancel")
        } catch {
            #expect(error is CancellationError)
        }
        #expect(calls == [0])
        #expect(FailoverRunner.isCancellation(URLError(.cancelled)))
        #expect(!FailoverRunner.isCancellation(URLError(.timedOut)))
    }

    @Test("Throws the last error when every planner fails")
    func allFail() async {
        struct First: Error {}
        struct Last: Error {}
        do {
            try await FailoverRunner.run(order: [0, 1]) { index, _ in
                throw index == 0 ? First() as Error : Last()
            }
            Issue.record("expected an error")
        } catch {
            #expect(error is Last)
        }
    }

    @Test("Orders the candidates from a sticky start and wraps")
    func ordering() {
        #expect(FailoverRunner.order(count: 3, start: 0) == [0, 1, 2])
        #expect(FailoverRunner.order(count: 3, start: 1) == [1, 2, 0])
        #expect(FailoverRunner.order(count: 3, start: 9) == [2, 0, 1])
        #expect(FailoverRunner.order(count: 0, start: 0).isEmpty)
    }
}

@Suite("PhoneDive Dynamic Port Discovery, VPN Probe & Fault Codes")
struct LoopbackAndFaultTests {
    @Test("Orders lo0 ports first, then boot-cached, then 49152, then other hints without duplicates or lockdown")
    func portOrdering() {
        #expect(LoopbackPortFinder.valid(49152))
        #expect(LoopbackPortFinder.valid(58104))
        #expect(!LoopbackPortFinder.valid(49151))
        #expect(!LoopbackPortFinder.valid(62078))

        let hints = LoopbackPortFinder.Hints(
            adverts: [
                .init(port: 54000, local: false),
                .init(port: 58104, local: true),
                .init(port: 62078, local: true),
                .init(port: 49152, local: false),
            ],
            denied: false
        )
        let ordered = LoopbackPortFinder.order(hints, remembered: 51234)
        #expect(ordered == [58104, 51234, 49152, 54000])
    }

    @Test("Remembered port expires when boot time changes")
    func rememberedPortRespectsBootTime() {
        let suiteName = "phonedive.test.\(UUID().uuidString)"
        let store = UserDefaults(suiteName: suiteName)!
        defer { store.removePersistentDomain(forName: suiteName) }

        LoopbackPortFinder.remember(58104, store: store, boot: 1_700_000_000)
        #expect(LoopbackPortFinder.remembered(store: store, boot: 1_700_000_005) == 58104)
        #expect(LoopbackPortFinder.remembered(store: store, boot: 1_700_005_000) == nil)
    }

    @Test("VPN loopback filter excludes CLAT 192.0.0.x and PhoneDive's own 10.7.0.2")
    func otherVPNDetection() {
        #expect(!UserVPNLoopbackProbe.isOtherVPN([192, 0, 0, 2]))
        #expect(!UserVPNLoopbackProbe.isOtherVPN([10, 7, 0, 2]))
        #expect(UserVPNLoopbackProbe.isOtherVPN([198, 18, 0, 1]))
        #expect(UserVPNLoopbackProbe.isOtherVPN([100, 64, 1, 2]))
    }

    @Test("Diagnostic faults have unique stable PD codes and clean redacted reports")
    func faultCodesAndReport() {
        let all: [DiagnosticFault] = [
            .localNetwork, .pairWiFi, .pairTimeout, .pairRejected, .vpnStart,
            .cellularOnly, .controlsNotRunning, .proxyIntercept, .pairingStale,
            .deviceLocked, .devModeOff, .ddiMissing, .ddiFailed, .busyController,
            .sessionAccount, .sessionSharing, .sessionMicrophone, .sessionControls,
            .sessionService, .sessionUsageLimit
        ]
        #expect(Set(all.map(\.code)).count == all.count)
        let report = DiagnosticsReport.build(
            fault: .proxyIntercept.traced("SECRET traceback"),
            routeMode: "PhoneDive Tunnel",
            network: .wifi,
            port: 58104,
            devMode: true,
            transport: "SECRET transport",
            steps: ["0.1s connect-start", "1.2s proxy-intercept", "1.4s SECRET", "2s connected-bonjour SECRET", "SECRETs pair-start"]
        )
        #expect(report.contains("PD-32"))
        #expect(report.contains("0.1s connect-start"))
        #expect(!report.contains("SECRET"))
        #expect(report.contains("58104 (moved)"))
        #expect(report.contains("Developer Mode: on"))
    }

    @Test("Session fault classifier maps provider errors to coded one-tap fixes and strict transient retry rules")
    func sessionFaultClassificationAndPresets() {
        let limit = DiagnosticFault.classifySession(provider: "ChatGPT", message: "HTTP 429 usage limit reached")
        #expect(limit.code == 65)
        #expect(limit.fix == .switchAssistant)
        #expect(!limit.isTransient)

        let access = DiagnosticFault.classifySession(provider: "Skydive", message: "HTTP 403 account declined")
        #expect(access.code == 60)
        #expect(access.fix == .switchAssistant)
        #expect(!access.isTransient)

        let mic = DiagnosticFault.classifySession(provider: "Skydive", message: "Allow Microphone in Settings")
        #expect(mic.code == 62)
        #expect(mic.fix == .typeOnly)
        #expect(!mic.isTransient)

        let share = DiagnosticFault.classifySession(provider: "Skydive", message: "Screen sharing paused")
        #expect(share.code == 61)
        #expect(share.fix == .retry)

        let ctrl = DiagnosticFault.classifySession(provider: "Skydive", message: "Controls disconnected")
        #expect(ctrl.code == 63)
        #expect(ctrl.fix == .checkControls)

        let net = DiagnosticFault.classifySession(provider: "OpenRouter", message: "HTTP 503 upstream timeout")
        #expect(net.code == 64)
        #expect(net.isTransient)
        #expect(DiagnosticFault.controlsNotRunning.isTransient)
        #expect(!DiagnosticFault.localNetwork.isTransient)

        #expect(OpenRouterPreset.matching(modelID: OpenRouterPreset.fastest.modelID) == .fastest)
        #expect(OpenRouterPreset.matching(modelID: OpenRouterPreset.balanced.modelID) == .balanced)
        #expect(OpenRouterPreset.matching(modelID: OpenRouterPreset.careful.modelID) == .careful)
        #expect(OpenRouterPreset.matching(modelID: "custom/my-model") == nil)
    }
}

@Suite("Conversation memory")
struct ConversationMemoryTests {
    private let now = Date(timeIntervalSince1970: 1_000_000)

    private func turn(_ i: Int, text: String = "", at: Date) -> ConversationTurn {
        ConversationTurn(userText: "request \(i)\(text)", appHint: "App", summary: "open \"App\"", agentMessage: "Done", at: at)
    }

    @Test("Keeps the last 12 turns, oldest first")
    func keepsTwelve() {
        var m = ConversationMemory()
        for i in 1...20 { m.record(turn(i, at: now.addingTimeInterval(Double(i)))) }
        let block = m.promptBlock(now: now.addingTimeInterval(30))
        #expect(m.turns.count == 12)
        #expect(!block.contains("request 8\""))
        #expect(block.range(of: "request 9\"")!.lowerBound < block.range(of: "request 20\"")!.lowerBound)
    }

    @Test("Long turns stay under the size limit and the newest one stays")
    func respectsSize() {
        var m = ConversationMemory()
        for i in 1...12 {
            m.record(ConversationTurn(userText: "\(i) " + String(repeating: "u", count: 900), appHint: "App",
                                      summary: String(repeating: "a", count: 900), agentMessage: String(repeating: "s", count: 900),
                                      at: now.addingTimeInterval(Double(i))))
        }
        let block = m.promptBlock(now: now.addingTimeInterval(30))
        #expect(block.count < ConversationMemory.maxChars + 200)
        #expect(block.contains("\"12 u"))
    }

    @Test("Old turns are not used")
    func dropsOld() {
        var m = ConversationMemory()
        m.record(turn(1, at: now))
        #expect(m.promptBlock(now: now.addingTimeInterval(ConversationMemory.maxAge + 1)).isEmpty)
    }

    @Test("A Live turn grows in place, and a confirm answer stays in its turn")
    func liveTurn() {
        var m = ConversationMemory()
        var r = LiveTurnRecorder()
        r.begin(now: now)
        r.heard("install the coffee app")
        #expect(r.turn(appHint: "") == nil)
        r.did("open \"App Store\"\ntap \"Search\"")
        m.record(r.turn(appHint: "App Store")!)
        r.begin(confirmAnswer: true, now: now.addingTimeInterval(5))
        r.heard("yes")
        r.did("tap \"Get\"")
        m.record(r.turn(appHint: "App Store")!)
        #expect(m.turns.count == 1)
        #expect(m.turns[0].userText == "install the coffee app")
        #expect(m.turns[0].summary == "open \"App Store\"; tap \"Search\"; tap \"Get\"")
        r.begin(now: now.addingTimeInterval(9))
        r.heard("open it")
        r.did("tap \"Open\"")
        m.record(r.turn(appHint: "")!)
        #expect(m.turns.count == 2)
    }
}

@Suite("Requests during a task")
struct BusyRequestTests {
    @Test("The words of the user win over the setting")
    func routes() {
        #expect(BusyRequest.route("make it blue", queueByDefault: false) == BusyRequest(queue: false, text: "make it blue"))
        #expect(BusyRequest.route("make it blue", queueByDefault: true) == BusyRequest(queue: true, text: "make it blue"))
        #expect(BusyRequest.route("After that, open YouTube", queueByDefault: false) == BusyRequest(queue: true, text: "open YouTube"))
        #expect(BusyRequest.route("and then open WhatsApp", queueByDefault: false) == BusyRequest(queue: true, text: "open WhatsApp"))
        #expect(BusyRequest.route("open YouTube when you're done", queueByDefault: false) == BusyRequest(queue: true, text: "open YouTube"))
        #expect(BusyRequest.route("No, I mean the second one", queueByDefault: true) == BusyRequest(queue: false, text: "No, I mean the second one"))
        #expect(BusyRequest.route("بعدين افتح يوتيوب", queueByDefault: false) == BusyRequest(queue: true, text: "افتح يوتيوب"))
        #expect(BusyRequest.route("افتح يوتيوب لما تخلص", queueByDefault: false) == BusyRequest(queue: true, text: "افتح يوتيوب"))
        #expect(BusyRequest.route("لا، التاني", queueByDefault: true) == BusyRequest(queue: false, text: "لا، التاني"))
        #expect(BusyRequest.route("then", queueByDefault: false) == BusyRequest(queue: false, text: "then"))
        #expect(BusyRequest.route("notes app", queueByDefault: true) == BusyRequest(queue: true, text: "notes app"))
    }
}

@Suite("Native iOS UI Tree & OCR Hybrid Fusion")
struct UITreeTests {
    @Test("Decodes Rust remoteAXService JSON snapshot with roles, values, flags, and keyboard state")
    func decodesSnapshotJSON() {
        let json = """
        {
          "seq": 4,
          "arrivedMs": 8250,
          "width": 430.0,
          "height": 932.0,
          "frontApp": "Settings",
          "keyboard": false,
          "elements": [
            {
              "role": "button",
              "label": "Back",
              "x": 16.0, "y": 62.0, "w": 44.0, "h": 44.0,
              "clickable": true, "editable": false, "enabled": true, "selected": false, "focused": false,
              "flags": ["back"]
            },
            {
              "role": "search_field",
              "label": "Search",
              "value": "Wi-Fi",
              "x": 20.0, "y": 120.0, "w": 390.0, "h": 36.0,
              "clickable": true, "editable": true, "enabled": true, "selected": false, "focused": true,
              "flags": ["editable", "focused"]
            },
            {
              "role": "switch",
              "label": "Airplane Mode",
              "value": "0",
              "identifier": "AIRPLANE_SWITCH",
              "x": 20.0, "y": 480.0, "w": 390.0, "h": 48.0,
              "clickable": true, "editable": false, "enabled": true, "selected": false, "focused": false,
              "flags": ["toggle"]
            }
          ]
        }
        """
        let snap = UITreeSnapshot.decode(json: json)
        #expect(snap != nil)
        #expect(snap?.seq == 4)
        #expect(snap?.frontApp == "Settings")
        #expect(snap?.elements.count == 3)
        #expect(snap?.elements[1].role == "search_field")
        #expect(snap?.elements[1].focused == true)
        #expect(snap?.elements[2].identifier == "AIRPLANE_SWITCH")
    }

    @Test("Merges native AX UI tree with non-overlapping OCR gap-fill and rejects cross-orientation stale trees")
    func mergesAXWithOCRGapFill() {
        let snap = UITreeSnapshot(
            seq: 2,
            arrivedMs: 5000,
            width: 400,
            height: 800,
            frontApp: "Settings",
            keyboard: false,
            elements: [
                UITreeNode(role: "button", label: "Back", x: 10, y: 50, w: 40, h: 40, clickable: true, flags: ["back"]),
                UITreeNode(role: "switch", label: "Airplane Mode", value: "0", x: 20, y: 400, w: 360, h: 48, clickable: true, flags: ["toggle"])
            ]
        )
        let dupOCR = ScreenElement(
            id: 1, label: "Airplane Mode", gridX: 500, gridY: 530,
            box: CGRect(x: 0.1, y: 0.51, width: 0.4, height: 0.04), role: "text", source: .ocr
        )
        let canvasOCR = ScreenElement(
            id: 2, label: "Map Pin Cafe", gridX: 500, gridY: 850,
            box: CGRect(x: 0.35, y: 0.83, width: 0.3, height: 0.04), role: "text", source: .ocr
        )

        let merged = UITreeFusion.merge(
            snapshot: snap,
            ocrElements: [dupOCR, canvasOCR],
            imageWidth: 1200,
            imageHeight: 2400
        )
        #expect(merged.usedNativeTree == true)
        #expect(merged.appHint == "Settings")
        #expect(merged.elements.count == 3)
        #expect(merged.elements[0].id == 1)
        #expect(merged.elements[0].role == "button")
        #expect(merged.elements[0].label == "Back")
        #expect(merged.elements[0].gridX == 75)
        #expect(merged.elements[0].gridY == 88)
        #expect(merged.elements[1].role == "switch")
        #expect(merged.elements[1].value == "0")
        #expect(merged.elements[2].label == "Map Pin Cafe")
        #expect(merged.elements[2].source == .ocr)

        let obs = ScreenObservation(
            width: 1200, height: 2400, appHint: "Settings",
            elements: merged.elements, fingerprint: 1,
            imageBase64: nil, somAnnotated: false, hasNativeUITree: true, keyboard: false
        )
        let table = obs.describe()
        #expect(table.contains("#1 button \"Back\" (75,88) [back]"))
        #expect(table.contains("#2 switch \"Airplane Mode\" = \"0\" (500,530) [toggle]"))
        #expect(table.contains("#3 text \"Map Pin Cafe\" (500,850) [ocr]"))

        // Cross-orientation safety: portrait AX tree (400x800) must NOT overlay a landscape image (2400x1200).
        let mismatch = UITreeFusion.merge(
            snapshot: snap,
            ocrElements: [canvasOCR],
            imageWidth: 2400,
            imageHeight: 1200
        )
        #expect(mismatch.usedNativeTree == false)
        #expect(mismatch.elements.count == 1)
        #expect(mismatch.elements[0].label == "Map Pin Cafe")
    }

    @Test("ScreenObservation.diff detects switch toggles, field edits, keyboard changes, and app transitions")
    func diffsNativeUITreeChanges() {
        let before = ScreenObservation(
            width: 1200, height: 2400, appHint: "Settings",
            elements: [
                ScreenElement(id: 1, label: "Airplane Mode", gridX: 500, gridY: 500,
                              box: CGRect(x: 0.05, y: 0.48, width: 0.9, height: 0.05),
                              role: "switch", value: "0", clickable: true, flags: ["toggle"], source: .axTree)
            ],
            fingerprint: 11, imageBase64: nil, somAnnotated: false, hasNativeUITree: true, keyboard: false
        )
        let afterToggle = ScreenObservation(
            width: 1200, height: 2400, appHint: "Settings",
            elements: [
                ScreenElement(id: 1, label: "Airplane Mode", gridX: 500, gridY: 500,
                              box: CGRect(x: 0.05, y: 0.48, width: 0.9, height: 0.05),
                              role: "switch", value: "1", clickable: true, flags: ["toggle"], source: .axTree)
            ],
            fingerprint: 22, imageBase64: nil, somAnnotated: false, hasNativeUITree: true, keyboard: true
        )
        let d1 = ScreenObservation.diff(before, afterToggle)
        #expect(d1.contains("keyboard opened"))
        #expect(d1.contains("switch \"Airplane Mode\"=\"1\""))

        let afterApp = ScreenObservation(
            width: 1200, height: 2400, appHint: "Calculator",
            elements: [], fingerprint: 33, imageBase64: nil, somAnnotated: false, hasNativeUITree: true, keyboard: false
        )
        #expect(ScreenObservation.diff(before, afterApp).contains("app -> Calculator"))
    }
}

@Suite("PhoneDive Canvas Finger Drawing")
struct CanvasDrawingTests {
    @Test("Grammar parses stroke, circle, aliases, comma pairs and rejects malformed drawing inputs")
    func parsesDrawingGrammar() {
        let poly = Grammar.parse("stroke 350 400 380 280 460 350")
        #expect(poly?.verb == "stroke")
        #expect(poly?.nums == [350, 400, 380, 280, 460, 350])
        #expect(poly?.mutating == true)
        #expect(poly?.isDrawing == true)
        #expect(poly?.screenChanging == false)

        // Comma-separated pairs, call syntax, and aliases
        #expect(Grammar.parse("stroke 200,400 500,400")?.nums == [200, 400, 500, 400])
        #expect(Grammar.parse("sketch(200, 400, 500, 400)")?.verb == "stroke")
        #expect(Grammar.parse("draw 200 400 500 400")?.verb == "stroke")

        let circ = Grammar.parse("circle 500 420 150")
        #expect(circ?.verb == "circle")
        #expect(circ?.nums == [500, 420, 150])
        #expect(circ?.mutating == true)
        #expect(circ?.isDrawing == true)
        #expect(circ?.screenChanging == false)
        #expect(Grammar.parse("oval 500 420 160 80")?.nums == [500, 420, 160, 80])
        #expect(Grammar.parse("ellipse(500, 420, 160, 80)")?.verb == "circle")

        // Reject malformed commands
        #expect(Grammar.parse("stroke 200 400 500") == nil)
        #expect(Grammar.parse("stroke 200 400") == nil)
        #expect(Grammar.parse("stroke 200 400 500 600 please") == nil)
        #expect(Grammar.parse("circle 500 420 0") == nil)
        #expect(Grammar.parse("circle 500 420 150 -10") == nil)
        #expect(Grammar.parse("circle 500 420") == nil)
    }

    @Test("StrokeTrajectory builds round geometric circles, grid ellipses, crisp ears, and smooth tails")
    func buildsCleanDrawingTrajectories() {
        let w = 1179.0
        let h = 2556.0

        // 3-arg circle is geometrically round in pixels on a tall portrait iPhone
        let roundPlan = StrokeTrajectory.buildCircle(cx: 500, cy: 500, rx: 150, ry: nil, width: w, height: h)
        #expect(roundPlan != nil)
        let roundPts = roundPlan!.points
        #expect(roundPts.count >= 21 && roundPts.count <= 45)
        let dxRoundPx = (roundPts.map(\.nx).max()! - roundPts.map(\.nx).min()!) * w
        let dyRoundPx = (roundPts.map(\.ny).max()! - roundPts.map(\.ny).min()!) * h
        #expect(abs(dxRoundPx - dyRoundPx) < 8.0)
        #expect(roundPlan!.stepDelayMs >= 8 && roundPlan!.stepDelayMs <= 16)

        // 4-arg ellipse maps directly to 0...1000 grid spans so ears & whiskers attach cleanly
        let ovalPlan = StrokeTrajectory.buildCircle(cx: 500, cy: 500, rx: 160, ry: 80, width: w, height: h)!
        let dxOvalPx = (ovalPlan.points.map(\.nx).max()! - ovalPlan.points.map(\.nx).min()!) * w
        let dyOvalPx = (ovalPlan.points.map(\.ny).max()! - ovalPlan.points.map(\.ny).min()!) * h
        #expect(abs(dxOvalPx - (0.32 * w)) < 10.0)
        #expect(abs(dyOvalPx - (0.16 * h)) < 12.0)

        // Sharp triangular cat ear preserves the ear tip vertex and stays below Dynamic Island
        let earPlan = StrokeTrajectory.buildPolyline(gridNums: [370, 360, 390, 240, 460, 340], width: w, height: h)!
        #expect(earPlan.points.count >= 5)
        let tipY = earPlan.points.map(\.ny).min()!
        #expect(abs(tipY - 0.24) < 0.01)
        #expect(earPlan.points.allSatisfy { $0.ny >= 0.055 && $0.ny <= 0.965 })

        // Curved cat tail smoothly subdivides into intermediate points
        let tailPlan = StrokeTrajectory.buildPolyline(gridNums: [640, 660, 740, 640, 800, 580, 820, 500], width: w, height: h)!
        #expect(tailPlan.points.count >= 10 && tailPlan.points.count <= 48)
    }

    @Test("ControlReadiness stays ready during Skydive silent recovery without native PNG frames")
    func controlReadinessSkydiveVsNativePNG() {
        // Skydive mode (nativePNGPaused = true, sharingDisplay = false): ready as soon as HID session is ready even with nil frame.
        #expect(ControlReadiness.isReady(
            hasSession: true, inputReady: true, sharingDisplay: false, nativePNGPaused: true, frameAgeSeconds: nil
        ) == true)
        #expect(ControlReadiness.isReady(
            hasSession: true, inputReady: false, sharingDisplay: false, nativePNGPaused: true, frameAgeSeconds: nil
        ) == false)

        // Display sharing mode (non-Skydive) still requires at least one delivered frame, regardless of age.
        #expect(ControlReadiness.isReady(
            hasSession: true, inputReady: true, sharingDisplay: true, nativePNGPaused: true, frameAgeSeconds: nil
        ) == false)
        #expect(ControlReadiness.isReady(
            hasSession: true, inputReady: true, sharingDisplay: true, nativePNGPaused: true, frameAgeSeconds: 15.0
        ) == true)

        // Normal native PNG mode requires a fresh (< 3s) frame.
        #expect(ControlReadiness.isReady(
            hasSession: true, inputReady: true, sharingDisplay: false, nativePNGPaused: false, frameAgeSeconds: 0.4
        ) == true)
        #expect(ControlReadiness.isReady(
            hasSession: true, inputReady: true, sharingDisplay: false, nativePNGPaused: false, frameAgeSeconds: 4.0
        ) == false)
    }

    @Test("PCMFormatConverter encodes clamped little-endian Int16 samples safely")
    func pcmFormatConverterClampsAndEncodes() {
        let pcm = PCMFormatConverter.float32ToInt16LE([0.0, 1.0, -1.0, 2.5, -2.5, .nan, .infinity])
        #expect(pcm.count == 14)
        let decoded: [Int16] = stride(from: 0, to: pcm.count, by: 2).map { idx in
            let lo = UInt16(pcm[idx])
            let hi = UInt16(pcm[idx + 1]) << 8
            return Int16(bitPattern: lo | hi)
        }
        #expect(decoded == [0, 32767, -32767, 32767, -32767, 0, 0])
    }

    @Test("TypingLayout loads 115 CLDR layouts including Arabic, normalizes smart quotes, and chunks safely")
    func typingLayoutLoadsAndEncodes() {
        #expect(TypingLayout.layouts.count == 115)
        let us = TypingLayout.selected(TypingLayout.defaultID)
        #expect(us.id == "en-t-k0-osx")

        // "is:unread" -> colon uses 0x0133 (Shift + semicolon usage 0x33)
        let query = us.strokes(for: "is:unread")
        #expect(query != nil)
        #expect(query?.contains(0x0133) == true)

        // Smart punctuation normalizes cleanly before layout lookup
        let normalized = TypingLayout.plain("it\u{2019}s \u{201C}live\u{201D} \u{2014} ok\u{2026}\u{00A0}now")
        #expect(normalized == "it's \"live\" - ok... now")
        #expect(us.strokes(for: normalized) != nil)

        // Arabic CLDR layout encodes Arabic script natively over HID
        let ar = TypingLayout.selected("ar-t-k0-osx")
        #expect(ar.id == "ar-t-k0-osx")
        let arStrokes = ar.strokes(for: "مرحبا")
        #expect(arStrokes != nil && arStrokes!.count >= 5)

        // Chunking never splits graphemes and stays within maxChunkStrokes
        let longText = String(repeating: "abc ", count: 50)
        let chunks = us.chunkedStrokes(for: longText, maxChunkStrokes: 64)
        #expect(chunks != nil && chunks!.count >= 3)
        #expect(chunks!.allSatisfy { $0.count <= 64 })

        // Missing characters return nil and produce an actionable refusal naming them
        #expect(us.strokes(for: "hello 🚀") == nil)
        #expect(us.refusal("hello 🚀").contains("🚀"))

        // On-screen keyboard mode refuses HID strokes
        #expect(TypingLayout.screen.strokes(for: "abc") == nil)
    }

    @Test("ScreenPatch detects local tap changes, ignores tiny cursor blinks, and compensates vertical drags")
    func screenPatchGuardsAndDragDeadzone() {
        func makeSolidImage(width: Int, height: Int, gray: UInt8, rect: CGRect? = nil, rectGray: UInt8 = 0) -> CGImage {
            var buf = [UInt8](repeating: gray, count: width * height)
            let ctx = CGContext(
                data: &buf,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: 0
            )!
            if let r = rect {
                ctx.setFillColor(gray: CGFloat(rectGray) / 255.0, alpha: 1.0)
                ctx.fill(r)
            }
            return ctx.makeImage()!
        }

        let base = makeSolidImage(width: 400, height: 800, gray: 220)
        let same = makeSolidImage(width: 400, height: 800, gray: 220)
        // Identical screen -> delta 0 and outline does not differ
        #expect((ScreenPatch.change(base, same, x: 0.5, y: 0.5) ?? -1) == 0)
        #expect(ScreenPatch.differs(ScreenPatch.outline(base), ScreenPatch.outline(same)) == false)

        // Button region changes drastically at (0.5, 0.5) -> local delta > 34
        let changedButton = makeSolidImage(
            width: 400, height: 800, gray: 220,
            rect: CGRect(x: 140, y: 360, width: 120, height: 80), rectGray: 20
        )
        let deltaAtButton = ScreenPatch.change(base, changedButton, x: 0.5, y: 0.5) ?? 0
        let deltaFarAway = ScreenPatch.change(base, changedButton, x: 0.1, y: 0.1) ?? 999
        #expect(deltaAtButton > 34.0)
        #expect(deltaFarAway < 1.0)
        #expect(ScreenPatch.differs(ScreenPatch.outline(base), ScreenPatch.outline(changedButton)) == true)

        // Status bar change in top 7% is excluded from outline
        let statusBarOnly = makeSolidImage(
            width: 400, height: 800, gray: 220,
            rect: CGRect(x: 0, y: 760, width: 400, height: 40), rectGray: 0
        )
        #expect(ScreenPatch.differs(ScreenPatch.outline(base), ScreenPatch.outline(statusBarOnly)) == false)

        // Vertical drag deadzone compensation applies +/-0.0115 vertically and 0 horizontally
        #expect(ScreenPatch.verticalDragDeadzoneAdjustment(fromX: 0.5, fromY: 0.3, toX: 0.5, toY: 0.6) == 0.0115)
        #expect(ScreenPatch.verticalDragDeadzoneAdjustment(fromX: 0.5, fromY: 0.6, toX: 0.5, toY: 0.3) == -0.0115)
        #expect(ScreenPatch.verticalDragDeadzoneAdjustment(fromX: 0.2, fromY: 0.5, toX: 0.8, toY: 0.5) == 0)
    }

    @Test("SelfEchoFilter drops speaker echoes within expiry and admits short replies or new commands")
    func selfEchoFilterBehavior() {
        var filter = SelfEchoFilter()
        filter.recordSpoken("The battery is at eighty four percent right now", at: 100.0)
        // High-overlap echo while recent -> dropped
        #expect(filter.isEcho("battery is at eighty four percent", at: 102.0) == true)
        // Short 1-word command ("stop" / "yes") is never dropped
        #expect(filter.isEcho("stop", at: 102.0) == false)
        // Unrelated user command -> admitted
        #expect(filter.isEcho("open WhatsApp and message Omar", at: 102.0) == false)
        // After expiry window (5 + 0.5*8 = 9s -> expires at 109s) -> admitted
        #expect(filter.isEcho("battery is at eighty four percent", at: 112.0) == false)
    }

    @Test("SkydiveQuietLimit respects 120s inactivity and active sound")
    func skydiveQuietLimitChecks() {
        #expect(SkydiveQuietLimit.isOver(119.9, sound: false) == false)
        #expect(SkydiveQuietLimit.isOver(120.0, sound: false) == true)
        #expect(SkydiveQuietLimit.isOver(180.0, sound: true) == false)
    }

    @Test("OpenRouterProbeEvaluator detects 0-1000 hit, raw-pixel scale mismatch, and misses")
    func openRouterProbeVerdicts() {
        // Key 6 is at normalized x: 0.68...0.92, y: 0.52...0.62 -> center (800, 570)
        #expect(OpenRouterProbeEvaluator.evaluate(replyText: "tap 800 570", imageWidth: 471, imageHeight: 1024) == .hit)
        // Markdown backticks around command still parse cleanly
        #expect(OpenRouterProbeEvaluator.evaluate(replyText: "`tap 800 570`", imageWidth: 471, imageHeight: 1024) == .hit)
        // Raw pixel coordinates of key 6 on 471x1024 -> (377, 584): misses 0-1000, hits pixel scale!
        #expect(OpenRouterProbeEvaluator.evaluate(replyText: "tap 377 584", imageWidth: 471, imageHeight: 1024) == .wrongScalePixels)
        // Wrong key (key 1 at 200, 450)
        #expect(OpenRouterProbeEvaluator.evaluate(replyText: "tap 200 450", imageWidth: 471, imageHeight: 1024) == .missed("tap 200 450"))
        // Prose with no command
        #expect(OpenRouterProbeEvaluator.evaluate(replyText: "I see a keypad.", imageWidth: 471, imageHeight: 1024) == .missed("I see a keypad."))
    }
}

@Test func modelIDsBecomeReadableNames() {
    #expect(ModelNames.display("deepseek-flash", provider: "deepseek") == "DeepSeek Flash")
    #expect(ModelNames.display("gpt-realtime-2.1-mini", provider: "openai_realtime") == "GPT Realtime 2.1 Mini")
    #expect(ModelNames.display("sonnet", provider: "claude") == "Claude Sonnet")
    #expect(ModelNames.display("google/gemini-2.5-flash", provider: "openrouter") == "Gemini 2.5 Flash")
}
