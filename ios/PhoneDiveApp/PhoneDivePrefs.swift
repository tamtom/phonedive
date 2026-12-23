import Foundation
import Observation
import Security

public enum AIProvider: String, CaseIterable, Identifiable, Codable, Sendable {
    case skydive = "skydive"
    case geminiLive = "gemini_live"
    case openaiRealtime = "openai_realtime"
    case chatgpt = "chatgpt"
    case deepseek = "deepseek"
    case geminiFlash = "gemini_flash"
    case claude = "claude"
    case openrouter = "openrouter"

    public var id: String { rawValue }

    public var isLive: Bool {
        self == .skydive || self == .geminiLive || self == .openaiRealtime
    }

    public var displayName: String {
        switch self {
        case .skydive: return "Skydive"
        case .geminiLive: return "Gemini Live"
        case .openaiRealtime: return "OpenAI Realtime"
        case .chatgpt: return "ChatGPT"
        case .deepseek: return "DeepSeek"
        case .geminiFlash: return "Gemini Flash"
        case .claude: return "Claude Bridge"
        case .openrouter: return "OpenRouter"
        }
    }

    public var subtitle: String {
        L10n.t("provider.subtitle.\(rawValue)")
    }
}

public enum MicMode: String, CaseIterable, Identifiable, Sendable {
    case smart = "smart"
    case live = "live"
    case type = "type"

    public var id: String { rawValue }

    public var title: String { L10n.t("mic.\(rawValue).title") }

    public var hint: String { L10n.t("mic.\(rawValue).hint") }
}

public enum TtsMode: String, CaseIterable, Identifiable, Sendable {
    case off = "off"
    case neural = "neural"
    case gemini = "gemini_tts"
    case system = "system"

    public var id: String { rawValue }

    public var title: String { L10n.t("tts.\(rawValue).title") }
}

public enum ThinkingMode: String, CaseIterable, Identifiable, Sendable {
    case auto = "auto"
    case off = "off"
    case low = "low"

    public var id: String { rawValue }

    public var title: String { L10n.t("thinking.\(rawValue).title") }

    public var hint: String { L10n.t("thinking.\(rawValue).hint") }
}

/// What a new request does while a task runs.
public enum BusyMode: String, CaseIterable, Identifiable, Sendable {
    case steer = "steer"
    case queue = "queue"

    public var id: String { rawValue }

    public var title: String { L10n.t("busy.\(rawValue).title") }

    public var hint: String { L10n.t("busy.\(rawValue).hint") }
}

public enum SttEngine: String, CaseIterable, Identifiable, Sendable {
    case gemini = "gemini"
    case apple = "apple"

    public var id: String { rawValue }

    public var title: String { L10n.t("stt.\(rawValue).title") }
}

/// Encrypted Keychain + UserDefaults preferences, mirroring Android `Prefs.kt` 1-to-1.
@MainActor
@Observable
final class PhoneDivePrefs {
    private let defaults = UserDefaults.standard
    private let keychainService = "app.phonedive.secrets"

