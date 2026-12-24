import SwiftUI
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime

enum NewProvider: String, CaseIterable {
    case chatGPT, claudeCode, openCode, quebraGalho, quebraGalhoAnthropic, openAI, anthropic, deepSeek, modelBest

    var title: String {
        switch self {
        case .chatGPT: appText("ChatGPT (seu plano)", "ChatGPT (your plan)", chinese: "ChatGPT（已有套餐）")
        case .claudeCode: appText("Claude (sua assinatura)", "Claude (your subscription)", chinese: "Claude（已有订阅）")
        case .openCode: "OpenCode"
        case .quebraGalho: "QuebraGalho"
        case .quebraGalhoAnthropic: appText("QuebraGalho (formato Anthropic)", "QuebraGalho (Anthropic format)", chinese: "QuebraGalho（Anthropic 格式）")
        case .modelBest: appText("ModelBest", "ModelBest", chinese: "面壁智能（ModelBest）")
        case .deepSeek: "DeepSeek"
        case .openAI: appText("Compatível com OpenAI", "OpenAI Compatible", chinese: "兼容 OpenAI 的服务")
        case .anthropic: appText("Compatível com Anthropic", "Anthropic Compatible", chinese: "兼容 Anthropic 的服务")
        }
    }

    var preset: ConfiguredProvider? {
        switch self {
        case .chatGPT: .chatGPTSubscription()
        case .claudeCode: .claudeCodeSubscription()
        case .openCode: .openCode()
        case .quebraGalho: .quebraGalho()
        case .quebraGalhoAnthropic: .quebraGalhoAnthropic()
        default: nil
        }
    }

    /// Set when one key of this provider both decides and writes.
    var sharedKeyService: SharedKeyService? {
        switch self {
        case .openCode: .openCode
        case .quebraGalho: .quebraGalho
        default: nil
        }
    }
}

struct NewProviderEditor: View {
    let model: ShellModel
    let kind: NewProvider
    let done: (VersaillesProviders.ProviderID?) -> Void
    /// What the service can still be turned on for, as it was when the form opened.
    @State private var uses: [SharedKeyService.Use]
    @State private var title = ""
    @State private var address = ""
    @State private var key = ""
    @State private var selected = ""
    @State private var effort = ""

    init(model: ShellModel, kind: NewProvider, done: @escaping (VersaillesProviders.ProviderID?) -> Void) {
        self.model = model
        self.kind = kind
        self.done = done
        _uses = State(initialValue: kind.sharedKeyService.map(model.configuration.missingUses) ?? [])
    }

    var body: some View {
        if kind == .claudeCode {
            ClaudeCodeEditor(model: model, entry: nil, done: done)
        } else if let service = kind.sharedKeyService, !uses.isEmpty {
            SharedKeyEditor(model: model, service: service, uses: uses) { done(nil) }
        } else {
            standardEditor
        }
    }

