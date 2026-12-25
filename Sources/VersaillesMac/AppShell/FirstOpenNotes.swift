import SwiftUI
import VersaillesRuntime

/// The browser history switch, shown in the setup before the first reading (`BrowserHistorySites.setupFinished`).
struct BrowserHistorySetupRow: View {
    @AppStorage var useBrowserHistory: Bool

    init(store: UserDefaults? = nil) {
        _useBrowserHistory = AppStorage(wrappedValue: PrivacySettings.defaultUseBrowserHistory,
                                        PrivacySettings.useBrowserHistoryKey, store: store)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(appText("Usar o histórico do navegador", "Use browser history", chinese: "使用浏览器历史记录"), isOn: $useBrowserHistory)
                .toggleStyle(SetupSwitch()).font(.system(size: 13.5, weight: .semibold))
            Text(appText("Para abrir sites pelo nome. A leitura é só neste Mac e nada sai dele.",
                         "To open sites by name. It is read only on this Mac, and nothing leaves it.",
                         chinese: "用于按名称打开网站。只在这台 Mac 上读取，内容不会离开这台电脑。"))
                .font(.caption).foregroundStyle(Color.setupSecondary)
        }
    }
}

/// The error log switch, off until the person turns it on; the same one as in Settings › Privacy.
struct FailureLogSetupRow: View {
    var model = FailureReportingModel.shared
    var words = FailureCopy()

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(FailureReportStrings.consentTitle(), isOn: Binding(get: { model.enabled }, set: { value in
                Task { await model.update(enabled: value) }
            }))
            .toggleStyle(SetupSwitch()).font(.system(size: 13.5, weight: .semibold)).disabled(model.busy)
            Text(model.failed ? words.error : FailureReportStrings.consentBody())
                .font(.caption).foregroundStyle(model.failed ? Color.setupError : .setupSecondary)
        }
    }
}

enum ShortcutHelp {
    static let common = "Option+Space"
    private static let suggestions = ["Control+Option+Space", "Fn+Control"]

    static func sharedWithOtherApps(_ current: String, preferredLanguages: [String] = Locale.preferredLanguages) -> String? {
        guard same(current, common) else { return nil }
        return appText("Outros apps também usam Option + Espaço, como o do ChatGPT. Se houver conflito, troque aqui.",
                       "Other apps also use Option + Space, such as ChatGPT. If they clash, change it here.",
                       preferredLanguages: preferredLanguages)
    }

    /// Why the shortcut did not register, and another one to try.
    static func notRegistered(_ current: String, error: any Error,
                              preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        if case GlobalShortcut.ShortcutError.needsInputMonitoring = error {
            let name = OnboardingStrings.permissionName(.inputMonitoring, preferredLanguages: preferredLanguages)
            return appText("Esse atalho precisa da permissão \(name). Ligue em Permissões ou grave outro.",
                           "This shortcut needs \(name). Turn it on in Permissions or record another.",
                           preferredLanguages: preferredLanguages)
        }
        let other = suggestions.first { !same($0, current) } ?? suggestions[0]
        return appText("Outro app já usa \(written(current, "Espaço")). Clique no gravador e tente \(written(other, "Espaço")).",
                       "Another app already uses \(written(current, "Space")). Click the recorder and try \(written(other, "Space")).",
                       preferredLanguages: preferredLanguages)
    }

    private static func written(_ value: String, _ space: String) -> String {
        value.split(separator: "+").map { $0.lowercased() == "space" ? space : String($0) }.joined(separator: " + ")
    }

    private static func same(_ a: String, _ b: String) -> Bool {
        guard let a = try? GlobalShortcut.Combination(a), let b = try? GlobalShortcut.Combination(b) else { return false }
        return a == b
    }
}

struct SharedShortcutNote: View {
    let current: String

    var body: some View {
        if let text = ShortcutHelp.sharedWithOtherApps(current) {
            Text(text).font(.callout).foregroundStyle(Color.setupSecondary)
        }
    }
}
