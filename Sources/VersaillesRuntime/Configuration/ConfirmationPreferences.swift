import Foundation
import VersaillesCore

/// Which kinds of action ask before running: the model behind the confirmation tab of Ajustes.
///
/// `ConfirmationCategory` itself is declared in `VersaillesCore` (the safety gate classifies steps into it)
/// and is visible here through `import VersaillesCore`.
///
/// The preferences only cover what the person asked for. Blocks, injection signals, untrusted steps, card,
/// CPF and payment data, and steps that text on the screen suggested without the person asking, keep their
/// own rules whatever is chosen here.
public struct ConfirmationPreferences: Codable, Equatable, Sendable {
    public var asksBefore: Set<ConfirmationCategory>

    /// Product decision of 20/12/2026 23h15: only permanent deletion and password managers or installers ask.
    public static let `default` = ConfirmationPreferences(
        asksBefore: [.deletePermanently, .passwordManagersAndInstallers]
    )

    public init(asksBefore: Set<ConfirmationCategory>) {
        self.asksBefore = asksBefore
    }

    public func asks(before category: ConfirmationCategory) -> Bool {
        asksBefore.contains(category)
    }

    private enum CodingKeys: String, CodingKey {
        case asksBefore
    }

    /// A name this version does not know (written by a newer one) is skipped, not a reason to lose the rest.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let names = try container.decode([String].self, forKey: .asksBefore)
        let known = Set(names.compactMap(ConfirmationCategory.init(rawValue:)))
        // Names that are all unknown (a typo, a renamed category) are not "ask about nothing";
        // they read as the default. An explicit empty list stays a valid choice.
        self.asksBefore = !names.isEmpty && known.isEmpty ? ConfirmationPreferences.default.asksBefore : known
    }

    /// Encodes the names sorted, so the stored JSON is stable.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(asksBefore.map(\.rawValue).sorted(), forKey: .asksBefore)
    }
}

/// Where the preferences are kept. The safety gate calls `load()` at every evaluation, so a change in
/// Ajustes applies to the next step without restarting anything.
public protocol ConfirmationPreferencesStore: Sendable {
    func load() -> ConfirmationPreferences
    func save(_ preferences: ConfirmationPreferences)
}

/// Keeps the preferences in `UserDefaults` under ``key``, as JSON (`{"asksBefore":["deletePermanently",…]}`).
/// A missing or unreadable value reads as ``ConfirmationPreferences/default``.
public final class UserDefaultsConfirmationPreferencesStore: ConfirmationPreferencesStore, @unchecked Sendable {
    /// `UserDefaults` key of the confirmation tab.
    public static let key = "confirmationPreferences"

    // UserDefaults is documented as thread-safe; it is held here, never mutated as a reference.
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() -> ConfirmationPreferences {
        guard let data = Self.storedData(defaults.object(forKey: Self.key)),
              let preferences = try? JSONDecoder().decode(ConfirmationPreferences.self, from: data) else {
            return .default
        }
        return preferences
    }

    public func save(_ preferences: ConfirmationPreferences) {
        guard let data = try? JSONEncoder().encode(preferences),
              let json = String(data: data, encoding: .utf8) else { return }
        defaults.set(json, forKey: Self.key)
    }

    /// The value is saved as a JSON string; raw data is accepted too.
    private static func storedData(_ value: Any?) -> Data? {
        if let string = value as? String { return Data(string.utf8) }
        return value as? Data
    }
}

/// Keeps the preferences in memory: for tests and previews.
public final class InMemoryConfirmationPreferencesStore: ConfirmationPreferencesStore, @unchecked Sendable {
    // NSLock rather than `Mutex`: `Synchronization.Mutex` needs macOS 15, and the package targets macOS 14.
    private let lock = NSLock()
    private var current: ConfirmationPreferences

    public init(_ preferences: ConfirmationPreferences = .default) {
        self.current = preferences
    }

    public func load() -> ConfirmationPreferences {
        lock.withLock { current }
    }

    public func save(_ preferences: ConfirmationPreferences) {
        lock.withLock { current = preferences }
    }
}

/// Short texts of the confirmation tab, for the Ajustes screen: a title and a one-line example per category.
public enum ConfirmationPreferencesStrings: Sendable {
    public static func tabTitle(locale: OnboardingLocale) -> String {
        locale == .zhHans ? "确认设置" : locale == .ptBR ? "Confirmações" : "Confirmations"
    }

    public static func ask(locale: OnboardingLocale) -> String {
        locale == .zhHans ? "操作前询问" : locale == .ptBR ? "Perguntar antes" : "Ask before"
    }

    public static func restore(locale: OnboardingLocale) -> String {
        locale == .zhHans ? "恢复默认设置" : locale == .ptBR ? "Restaurar padrão" : "Restore defaults"
    }

    public static func blockedTitle(locale: OnboardingLocale) -> String {
        locale == .zhHans ? "始终拦截" : locale == .ptBR ? "Sempre bloqueado" : "Always blocked"
    }

    public static func blockedDetails(locale: OnboardingLocale) -> String {
        locale == .zhHans ? "密码输入框、银行卡、巴西个人税号（CPF）、支付信息和网页中的可疑指令。" : locale == .ptBR
            ? "Campos de senha, cartão, CPF, dados de pagamento e textos suspeitos de páginas."
            : "Password fields, cards, Brazilian tax IDs (CPF), payment details and suspicious text from web pages."
    }

