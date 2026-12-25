import SwiftUI
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime

/// Opens the page where the key of this provider is created. Nothing for a provider with no known page.
struct ProviderKeyLink: View {
    let entry: ConfiguredProvider
    var title = appText("Conseguir uma chave", "Get a key", chinese: "获取密钥")
    var spokenTitle: String?
    @Environment(\.openURL) private var openURL

    var body: some View {
        if let page = ProviderKeyPage.url(for: entry) {
            Button(title) { openURL(page) }
                .buttonStyle(.plain).font(.callout.weight(.medium)).foregroundStyle(Color.setupAccent)
                .help(page.absoluteString)
                .accessibilityLabel(Text(spokenTitle ?? title))
                .accessibilityHint(Text(appText("Abre o navegador", "Opens the browser", chinese: "打开浏览器")))
        }
    }
}

enum DecisionKeyHelp {
    enum Missing: Equatable { case key, keyBesideText }

    /// Where a decision key comes from.
    static let sources: [(name: String, entry: ConfiguredProvider)] = [
        ("Jev", .jev()), ("Gemini", .geminiDecision()), ("OpenCode", .openCodeDecision()), ("QuebraGalho", .quebraGalhoDecision()),
    ]

    /// What the tab says about the decision key, or nil when there is one, or when a saved one could not be read
    /// (that has its own message).
    static func missing(in group: ProviderFunctionGroup, keyPresent: Bool, keyUnreadable: Bool) -> Missing? {
        guard !keyPresent, !keyUnreadable else { return nil }
        switch group {
        case .decision: return .key
        case .text: return .keyBesideText
        case .voice: return nil
        }
    }

    static func text(_ missing: Missing, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        switch missing {
        case .key:
            appText("Para entender pedidos, o Versailles precisa de uma chave do Jev, Gemini, OpenCode ou QuebraGalho. Sem ela, só comandos simples funcionam, como “abre o Notas”.",
                    "To understand requests, Versailles needs a key from Jev, Gemini, OpenCode, or QuebraGalho. Without one, only simple commands work, like “open Notes”.",
                    chinese: "要理解请求，Versailles 需要 Jev、Gemini、OpenCode 或 QuebraGalho 的密钥。没有密钥时，只能使用“打开备忘录”这类简单指令。",
                    preferredLanguages: preferredLanguages)
        case .keyBesideText:
            appText("Um modelo de texto sozinho não basta: falta a chave de decisão, do Jev, Gemini, OpenCode ou QuebraGalho.",
                    "A text model alone is not enough: the decision key, from Jev, Gemini, OpenCode, or QuebraGalho, is missing.",
                    chinese: "只有文本模型还不够：还缺少 Jev、Gemini、OpenCode 或 QuebraGalho 的决策密钥。",
                    preferredLanguages: preferredLanguages)
        }
    }

    static func geminiFreeTier(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        appText("O Gemini tem nível grátis. Nele, o Google pode usar o que você envia, inclusive imagens da tela, para melhorar os produtos dele.",
                "Gemini has a free tier. On it, Google may use what you send, including screen images, to improve its products.",
                chinese: "Gemini 有免费档。使用免费档时，Google 可能会用你发送的内容（包括屏幕图像）来改进其产品。",
                preferredLanguages: preferredLanguages)
    }
}

struct DecisionKeyNote: View {
    let model: ShellModel
    let selection: ProviderSelection

    var body: some View {
        if !selection.isEditing, let missing = DecisionKeyHelp.missing(
            in: selection.group, keyPresent: model.state.configuredDecisionKeyPresent,
            keyUnreadable: model.decisionKeyUnreadable) {
            VStack(alignment: .leading, spacing: 6) {
                Text(DecisionKeyHelp.text(missing)).font(.callout.weight(.medium))
                if let service = model.writerThatCanDecide {
                    Button(appText("Usar a chave do \(service.displayName) para decidir", "Use the \(service.displayName) key for deciding", chinese: "使用 \(service.displayName) 的密钥进行决策")) {
                        model.perform { try await model.turnOn(.decision, of: service) }
                    }.buttonStyle(SetupButtonStyle(prominent: true))
                } else if missing == .key {
                    HStack(spacing: 14) {
                        Text(appText("Conseguir uma chave:", "Get a key:", chinese: "获取密钥：")).font(.callout).foregroundStyle(Color.setupSecondary)
                        ForEach(DecisionKeyHelp.sources, id: \.name) { source in
                            ProviderKeyLink(entry: source.entry, title: source.name,
                                            spokenTitle: appText("Conseguir uma chave do \(source.name)", "Get a \(source.name) key", chinese: "获取 \(source.name) 密钥"))
                        }
                    }
                    Text(DecisionKeyHelp.geminiFreeTier()).font(.caption).foregroundStyle(Color.setupSecondary)
                } else {
                    Button(appText("Ver provedores de decisão", "See decision providers", chinese: "查看决策服务商")) { selection.group = .decision }
                }
            }.fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The free tier, and the same key for writing: both Gemini entries read one saved key.
struct GeminiKeyNotes: View {
    let model: ShellModel
    let entry: ConfiguredProvider

    var body: some View {
        if entry.type == .geminiDecision || entry.type == .gemini {
            Text(DecisionKeyHelp.geminiFreeTier()).font(.caption).foregroundStyle(Color.setupSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if entry.type == .geminiDecision {
            if model.geminiAlsoWrites {
                Text(appText("A mesma chave também serve para escrever.", "The same key also works for writing.", chinese: "同一密钥也可用于写作。"))
                    .font(.caption).foregroundStyle(Color.setupSecondary)
            } else {
                Button(appText("Usar esta chave também para escrever", "Use this key for writing too", chinese: "也用此密钥写作")) {
                    model.perform { try await model.useGeminiForWriting() }
                }
            }
        }
    }
}

extension ShellModel {
    var decisionKeyUnreadable: Bool {
        configuration.providers.contains { entry in
            entry.effectiveKind == .decision && issues.contains { $0.providerID == entry.id && $0.secretAccessProblem != nil }
        }
    }

    private var geminiWriter: ConfiguredProvider? {
        let key = ConfiguredProvider.geminiDecision().secretRef
        return configuration.providers.first { $0.type == .gemini && $0.secretRef == key }
    }

    var geminiAlsoWrites: Bool { geminiWriter?.enabled == true }

    func useGeminiForWriting() async throws {
        var writer = geminiWriter
            ?? .gemini(priority: ProvidersConfiguration.nextReservePriority(in: .text, configuration: configuration))
        writer.enabled = true
        try await save(writer)
    }
}