    var provider: AIProvider {
        didSet { defaults.set(provider.rawValue, forKey: "provider") }
    }
    var shareDisplay: Bool {
        didSet { defaults.set(shareDisplay, forKey: "share_display") }
    }
    var geminiLiveReasoning: String {
        didSet { defaults.set(geminiLiveReasoning, forKey: "gemini_live_reasoning") }
    }
    var geminiLiveModel: String {
        didSet { defaults.set(geminiLiveModel, forKey: "gemini_live_model") }
    }
    var geminiFlashModel: String {
        didSet { defaults.set(geminiFlashModel, forKey: "gemini_flash_model") }
    }
    var geminiTtsModel: String {
        didSet { defaults.set(geminiTtsModel, forKey: "gemini_tts_model") }
    }
    var geminiVoice: String {
        didSet { defaults.set(geminiVoice, forKey: "gemini_voice") }
    }
    var openaiRealtimeModel: String {
        didSet { defaults.set(openaiRealtimeModel, forKey: "openai_realtime_model") }
    }
    var openaiVoice: String {
        didSet { defaults.set(openaiVoice, forKey: "openai_voice") }
    }
    /// Adaptive reasoning mode for turn-based planners (DeepSeek, Gemini Flash, ChatGPT): `.auto`, `.off`, `.low`.
    var busyMode: BusyMode {
        didSet { defaults.set(busyMode.rawValue, forKey: "while_busy") }
    }
    var thinkingMode: ThinkingMode {
        didSet { defaults.set(thinkingMode.rawValue, forKey: "thinking_mode") }
    }
    /// Screenshot mode for turn-based providers: "auto" (OCR-first, image only when sparse/stuck/visual), "always", or "never".
    var screenshotsMode: String {
        didSet { defaults.set(screenshotsMode, forKey: "screenshots_mode") }
    }
    var chatGptModel: String {
        didSet { defaults.set(chatGptModel, forKey: "chatgpt_model") }
    }
    var chatGptModelsCache: [String] {
        didSet { defaults.set(chatGptModelsCache.joined(separator: ","), forKey: "chatgpt_models_cache") }
    }
    /// The model list from the last sign-in or refresh.
    var chatGptModels: [ChatGptModelInfo] {
        didSet { defaults.set(try? JSONEncoder().encode(chatGptModels), forKey: "chatgpt_models_json") }
    }
    /// The reasoning level that the user chose for each model id.
    var chatGptEfforts: [String: String] {
        didSet { defaults.set(chatGptEfforts, forKey: "chatgpt_efforts") }
    }

    /// The reasoning levels that a model accepts.
    func chatGptAllowedEfforts(_ model: String) -> [String] {
        let info = chatGptModels.first { $0.id == model }
        if let efforts = info?.efforts, !efforts.isEmpty { return efforts }
        return ChatGptModelInfo.standardEfforts
    }

    /// The reasoning level to send: the user's choice if the model supports it, else the fastest supported level (`none`/`minimal`/`low`) for Skydive-like responsiveness.
    func chatGptEffectiveEffort(_ model: String) -> String {
        let allowed = chatGptAllowedEfforts(model)
        if let chosen = chatGptEfforts[model], allowed.contains(chosen) { return chosen }
        for fast in ["none", "minimal", "low"] where allowed.contains(fast) { return fast }
        if let def = chatGptModels.first(where: { $0.id == model })?.defaultEffort, allowed.contains(def) { return def }
        return allowed[0]
    }
    var deepseekModel: String {
        didSet { defaults.set(deepseekModel, forKey: "deepseek_model") }
    }
    var claudeModel: String {
        didSet { defaults.set(claudeModel, forKey: "claude_model") }
    }
    var claudeEffort: String {
        didSet { defaults.set(claudeEffort, forKey: "claude_effort") }
    }
    var bridgeUrl: String {
        didSet { defaults.set(bridgeUrl, forKey: "bridge_url") }
    }
    /// The main OpenRouter model id (`vendor/model`).
    var openrouterModel: String {
        didSet { defaults.set(openrouterModel, forKey: "openrouter_model") }
    }
    /// The optional OpenRouter model for a failover turn. An empty string means none.
    var openrouterBackupModel: String {
        didSet { defaults.set(openrouterBackupModel, forKey: "openrouter_backup_model") }
    }
    /// The model list from the last live refresh of the OpenRouter catalog.
    var openrouterModels: [OpenRouterModelInfo] {
        didSet { defaults.set(try? JSONEncoder().encode(openrouterModels), forKey: "openrouter_models_json") }
    }
    /// The provider for a failover turn: `"auto"`, `"off"`, or the raw value of a turn-based provider.
    var backupProvider: String {
        didSet { defaults.set(backupProvider, forKey: "backup_provider") }
    }