    public static func blockedFooter(locale: OnboardingLocale) -> String {
        locale == .zhHans ? "这些保护措施无法关闭。" : locale == .ptBR ? "Esses bloqueios não podem ser desativados." : "These protections cannot be turned off."
    }

    public static func sectionTitle(locale: OnboardingLocale) -> String {
        switch locale {
        case .ptBR: return "Perguntar antes de"
        case .zhHans: return "操作前询问"
        case .en: return "Ask before"
        }
    }

    public static func sectionFooter(locale: OnboardingLocale) -> String {
        switch locale {
        case .ptBR:
            return "Estas escolhas valem para ações que você pediu."
        case .zhHans: return "以下设置适用于你主动要求执行的操作。"
        case .en:
            return "These choices apply to actions you requested."
        }
    }

    public static func title(_ category: ConfirmationCategory, locale: OnboardingLocale) -> String {
        switch (category, locale) {
        case (.sendOrPublish, .ptBR): return "Enviar ou publicar"
        case (.sendOrPublish, .zhHans): return "发送或发布"
        case (.sendOrPublish, .en): return "Send or publish"
        case (.payOrBuy, .ptBR): return "Pagar ou comprar"
        case (.payOrBuy, .zhHans): return "付款或购买"
        case (.payOrBuy, .en): return "Pay or buy"
        case (.deletePermanently, .ptBR): return "Apagar para sempre"
        case (.deletePermanently, .zhHans): return "永久删除"
        case (.deletePermanently, .en): return "Delete permanently"
        case (.deleteRecoverably, .ptBR): return "Mover para a Lixeira"
        case (.deleteRecoverably, .zhHans): return "移到废纸篓"
        case (.deleteRecoverably, .en): return "Move to Trash"
        case (.closeOrQuit, .ptBR): return "Fechar janela ou sair de app"
        case (.closeOrQuit, .zhHans): return "关闭窗口或退出应用"
        case (.closeOrQuit, .en): return "Close a window or quit an app"
        case (.copyAndPaste, .ptBR): return "Copiar e colar"
        case (.copyAndPaste, .zhHans): return "复制和粘贴"
        case (.copyAndPaste, .en): return "Copy and paste"
        case (.terminalAndSystemSettings, .ptBR): return "Abrir Terminal ou Ajustes do Sistema"
        case (.terminalAndSystemSettings, .zhHans): return "打开终端或系统设置"
        case (.terminalAndSystemSettings, .en): return "Open Terminal or System Settings"
        case (.passwordManagersAndInstallers, .ptBR): return "Senhas e instaladores"
        case (.passwordManagersAndInstallers, .zhHans): return "密码管理器与安装程序"
        case (.passwordManagersAndInstallers, .en): return "Passwords and installers"
        }
    }

    public static func example(_ category: ConfirmationCategory, locale: OnboardingLocale) -> String {
        switch (category, locale) {
        case (.sendOrPublish, .ptBR): return "Ex.: mandar uma mensagem, um e-mail ou um comentário."
        case (.sendOrPublish, .zhHans): return "例如发送消息、邮件或评论。"
        case (.sendOrPublish, .en): return "E.g. sending a message, an e-mail or a comment."
        case (.payOrBuy, .ptBR): return "Ex.: finalizar uma compra ou assinar um serviço."
        case (.payOrBuy, .zhHans): return "例如下单或订阅服务。"
        case (.payOrBuy, .en): return "E.g. placing an order or subscribing to a service."
        case (.deletePermanently, .ptBR): return "Ex.: esvaziar a Lixeira ou apagar sem passar por ela."
        case (.deletePermanently, .zhHans): return "例如清倒废纸篓或直接永久删除。"
        case (.deletePermanently, .en): return "E.g. emptying the Trash or deleting without it."
        case (.deleteRecoverably, .ptBR): return "Ex.: mandar um arquivo ou um e-mail para a Lixeira."
        case (.deleteRecoverably, .zhHans): return "例如将文件或邮件移到废纸篓。"
        case (.deleteRecoverably, .en): return "E.g. moving a file or an e-mail to the Trash."
        case (.closeOrQuit, .ptBR): return "Ex.: fechar uma aba (Cmd+W) ou sair de um app (Cmd+Q)."
        case (.closeOrQuit, .zhHans): return "例如关闭标签页（⌘W）或退出应用（⌘Q）。"
        case (.closeOrQuit, .en): return "E.g. closing a tab (Cmd+W) or quitting an app (Cmd+Q)."
        case (.copyAndPaste, .ptBR): return "Ex.: copiar um texto e colar numa nota."
        case (.copyAndPaste, .zhHans): return "例如复制一段文字并粘贴到备忘录。"
        case (.copyAndPaste, .en): return "E.g. copying some text and pasting it into a note."
        case (.terminalAndSystemSettings, .ptBR):
            return "Desligado, só pergunta quando a ideia não veio de você. Ligado, pergunta sempre."
        case (.terminalAndSystemSettings, .zhHans): return "关闭时，仅在你未明确要求该操作时询问。开启后，每次都会询问。"
        case (.terminalAndSystemSettings, .en):
            return "Off: asks only when you did not ask for it. On: always asks."
        case (.passwordManagersAndInstallers, .ptBR): return "Ex.: abrir o app Senhas ou instalar um programa."
        case (.passwordManagersAndInstallers, .zhHans): return "例如打开“密码”或安装应用。"
        case (.passwordManagersAndInstallers, .en): return "E.g. opening Passwords or installing an app."
        }
    }
}
