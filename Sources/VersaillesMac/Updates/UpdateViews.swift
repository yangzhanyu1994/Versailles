import SwiftUI
import VersaillesRuntime

/// What the app says about updates, following the system language.
public struct UpdateText: Sendable {
    let languages: [String]

    public init(preferredLanguages: [String] = Locale.preferredLanguages) { languages = preferredLanguages }

    private func say(_ pt: String, _ en: String, chinese: String) -> String {
        appText(pt, en, chinese: chinese, preferredLanguages: languages)
    }

    public var look: String { say("Procurar atualização…", "Check for Updates…", chinese: "检查更新…") }
    public func restart(_ version: AppVersionNumber) -> String {
        say("Versailles \(version) está pronto · Reiniciar e atualizar", "Versailles \(version) Is Ready · Restart and Update", chinese: "Versailles \(version) 已就绪 · 重新启动并更新")
    }
    public var restartsSoon: String {
        say("Atualiza quando o pedido terminar · Cancelar", "Updates When the Request Ends · Cancel", chinese: "请求结束后更新 · 取消")
    }
    public func available(_ version: AppVersionNumber) -> String {
        say("Versailles \(version) disponível · Abrir a página", "Versailles \(version) Available · Open the Page", chinese: "Versailles \(version) 可用 · 打开页面")
    }
    public func updated(_ version: AppVersionNumber) -> String {
        say("Atualizado para \(version) · O que mudou", "Updated to \(version) · What Changed", chinese: "已更新到 \(version) · 更新内容")
    }

    public var noticeTitle: String { say("Versão nova", "New version", chinese: "新版本") }
    func notice(_ phase: UpdateModel.Phase) -> String {
        switch phase {
        case let .ready(version): say("Versailles \(version) está pronto. Atualize pelo menu", "Versailles \(version) is ready. Update from the menu", chinese: "Versailles \(version) 已就绪。请从菜单更新")
        case let .available(version): say("Versailles \(version) disponível. Veja no menu", "Versailles \(version) is available. See the menu", chinese: "Versailles \(version) 可用。请查看菜单")
        default: ""
        }
    }

    var automatic: String { say("Atualizar sozinho", "Update automatically", chinese: "自动更新") }
    var automaticDetail: String {
        say("Uma vez por dia, pergunta ao GitHub se há versão nova, sem enviar nada sobre você, e a baixa. Ela entra quando você sai do Versailles ou clica em reiniciar. Desligado, só procura quando você pede.",
            "Once a day, asks GitHub if there is a new version, without sending anything about you, and downloads it. It goes in when you quit Versailles or click restart. When off, it only checks when you ask.",
            chinese: "每天向 GitHub 询问一次是否有新版本，不会发送任何关于你的信息，并下载更新。退出 Versailles 或点按重新启动后才会安装。关闭后，只有你主动检查时才会查找。")
    }
    var lookNow: String { say("Procurar agora", "Check Now", chinese: "立即检查") }
    var restartNow: String { say("Reiniciar e atualizar", "Restart and Update", chinese: "重新启动并更新") }
    var openPage: String { say("Abrir a página", "Open the Page", chinese: "打开页面") }
    var cancel: String { say("Cancelar", "Cancel", chinese: "取消") }

    func status(_ phase: UpdateModel.Phase, restartsWhenFree: Bool, lastCheck: Date?, now: Date = .now) -> String {
        switch phase {
        case .checking: say("Procurando…", "Checking…", chinese: "正在检查…")
        case let .downloading(version): say("Baixando a versão \(version)…", "Downloading version \(version)…", chinese: "正在下载版本 \(version)…")
        case let .waiting(version):
            say("Há a versão \(version). Ela será baixada numa rede sem limite de dados e com bateria.",
                "Version \(version) is out. It will download on an unmetered network with enough battery.",
                chinese: "已有版本 \(version)。将在不限流量且电量充足时下载。")
        case let .ready(version):
            restartsWhenFree ? say("Reinicia assim que o pedido terminar.", "Restarts as soon as the request ends.", chinese: "请求结束后立即重新启动。")
                : say("A versão \(version) está pronta.", "Version \(version) is ready.", chinese: "版本 \(version) 已就绪。")
        case let .available(version):
            say("Há a versão \(version). Baixe pela página.", "Version \(version) is out. Download it from the page.", chinese: "已有版本 \(version)。请从页面下载。")
        case .failed: say("Não deu para procurar agora. Tente mais tarde.", "Couldn't check right now. Try again later.", chinese: "现在无法检查，请稍后再试。")
        case .upToDate: say("Você tem a versão mais nova. ", "You have the latest version. ", chinese: "你已是最新版本。") + checked(lastCheck, now: now)
        case .idle: checked(lastCheck, now: now)
        }
    }

    private func checked(_ date: Date?, now: Date) -> String {
        guard let date else { return say("Ainda não procurou.", "Hasn't checked yet.", chinese: "尚未检查。") }
        var format = Date.RelativeFormatStyle(presentation: .named)
        format.locale = Locale(identifier: languages.first ?? "en")
        let when = now.timeIntervalSince(date) < 60 ? say("agora", "just now", chinese: "刚刚") : format.format(date)
        return say("Procurou \(when).", "Checked \(when).", chinese: "已于\(when)检查。")
    }
}

/// Settings › General.
struct GeneralSettingsView: View {
    let updates: UpdateModel
    var preferredLanguages = Locale.preferredLanguages

    var body: some View {
        let text = UpdateText(preferredLanguages: preferredLanguages)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: "Versailles \(AppVersion.shown(updates.current))").font(.headline)
                    Text(text.status(updates.phase, restartsWhenFree: updates.restartsWhenFree, lastCheck: updates.lastCheck))
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                action(text).fixedSize()
            }
            .dobraSurface()
            SettingSwitchRow(title: text.automatic, detail: text.automaticDetail, isOn: updates.automatic,
                             disabled: false, onChange: updates.setAutomatic)
        }
    }

    @ViewBuilder private func action(_ text: UpdateText) -> some View {
        switch updates.phase {
        case .checking, .downloading: MareProgress()
        case .ready:
            Button(updates.restartsWhenFree ? text.cancel : text.restartNow, action: updates.restart)
        case let .available(version): Button(text.openPage) { updates.openChanges(of: version) }
        case .idle, .upToDate, .failed, .waiting: Button(text.lookNow, action: updates.check)
        }
    }
}
