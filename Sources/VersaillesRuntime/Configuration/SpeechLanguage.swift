import Foundation
import VersaillesCore

/// The language the person speaks to the app, and the one it speaks back in.
public enum SpeechLanguage: String, CaseIterable, Hashable, Sendable {
    case automatic
    case portuguese
    case english
    case simplifiedChinese

    public static let defaultsKey = "Versailles.speechLanguage"

    /// The person's choice; automatic when there is none.
    public static func current(in defaults: UserDefaults = .standard) -> SpeechLanguage {
        defaults.string(forKey: defaultsKey).flatMap(SpeechLanguage.init(rawValue:)) ?? .automatic
    }

    /// The locale for recognition and for the voice right now.
    public static func currentLocale(in defaults: UserDefaults = .standard) -> String {
        current(in: defaults).locale()
    }

    /// Automatic is Portuguese when any language of this Mac is Portuguese, or its region is Brazil or Portugal.
    public func locale(
        preferredLanguages: [String] = Locale.preferredLanguages,
        region: String? = Locale.current.region?.identifier
    ) -> String {
        switch self {
        case .portuguese: return "pt-BR"
        case .simplifiedChinese: return "zh-CN"
        case .english: return "en-US"
        case .automatic:
            if usesSimplifiedChinese(preferredLanguages) { return "zh-CN" }
            let speaksPortuguese = preferredLanguages.contains { $0.lowercased().hasPrefix("pt") }
                || ["BR", "PT"].contains(region?.uppercased() ?? "")
            return speaksPortuguese ? "pt-BR" : "en-US"
        }
    }

    /// The selector in Settings › Voice.
    public static func settingTitle(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        appText("Idioma da fala", "Speech language", chinese: "语音语言", preferredLanguages: preferredLanguages)
    }

    /// Each language is named in itself, so it is found whatever the app's language.
    public func title(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        switch self {
        case .automatic: appText("Automático", "Automatic", chinese: "自动", preferredLanguages: preferredLanguages)
        case .portuguese: "Português"
        case .english: "English"
        case .simplifiedChinese: "简体中文"
        }
    }
}
