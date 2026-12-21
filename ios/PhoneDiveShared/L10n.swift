import Foundation

/// The language of the PhoneDive interface. English is the default.
public enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case english = "en"
    case arabic = "ar"

    public var id: String { rawValue }

    /// The name of the language in the language itself.
    public var nativeTitle: String {
        switch self {
        case .english: return "English"
        case .arabic: return "العربية"
        }
    }

    public var isRTL: Bool { self == .arabic }

    /// Reads a stored code. An unknown or empty code gives English.
    public static func from(code: String?) -> AppLanguage {
        AppLanguage(rawValue: (code ?? "").lowercased()) ?? .english
    }
}

/// Runtime string lookup. It loads the exact `.lproj` bundle, so the language changes at once, without a restart.
public enum L10n {
    /// The key in `UserDefaults` for the interface language.
    public static let languageKey = "appLanguage"

    /// No App Group is configured for PhoneDive, so `nil` means the standard defaults.
    /// The Live Activity process gets its language from `ContentState.appLanguage` instead.
    public static let appGroupSuite: String? = nil

    public static let defaultLanguageCode = AppLanguage.english.rawValue

    private static var defaults: UserDefaults {
        appGroupSuite.flatMap { UserDefaults(suiteName: $0) } ?? .standard
    }

    /// The saved interface language code. The default is `"en"`.
    public static func currentLanguageCode() -> String {
        AppLanguage.from(code: defaults.string(forKey: languageKey)).rawValue
    }

    public static func save(languageCode: String) {
        defaults.set(AppLanguage.from(code: languageCode).rawValue, forKey: languageKey)
    }

    /// Looks up a key. The order is the chosen language, then English, then the key itself.
    public static func t(_ key: String, lang: String? = nil) -> String {
        let code = AppLanguage.from(code: lang ?? currentLanguageCode()).rawValue
        if let value = lookup(key, in: bundle(for: code)) { return value }
        if code != defaultLanguageCode, let value = lookup(key, in: bundle(for: defaultLanguageCode)) { return value }
        return key
    }

    /// Looks up a key and fills the format specifiers (`%@`, `%d`, `%.1f`).
    public static func f(_ key: String, lang: String? = nil, _ args: CVarArg...) -> String {
        let format = t(key, lang: lang)
        return String(format: format, arguments: args)
    }

    private static let missing = "\u{1}__missing__\u{1}"

    private static func lookup(_ key: String, in bundle: Bundle?) -> String? {
        guard let bundle else { return nil }
        let value = bundle.localizedString(forKey: key, value: missing, table: "Localizable")
        return value == missing ? nil : value
    }

    private final class BundleCache: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String: Bundle] = [:]

        func bundle(for code: String) -> Bundle? {
            lock.lock()
            defer { lock.unlock() }
            if let hit = items[code] { return hit }
            guard let path = Bundle.main.path(forResource: code, ofType: "lproj"),
                  let loaded = Bundle(path: path) else { return nil }
            items[code] = loaded
            return loaded
        }
    }

    private static let cache = BundleCache()

    private static func bundle(for code: String) -> Bundle? { cache.bundle(for: code) }
}
