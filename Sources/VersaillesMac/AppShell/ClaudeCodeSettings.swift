import SwiftUI
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime

extension ShellModel {
    var claudeEntry: ConfiguredProvider? {
        configuration.providers.first { $0.type == .claudeCodeSubscription }
    }

    func refreshClaudeState() async {
        claudeState = nil
        let state = await claudeCode.state()
        guard !Task.isCancelled else { return }
        claudeState = state
    }

    func saveClaude(model: String, enabled: Bool, acceptingRisk: Bool = false) async throws {
        guard !enabled || acceptingRisk || claudeCode.consent.isAccepted else {
            throw VersaillesError.invalidInput("Claude subscription requires consent")
        }
        let proposed = try claudeCode.choosingModel(model, in: configuration)
        guard var entry = proposed.providers.first(where: { $0.type == .claudeCodeSubscription }) else {
            throw VersaillesError.invalidInput("Missing Claude subscription")
        }
        entry.enabled = enabled
        try await save(entry)
        if !enabled {
            await claudeCode.revokeRisk()
            claudeState = .riskNotAccepted
        } else if acceptingRisk {
            claudeCode.acceptRisk()
            claudeState = nil
        }
        notice = appText("Ajustes do provedor salvos.", "Provider settings saved.", chinese: "服务商设置已保存。")
    }
}

enum ClaudeCodeLabels {
    static func model(_ name: String) -> String {
        switch name {
        case ConfiguredProvider.defaultClaudeCodeModel: "Haiku 5.5"
        case "sonnet": "Sonnet 5.5"
        case "opus": "Opus 5.5"
        default: name
        }
    }

    static func status(_ state: ClaudeCodeSubscriptionModel.State?) -> String {
        switch state {
        case .riskNotAccepted: appText("Aceite pendente", "Consent required", chinese: "需要同意")
        case .notInstalled: appText("Não instalado", "Not installed", chinese: "未安装")
        case .notSignedIn: appText("Não conectado", "Signed out", chinese: "未登录")
        case .ready: appText("Pronto", "Ready", chinese: "就绪")
        case nil: appText("Verificando…", "Checking…", chinese: "正在检查…")
        }
    }
}

struct ClaudeCodeNoticeSheet: View {
    let cancel: () -> Void
    let accept: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(ClaudeCodeRiskNotice.title(), systemImage: "exclamationmark.triangle.fill")
                .labelStyle(DobraLabel()).font(.title3.bold())
            Text(ClaudeCodeRiskNotice.body())
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(ClaudeCodeRiskNotice.cancelButton(), action: cancel)
                    .keyboardShortcut(.cancelAction)
                Button(ClaudeCodeRiskNotice.acceptButton(), action: accept)
                    .buttonStyle(SetupButtonStyle(prominent: true))
            }
        }
        .buttonStyle(SetupButtonStyle())
        .padding(24).frame(width: 464)
    }
}

struct ClaudeCodeEditor: View {
    let model: ShellModel
    let entry: ConfiguredProvider?
    let done: (ProviderID?) -> Void
    @State private var showingNotice = false
    @State private var testing = false
    @State private var result: ClaudeCodeSubscriptionModel.TestResult?
    @Environment(\.colorScheme) private var scheme

    private var active: Bool { entry?.enabled == true && model.claudeState != .riskNotAccepted }
    private var selected: String { entry?.model ?? ConfiguredProvider.defaultClaudeCodeModel }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button(action: { done(nil) }) { Label(appText("Lista", "List", chinese: "列表"), systemImage: "arrow.left").labelStyle(DobraLabel()) }
                Text(NewProvider.claudeCode.title).font(.headline)
                Spacer()
                Toggle(appText("Ativo", "Enabled", chinese: "已启用"), isOn: Binding(get: { active }, set: { on in
                    if on { showingNotice = true }
                    else { save(enabled: false) }
                })).disabled(testing)
            }
            if active {
                connection
            } else {
                SetupWarning(message: ClaudeCodeSubscriptionModel.message(for: .riskNotAccepted) ?? "")
                Button(appText("Ver aviso", "View notice", chinese: "查看说明")) { showingNotice = true }
            }
            SetupTabs(options: ClaudeCodeSubscriptionModel.suggestedModels.map { ($0, ClaudeCodeLabels.model($0)) },
                      selection: Binding(get: { selected }, set: { save(enabled: true, name: $0) }))
                .accessibilityLabel(appText("Modelo", "Model", chinese: "模型"))
                .disabled(!active || testing)
            if active {
                HStack {
                    Button(OnboardingStrings.testConnectionLabel(locale: .system())) { testing = true }
                        .buttonStyle(SetupButtonStyle(prominent: true))
                        .disabled(testing || model.claudeState == nil)
                    Spacer()
                    Button(appText("Ver aviso de novo", "View notice again", chinese: "再次查看说明")) { showingNotice = true }
                        .font(.callout).buttonStyle(.plain).foregroundStyle(Color.setupAccent)
                }
                Text(appText("O teste usa o limite do seu plano.", "The test counts toward your plan’s usage limit.", chinese: "测试会占用你套餐的用量额度。"))
                    .font(.caption).foregroundStyle(Color.setupSecondary)
            }
        }
        .dobraSurface()
        .onAppear { if entry == nil { showingNotice = true } }
        .sheet(isPresented: $showingNotice) {
            ClaudeCodeNoticeSheet(cancel: {
                showingNotice = false
                if entry == nil { done(nil) }
            }) {
                showingNotice = false
                if !active { save(enabled: true, acceptingRisk: true) }
            }
        }
        .task(id: testing) {
            guard testing else { return }
            let response = await model.claudeCode.testConnection(model: selected)
            guard !Task.isCancelled else { return }
            let state = response.isSuccess ? ClaudeCodeSubscriptionModel.State.ready : await model.claudeCode.state()
            guard !Task.isCancelled else { return }
            model.claudeState = state
            result = response
            testing = false
        }
    }

    @ViewBuilder private var connection: some View {
        if testing || model.claudeState == nil {
            HStack {
                MareProgress().accessibilityHidden(true)
                Text(testing ? appText("Testando conexão…", "Testing connection…", chinese: "正在测试连接…")
                     : ClaudeCodeLabels.status(nil))
            }
        } else if let result, !result.isSuccess {
            SetupWarning(message: result.message)
        } else if let state = model.claudeState, let message = ClaudeCodeSubscriptionModel.message(for: state) {
            SetupWarning(message: message)
        } else {
            Label(result?.message ?? ClaudeCodeLabels.status(.ready), systemImage: "checkmark.circle.fill")
                .labelStyle(DobraLabel()).font(.callout.weight(.medium))
                .foregroundStyle(Color(dobra: scheme == .dark ? 0x63e4a4 : 0x087542))
        }
    }

    private func save(enabled: Bool, name: String? = nil, acceptingRisk: Bool = false) {
        model.perform {
            try await model.saveClaude(model: name ?? selected, enabled: enabled, acceptingRisk: acceptingRisk)
            if entry == nil { done(model.claudeEntry?.id) }
            result = nil
        }
    }
}