    // Voice & Speech
    var micMode: MicMode {
        didSet { defaults.set(micMode.rawValue, forKey: "mic_mode") }
    }
    var followUpSeconds: Int {
        didSet { defaults.set(followUpSeconds, forKey: "follow_up_sec") }
    }
    var languages: String {
        didSet { defaults.set(languages, forKey: "languages") }
    }
    /// The language of the interface. English is the default.
    var appLanguage: AppLanguage {
        didSet { defaults.set(appLanguage.rawValue, forKey: L10n.languageKey) }
    }
    /// The language of the audio input and of the AI replies: `"en"` (default), `"auto"`, or any BCP-47 code such as `"es"` or `"sv-SE"`.
    var languageMode: String {
        didSet {
            let normalized = VoiceLanguages.normalize(languageMode)
            if normalized != languageMode { languageMode = normalized; return }
            defaults.set(languageMode, forKey: "language_mode")
        }
    }
    /// The locale for speech recognition when the language is `auto`.
    var primaryLanguage: String { languageList.first ?? "en-US" }
    var sttEngine: SttEngine {
        didSet { defaults.set(sttEngine.rawValue, forKey: "stt_engine") }
    }
    var sttModel: String {
        didSet { defaults.set(sttModel, forKey: "stt_model") }
    }
    var pauseMs: Int {
        didSet { defaults.set(pauseMs, forKey: "pause_ms") }
    }
    var ttsMode: TtsMode {
        didSet { defaults.set(ttsMode.rawValue, forKey: "tts_mode") }
    }
    /// True (default): keep the Skydive microphone open while speaking replies so you can interrupt.
    /// False: pause the Skydive microphone during speaker playback + 250 ms echo tail.
    var listenWhileSpeaking: Bool {
        didSet { defaults.set(listenWhileSpeaking, forKey: "listen_while_speaking") }
    }
    /// Idle disconnect seconds for Gemini Live (45s default, or 600s = 10 min with silence keep-alive).
    /// Gemini Live: true = no speech after a phone action (speak only for a question).
    var quietAfterActions: Bool {
        didSet { defaults.set(quietAfterActions, forKey: "quiet_after_actions") }
    }
    var liveIdleDisconnectSeconds: Int {
        didSet { defaults.set(liveIdleDisconnectSeconds, forKey: "live_idle_sec") }
    }

    // Vision & Capabilities
    /// Always-on native iOS Accessibility UI Tree (`remoteAXService`) with seamless OCR fallback.
    var uiTreeEnabled: Bool {
        didSet { defaults.set(uiTreeEnabled, forKey: "ui_tree_enabled") }
    }
    var setOfMarks: Bool {
        didSet { defaults.set(setOfMarks, forKey: "set_of_marks") }
    }
    var teleportEnabled: Bool {
        didSet { defaults.set(teleportEnabled, forKey: "teleport") }
    }
    var macroReplayEnabled: Bool {
        didSet { defaults.set(macroReplayEnabled, forKey: "macro_replay") }
    }
    var phoneBrainEnabled: Bool {
        didSet { defaults.set(phoneBrainEnabled, forKey: "phone_brain") }
    }
    var useEmbeddedTunnel: Bool {
        didSet { defaults.set(useEmbeddedTunnel, forKey: "use_embedded_tunnel") }
    }
    var vpnPeerIP: String {
        didSet { defaults.set(vpnPeerIP, forKey: "vpn_peer_ip") }
    }
    /// Active iOS hardware keyboard layout ID for native HID typing (115 CLDR layouts + "screen").
    var keyboardLayoutID: String {
        didSet { defaults.set(keyboardLayoutID, forKey: TypingLayout.preference) }
    }
    /// True (default): automatically end a silent open Skydive session after 2 minutes of inactivity.
    var quietAutoEnd: Bool {
        didSet { defaults.set(quietAutoEnd, forKey: "quiet_auto_end") }
    }
    /// False (default): Stop Session also shuts down the local loopback tunnel so the iOS VPN badge disappears.
    var keepTunnelWhenStopped: Bool {
        didSet { defaults.set(keepTunnelWhenStopped, forKey: "keep_tunnel_stopped") }
    }
    /// Optional 0-tap startup: auto-start listening as soon as PhoneDive opens (when already paired).
    var autoStartOnOpen: Bool {
        didSet { defaults.set(autoStartOnOpen, forKey: "auto_start_open") }
    }
    /// Hides the 1-time post-setup Control Center / Action Button tip card once dismissed.
    var dismissedShortcutTip: Bool {
        didSet { defaults.set(dismissedShortcutTip, forKey: "dismissed_shortcut_tip") }
    }