    private var standardEditor: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text(kind.title).font(.headline)
                Spacer()
                Button(kind == .chatGPT ? appText("Voltar", "Back", chinese: "返回") : appText("Cancelar", "Cancel", chinese: "取消")) { done(nil) }
            }
            if kind == .chatGPT {
                ChatGPTSignInControl(model: model.chatGPT)
            } else {
                if kind == .modelBest {
                    Text(verbatim: ProvidersConfiguration.modelBestEndpoint).foregroundStyle(Color.setupSecondary)
                } else if kind == .deepSeek {
                    Text(verbatim: ProvidersConfiguration.deepSeekEndpoint).foregroundStyle(Color.setupSecondary)
                } else if let endpoint = kind.preset?.baseURL?.absoluteString {
                    Text(verbatim: endpoint).foregroundStyle(Color.setupSecondary)
                } else {
                    TextField(appText("Nome do provedor", "Provider name", chinese: "服务商名称"), text: $title)
                    TextField(appText("Endereço da API", "API address", chinese: "API 地址"), text: $address)
                }
                SecureField(appText("Chave de API", "API key", chinese: "API 密钥"), text: $key).privacySensitive().onSubmit(save)
                Text(appText("Ao listar modelos, a chave é enviada ao endereço acima. Confira o endereço antes de continuar.", "Listing models sends the key to the address above. Check the address before you continue.", chinese: "获取模型列表时会将密钥发送到上方地址，请先核对地址。"))
                    .font(.caption).foregroundStyle(Color.setupSecondary)
                if let preset = kind.preset { ProviderKeyLink(entry: preset) }
            }
            if kind == .modelBest { ModelBestPicker(name: $selected) }
            if kind == .deepSeek { DeepSeekPicker(name: $selected, effort: $effort) }
            ProviderModelField(model: model, name: $selected, canList: true,
                               discoveryKey: kind == .deepSeek || kind == .modelBest ? key : "",
                               listingEnabled: kind != .chatGPT || model.chatGPT.isConnected) {
                (try entry(listing: true), draftKey)
            }.id(kind == .chatGPT ? String(model.chatGPT.isConnected) : address + "|" + title)
            Button(appText("Salvar provedor", "Save Provider", chinese: "保存服务商"), action: save)
                .buttonStyle(SetupButtonStyle(prominent: kind != .chatGPT || model.chatGPT.isConnected))
                .disabled(selected.isEmpty)
        }
        .dobraSurface().onAppear {
            guard selected.isEmpty else { return }
            switch kind {
            case .deepSeek: selected = DeepSeekModels.flash
            case .modelBest: selected = ProvidersConfiguration.modelBestText
            default: selected = kind.preset?.model ?? ""
            }
        }.onDisappear { key = "" }
    }

    private var draftKey: Secret? {
        kind == .chatGPT || key.isEmpty ? nil : Secret(key)
    }

    private func save() {
        guard model.ready, !model.busy else { return }
        guard !selected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            model.notice = appText("Escolha ou digite o modelo antes de salvar.", "Choose or enter the model before saving.", chinese: "请先选择或输入模型。")
            return
        }
        let secret = draftKey
        if secret != nil && key.trimmingCharacters(in: .whitespacesAndNewlines).count < OnboardingFlow.minimumAPIKeyLength {
            model.notice = appText("A chave é curta demais. Confira e tente novamente.", "The key is too short. Check it and try again.", chinese: "密钥过短，请检查后重试。")
            return
        }
        do {
            let provider = try entry(listing: false)
            key = ""
            model.perform {
                try await model.save(provider, key: secret)
                done(provider.id)
            }
        } catch { model.notice = appText("Confira o nome, o endereço e o modelo do provedor.", "Check the provider's name, address, and model.", chinese: "请检查服务商名称、地址和模型。") }
    }

    private func entry(listing: Bool) throws -> ConfiguredProvider {
        var entry = try model.newProvider(kind, title: title, address: address,
                              name: listing && selected.isEmpty ? "models" : selected)
        if kind == .deepSeek { entry.deepSeekEffort = effort }
        return entry
    }
}

@MainActor @Observable
final class ModelListing {
    struct Catalog: Identifiable {
        let id = UUID()
        let names: [String]

        func matching(_ search: String) -> [String] {
            let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
            return query.isEmpty ? names : names.filter { $0.localizedStandardContains(query) }
        }
    }

    var catalog: Catalog?
    private(set) var error: String?
    private var request: Task<Void, Never>?
    var loading: Bool { request != nil }

    func load(model: ShellModel, draft: () throws -> (ConfiguredProvider, Secret?)) {
        guard model.ready, !model.busy, !loading else { return }
        error = nil
        do {
            let (entry, key) = try draft()
            request = Task {
                let names = await model.availableModels(entry, key: key)
                guard !Task.isCancelled else { return }
                request = nil
                if names.isEmpty { error = model.notice }
                else { catalog = Catalog(names: names) }
            }
        } catch {
            self.error = appText("Confira o nome e o endereço do provedor antes de listar os modelos.", "Check the provider's name and address before listing models.", chinese: "获取模型列表前请检查服务商名称和地址。")
            model.notice = self.error
        }
    }

