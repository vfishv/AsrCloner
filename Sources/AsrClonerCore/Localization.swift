import Foundation

/// Supported UI & engine languages (10 languages + System Auto).
public enum AppLanguage: String, Codable, CaseIterable, Identifiable {
    case system = "system"
    case en = "en"
    case zh = "zh"
    case zhHant = "zh-Hant"
    case ja = "ja"
    case ko = "ko"
    case de = "de"
    case fr = "fr"
    case es = "es"
    case it = "it"
    case nl = "nl"

    public var id: String { rawValue }

    /// Concrete language cases (excluding `.system`).
    public static let concreteLanguages: [AppLanguage] = [.en, .zh, .zhHant, .ja, .ko, .de, .fr, .es, .it, .nl]

    /// Native display name always readable regardless of current language.
    public var nativeDisplayName: String {
        switch self {
        case .system: return L10n.t("lang.system")
        case .en: return "English"
        case .zh: return "简体中文"
        case .zhHant: return "繁體中文"
        case .ja: return "日本語"
        case .ko: return "한국어"
        case .de: return "Deutsch"
        case .fr: return "Français"
        case .es: return "Español"
        case .it: return "Italiano"
        case .nl: return "Nederlands"
        }
    }

    public var flagOrCode: String {
        switch self {
        case .system: return "AUTO"
        case .en: return "EN"
        case .zh: return "简中"
        case .zhHant: return "繁中"
        case .ja: return "日本語"
        case .ko: return "한국어"
        case .de: return "DE"
        case .fr: return "FR"
        case .es: return "ES"
        case .it: return "IT"
        case .nl: return "NL"
        }
    }

    /// Resolves `.system` to one of the 10 concrete languages based on macOS `Locale.preferredLanguages`.
    public var resolved: AppLanguage {
        if self != .system { return self }
        for lang in Locale.preferredLanguages {
            if let matched = Self.matchConcreteCode(lang) {
                return matched
            }
        }
        return .en
    }

    public static func fromCode(_ raw: String) -> AppLanguage? {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower == "auto" || lower == "system" { return .system }
        return matchConcreteCode(lower)
    }

    public static func matchConcreteCode(_ raw: String) -> AppLanguage? {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: "-")
        if lower.hasPrefix("zh-hant") || lower.hasPrefix("zh-tw") || lower.hasPrefix("zh-hk") || lower.hasPrefix("zh-mo") {
            return .zhHant
        }
        if lower.hasPrefix("zh") { return .zh }
        if lower.hasPrefix("ja") || lower == "jp" { return .ja }
        if lower.hasPrefix("ko") || lower == "kr" { return .ko }
        if lower.hasPrefix("de") { return .de }
        if lower.hasPrefix("fr") { return .fr }
        if lower.hasPrefix("es") { return .es }
        if lower.hasPrefix("it") { return .it }
        if lower.hasPrefix("nl") { return .nl }
        if lower.hasPrefix("en") { return .en }
        return nil
    }
}

public final class L10n {
    public static let shared = L10n()
    public static let defaultsKey = "asrcloner.appLanguage"

    private let lock = NSLock()
    private var _language: AppLanguage

    private init() {
        // Priority: ASRCLONER_LANG env var -> saved UserDefaults -> .system
        if let env = ProcessInfo.processInfo.environment["ASRCLONER_LANG"],
           let parsed = AppLanguage.fromCode(env) {
            self._language = parsed
        } else if let saved = UserDefaults.standard.string(forKey: Self.defaultsKey),
                  let parsed = AppLanguage(rawValue: saved) {
            self._language = parsed
        } else {
            self._language = .system
        }
    }

    public var language: AppLanguage {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _language
        }
        set {
            lock.lock()
            _language = newValue
            lock.unlock()
            UserDefaults.standard.set(newValue.rawValue, forKey: Self.defaultsKey)
        }
    }

    public var effectiveLanguage: AppLanguage {
        language.resolved
    }

    /// Looks up a localized string for the active language (falls back to English, then key).
    public static func t(_ key: String) -> String {
        let lang = shared.effectiveLanguage
        return lookup(key, language: lang)
    }

    /// Looks up a localized string and replaces `{0}`, `{1}`, ... positional placeholders.
    public static func t(_ key: String, _ args: CVarArg...) -> String {
        let template = t(key)
        return format(template, args: args.map { String(describing: $0) })
    }

    public static func lookup(_ key: String, language: AppLanguage) -> String {
        let concrete = language.resolved
        if let table = AsrClonerTranslations.tables[concrete], let val = table[key] {
            return val
        }
        if let fallback = AsrClonerTranslations.tables[.en]?[key] {
            return fallback
        }
        return key
    }

    private static func format(_ template: String, args: [String]) -> String {
        var result = template
        for (idx, arg) in args.enumerated() {
            result = result.replacingOccurrences(of: "{\(idx)}", with: arg)
        }
        return result
    }
}