    // ChatGPT SIWC metadata
    var chatGptHostId: String {
        didSet { defaults.set(chatGptHostId, forKey: "cg_host") }
    }
    var chatGptClientId: String? {
        didSet { defaults.set(chatGptClientId, forKey: "cg_client") }
    }
    var chatGptPendingClient: String? {
        didSet { defaults.set(chatGptPendingClient, forKey: "cg_pending_client") }
    }
    var chatGptSubjectHash: String? {
        didSet { defaults.set(chatGptSubjectHash, forKey: "cg_subject") }
    }
    var chatGptExpiresAt: TimeInterval {
        didSet { defaults.set(chatGptExpiresAt, forKey: "cg_exp") }
    }

    // Skydive (ChatGPT Realtime WebRTC) metadata
    var skydiveAccountId: String? {
        didSet { defaults.set(skydiveAccountId, forKey: "sd_acct") }
    }
    var skydiveExpiresAt: TimeInterval {
        didSet { defaults.set(skydiveExpiresAt, forKey: "sd_exp") }
    }

    // Keychain-backed secrets
    var geminiKey: String {
        didSet { setSecret("gmk", value: geminiKey) }
    }
    var deepseekKey: String {
        didSet { setSecret("dsk", value: deepseekKey) }
    }
    var openaiKey: String {
        didSet { setSecret("oak", value: openaiKey) }
    }
    var openrouterKey: String {
        didSet { setSecret("ork", value: openrouterKey) }
    }
    var chatGptAccessToken: String? {
        didSet { setSecret("cg_at", value: chatGptAccessToken ?? "") }
    }
    var chatGptRefreshToken: String? {
        didSet { setSecret("cg_rt", value: chatGptRefreshToken ?? "") }
    }
    var skydiveAccessToken: String? {
        didSet { setSecret("sd_at", value: skydiveAccessToken ?? "") }
    }
    var skydiveRefreshToken: String? {
        didSet { setSecret("sd_rt", value: skydiveRefreshToken ?? "") }
    }

    var chatGptSignedIn: Bool {
        !(chatGptAccessToken ?? "").isEmpty && !(chatGptClientId ?? "").isEmpty
    }

    var skydiveSignedIn: Bool {
        !(skydiveAccessToken ?? "").isEmpty
    }

    var hasActiveCredentials: Bool {
        switch provider {
        case .skydive: return skydiveSignedIn
        case .geminiLive, .geminiFlash: return !geminiKey.isEmpty
        case .openaiRealtime: return !openaiKey.isEmpty
        case .chatgpt: return chatGptSignedIn
        case .deepseek: return !deepseekKey.isEmpty
        case .claude: return !bridgeUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .openrouter: return !openrouterKey.isEmpty
        }
    }

    /// True when a turn-based provider has the credentials that it needs.
    func hasCredentials(for provider: AIProvider) -> Bool {
        switch provider {
        case .skydive, .geminiLive, .openaiRealtime: return false
        case .geminiFlash: return !geminiKey.isEmpty
        case .chatgpt: return chatGptSignedIn
        case .deepseek: return !deepseekKey.isEmpty
        case .claude: return !bridgeUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .openrouter: return !openrouterKey.isEmpty
        }
    }

    var languageList: [String] {
        let list = languages.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return list.isEmpty ? ["en-US", "ar-JO"] : list
    }