    func cancel() {
        request?.cancel()
        error = nil
        request = nil
        catalog = nil
    }
}

struct ModelBestPicker: View {
    @Binding var name: String

    var body: some View {
        HStack {
            Button("MiniCPM5") { name = ProvidersConfiguration.modelBestText }
            Button("MiniCPM-V") { name = ProvidersConfiguration.modelBestVision }
            Text(ConfiguredProvider.modelBestSupportsImages(name)
                 ? appText("Texto e imagens", "Text and images", chinese: "支持文字和图片")
                 : appText("Só texto", "Text only", chinese: "仅发送文字"))
                .font(.caption)
        }
    }
}

struct DeepSeekPicker: View {
    @Binding var name: String
    @Binding var effort: String

    var body: some View {
        HStack {
            Button("Flash") { name = DeepSeekModels.flash }
            Button("Pro") { name = DeepSeekModels.pro }
            Text(DeepSeekModels.supportsImages(name)
                 ? appText("Texto e imagens", "Text and images", chinese: "支持文字和图片")
                 : appText("Só texto. Para imagens, escolha Flash.", "Text only. Choose Flash for images.", chinese: "仅支持文字。如需图片，请选择 Flash。"))
                .font(.caption)
        }
        Picker(appText("Esforço de raciocínio", "Reasoning effort", chinese: "思考强度"), selection: $effort) {
            Text(appText("Padrão", "Default", chinese: "默认")).tag("")
            Text(appText("Desligado", "Off", chinese: "关闭")).tag("none")
            Text(appText("Baixo", "Low", chinese: "低")).tag("low")
            Text(appText("Alto", "High", chinese: "高")).tag("high")
            Text(appText("Máximo", "Maximum", chinese: "最高")).tag("max")
        }
    }
}

struct ProviderModelField: View {
    let model: ShellModel
    @Binding var name: String
    let canList: Bool
    var discoveryKey = ""
    var listingEnabled = true
    var providerID: ProviderID?
    @State var listing = ModelListing()
    let draft: () throws -> (ConfiguredProvider, Secret?)

    var body: some View {
        @Bindable var state = listing
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                TextField(appText("Modelo", "Model", chinese: "模型"), text: $name)
                if canList {
                    Button {
                        listing.load(model: model, draft: draft)
                    } label: {
                        Label(appText("Listar modelos", "List Models", chinese: "获取模型列表"), systemImage: "list.bullet").labelStyle(DobraLabel())
                            .opacity(listing.loading ? 0 : 1)
                    }
                    .buttonStyle(SetupButtonStyle()).fixedSize()
                    .disabled(!listingEnabled || listing.loading || model.busy)
                    .accessibilityLabel(listing.loading ? appText("Carregando…", "Loading…", chinese: "正在加载…") : appText("Listar modelos", "List Models", chinese: "获取模型列表"))
                    .overlay {
                        if listing.loading {
                            HStack(spacing: 7) {
                                MareProgress()
                                Text(appText("Carregando…", "Loading…", chinese: "正在加载…")).font(.system(size: 13, weight: .medium))
                            }
                            .allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                    // The presentation carries its data. A boolean alone can capture the empty first render.
                    .popover(item: $state.catalog) { catalog in
                        ModelPicker(catalog: catalog, selected: name) { choice in
                            guard listing.catalog?.id == catalog.id else { return }
                            listing.catalog = nil
                            name = choice
                        }
                    }
                }
            }
            if let error = listingError {
                SetupWarning(message: error)
            }
        }
        .task(id: discoveryKey) {
            listing.cancel()
            guard discoveryKey.trimmingCharacters(in: .whitespacesAndNewlines).count >= OnboardingFlow.minimumAPIKeyLength else { return }
            do { try await Task.sleep(for: .milliseconds(800)) } catch { return }
            guard !Task.isCancelled, listingEnabled, listing.catalog == nil else { return }
            listing.load(model: model, draft: draft)
        }
        .onDisappear { listing.cancel() }
    }

    private var listingError: String? {
        if let providerID { return model.modelListErrors[providerID] }
        return listing.error
    }
}
