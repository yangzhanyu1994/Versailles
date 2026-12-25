import Foundation

/// Visual appearance of the Dobra HUD pill and the shortcut invocation panel.
public enum PillTheme: String, CaseIterable, Codable, Hashable, Sendable {
    /// Transparent Liquid Glass surface matching the onboarding window.
    case liquidGlass
    /// Deep navy surface — the original default appearance.
    case dark
    /// Soft translucent light surface.
    case light

    /// Short label shown in Settings, in the system language.
    public var titlePtBR: String {
        switch self {
        case .liquidGlass: "Liquid Glass"
        case .dark: appText("Escuro", "Dark", chinese: "深色")
        case .light: appText("Claro", "Light", chinese: "浅色")
        }
    }

    /// Brief description shown in Settings, in the person's language.
    public var summaryPtBR: String {
        switch self {
        case .liquidGlass: appText("Transparente, igual ao vidro da tela inicial (padrão).", "Transparent, like the glass on the welcome screen (default).", chinese: "透明，与欢迎页的玻璃效果相同（默认）。")
        case .dark: appText("Azul-escuro clássico.", "Classic dark blue.", chinese: "经典深蓝色。")
        case .light: appText("Claro suave, com transparência discreta.", "Soft and light, with subtle transparency.", chinese: "柔和浅色，带轻微透明。")
        }
    }
}

/// Persistent preference for the Dobra pill theme, stored in `UserDefaults` under ``themeKey``.
///
/// Settings writes the selected theme directly to `UserDefaults` (or binds it with
/// `@AppStorage(PillThemeSettings.themeKey)`), and the overlay views observe the same key so
/// theme changes take effect immediately without restarting the app.
public struct PillThemeSettings: Hashable, Sendable {
    /// `UserDefaults` key for the Dobra pill theme. The stored value is a ``PillTheme`` raw string.
    public static let themeKey = "Versailles.pillTheme"

    /// Default theme when nothing valid has been saved yet.
    public static let defaultTheme: PillTheme = .liquidGlass

    /// Active theme choice.
    public var theme: PillTheme

    public init(theme: PillTheme = PillThemeSettings.defaultTheme) {
        self.theme = theme
    }

    /// Resolves a stored raw string into a valid theme, falling back to ``defaultTheme``.
    public static func resolve(storedRawValue: String?) -> PillTheme {
        guard let storedRawValue, let parsed = PillTheme(rawValue: storedRawValue) else {
            return defaultTheme
        }
        return parsed
    }

    /// Reads the saved theme from `defaults`, returning ``defaultTheme`` if missing or invalid.
    public static func load(from defaults: UserDefaults = .standard) -> PillThemeSettings {
        guard let stored = defaults.object(forKey: themeKey) as? String else {
            return PillThemeSettings()
        }
        return PillThemeSettings(theme: resolve(storedRawValue: stored))
    }

    /// Persists the selected theme to `defaults`.
    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(theme.rawValue, forKey: Self.themeKey)
    }
}