    init() {
        let d = UserDefaults.standard
        self.provider = AIProvider(rawValue: d.string(forKey: "provider") ?? "gemini_live") ?? .geminiLive
        self.shareDisplay = d.bool(forKey: "share_display")
        self.geminiLiveReasoning = d.string(forKey: "gemini_live_reasoning") ?? "MINIMAL"
        self.geminiLiveModel = d.string(forKey: "gemini_live_model") ?? "gemini-4-live"
        self.geminiFlashModel = d.string(forKey: "gemini_flash_model") ?? "gemini-3.8-flash"
        self.geminiTtsModel = d.string(forKey: "gemini_tts_model") ?? "gemini-3.8-flash-tts"
        self.geminiVoice = d.string(forKey: "gemini_voice") ?? "Kore"
        let savedOaiRT = d.string(forKey: "openai_realtime_model")
        switch savedOaiRT {
        case nil, "", "gpt-realtime":
            self.openaiRealtimeModel = "gpt-realtime-2.1"
        case "gpt-realtime-mini":
            self.openaiRealtimeModel = "gpt-realtime-2.1-mini"
        case let m?:
            self.openaiRealtimeModel = m
        }
        self.openaiVoice = d.string(forKey: "openai_voice") ?? "alloy"
        self.busyMode = BusyMode(rawValue: d.string(forKey: "while_busy") ?? "steer") ?? .steer
        self.thinkingMode = ThinkingMode(rawValue: d.string(forKey: "thinking_mode") ?? "auto") ?? .auto
        self.screenshotsMode = d.string(forKey: "screenshots_mode") ?? "auto"
        // "gpt-5.4" was the old default, and it is not in the ChatGPT model list.
        let savedModel = d.string(forKey: "chatgpt_model")
        self.chatGptModel = (savedModel == nil || savedModel == "gpt-5.4") ? ChatGptModelInfo.defaultModel : savedModel!
        self.chatGptModels = d.data(forKey: "chatgpt_models_json")
            .flatMap { try? JSONDecoder().decode([ChatGptModelInfo].self, from: $0) } ?? []
        self.chatGptEfforts = (d.dictionary(forKey: "chatgpt_efforts") as? [String: String]) ?? [:]
        let cached = d.string(forKey: "chatgpt_models_cache") ?? ""
        self.chatGptModelsCache = cached.split(separator: ",").map(String.init).filter { !$0.isEmpty }
        self.deepseekModel = d.string(forKey: "deepseek_model") ?? "deepseek-flash"
        self.claudeModel = d.string(forKey: "claude_model") ?? "sonnet"
        self.claudeEffort = d.string(forKey: "claude_effort") ?? "low"
        self.bridgeUrl = d.string(forKey: "bridge_url") ?? "http://127.0.0.1:8765"
        self.openrouterModel = d.string(forKey: "openrouter_model") ?? OpenRouterCatalog.defaultModel
        self.openrouterBackupModel = d.string(forKey: "openrouter_backup_model") ?? ""
        self.openrouterModels = d.data(forKey: "openrouter_models_json")
            .flatMap { try? JSONDecoder().decode([OpenRouterModelInfo].self, from: $0) } ?? []
        self.backupProvider = d.string(forKey: "backup_provider") ?? "auto"

        self.micMode = MicMode(rawValue: d.string(forKey: "mic_mode") ?? "live") ?? .live
        self.followUpSeconds = d.object(forKey: "follow_up_sec") as? Int ?? 20
        self.languages = d.string(forKey: "languages") ?? "en-US,ar-JO"
        self.appLanguage = AppLanguage.from(code: d.string(forKey: L10n.languageKey))
        self.languageMode = VoiceLanguages.normalize(d.string(forKey: "language_mode"))
        self.sttEngine = SttEngine(rawValue: d.string(forKey: "stt_engine") ?? "gemini") ?? .gemini
        self.sttModel = d.string(forKey: "stt_model") ?? "gemini-transcribe-live-1"
        self.pauseMs = d.object(forKey: "pause_ms") as? Int ?? 800
        self.ttsMode = TtsMode(rawValue: d.string(forKey: "tts_mode") ?? "off") ?? .off
        self.listenWhileSpeaking = d.object(forKey: "listen_while_speaking") as? Bool ?? true
        self.liveIdleDisconnectSeconds = d.object(forKey: "live_idle_sec") as? Int ?? 600
        self.quietAfterActions = d.object(forKey: "quiet_after_actions") as? Bool ?? true

        self.uiTreeEnabled = d.object(forKey: "ui_tree_enabled") as? Bool ?? true
        self.setOfMarks = d.object(forKey: "set_of_marks") as? Bool ?? true
        self.teleportEnabled = d.object(forKey: "teleport") as? Bool ?? true
        self.macroReplayEnabled = d.object(forKey: "macro_replay") as? Bool ?? true
        self.phoneBrainEnabled = d.object(forKey: "phone_brain") as? Bool ?? true
        self.useEmbeddedTunnel = d.object(forKey: "use_embedded_tunnel") as? Bool ?? true
        self.vpnPeerIP = d.string(forKey: "vpn_peer_ip") ?? "10.7.0.1"
        self.keyboardLayoutID = d.string(forKey: TypingLayout.preference) ?? TypingLayout.defaultID
        self.quietAutoEnd = d.object(forKey: "quiet_auto_end") as? Bool ?? true
        self.keepTunnelWhenStopped = d.object(forKey: "keep_tunnel_stopped") as? Bool ?? false
        self.autoStartOnOpen = d.object(forKey: "auto_start_open") as? Bool ?? false
        self.dismissedShortcutTip = d.object(forKey: "dismissed_shortcut_tip") as? Bool ?? false

        if let host = d.string(forKey: "cg_host"), !host.isEmpty {
            self.chatGptHostId = host
        } else {
            let created = "urn:uuid:\(UUID().uuidString.lowercased())"
            d.set(created, forKey: "cg_host")
            self.chatGptHostId = created
        }
        self.chatGptClientId = d.string(forKey: "cg_client")
        self.chatGptPendingClient = d.string(forKey: "cg_pending_client")
        self.chatGptSubjectHash = d.string(forKey: "cg_subject")
        self.chatGptExpiresAt = d.double(forKey: "cg_exp")
        self.skydiveAccountId = d.string(forKey: "sd_acct")
        self.skydiveExpiresAt = d.double(forKey: "sd_exp")

        let savedGem = Self.readKeychain(service: "app.phonedive.secrets", account: "gmk") ?? ""
        let seedGem = (Bundle.main.object(forInfoDictionaryKey: "PhoneDiveSeedGeminiKey") as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.geminiKey = savedGem.isEmpty ? seedGem : savedGem

        let savedDsk = Self.readKeychain(service: "app.phonedive.secrets", account: "dsk") ?? ""
        let seedDsk = (Bundle.main.object(forInfoDictionaryKey: "PhoneDiveSeedDeepSeekKey") as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.deepseekKey = savedDsk.isEmpty ? seedDsk : savedDsk
        self.openaiKey = Self.readKeychain(service: "app.phonedive.secrets", account: "oak") ?? ""
        self.openrouterKey = Self.readKeychain(service: "app.phonedive.secrets", account: "ork") ?? ""

        self.chatGptAccessToken = Self.readKeychain(service: "app.phonedive.secrets", account: "cg_at")
        self.chatGptRefreshToken = Self.readKeychain(service: "app.phonedive.secrets", account: "cg_rt")
        self.skydiveAccessToken = Self.readKeychain(service: "app.phonedive.secrets", account: "sd_at")
        self.skydiveRefreshToken = Self.readKeychain(service: "app.phonedive.secrets", account: "sd_rt")

        if savedGem.isEmpty && !seedGem.isEmpty { setSecret("gmk", value: seedGem) }
        if savedDsk.isEmpty && !seedDsk.isEmpty { setSecret("dsk", value: seedDsk) }
    }

    func clearChatGptTokens() {
        chatGptAccessToken = nil
        chatGptRefreshToken = nil
        chatGptExpiresAt = 0
    }

    func clearSkydiveTokens() {
        skydiveAccessToken = nil
        skydiveRefreshToken = nil
        skydiveAccountId = nil
        skydiveExpiresAt = 0
    }

    private func setSecret(_ account: String, value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { return }
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    private static func readKeychain(service: String, account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var out: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
