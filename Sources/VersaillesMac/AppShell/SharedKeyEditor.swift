import SwiftUI
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime

extension SharedKeyService.Use {
    var switchTitle: String {
        self == .decision ? appText("Usar para decidir", "Use for deciding", chinese: "用于决策") : appText("Usar para escrever", "Use for writing", chinese: "用于写作")
    }
}

/// What the form of a shared key service holds until it is saved.
@Observable @MainActor
final class SharedKeyDraft {
    let service: SharedKeyService
    let uses: [SharedKeyService.Use]
    var chosen: Set<SharedKeyService.Use>
    var names: [SharedKeyService.Use: String]
    /// A key typed after a test may belong to another account.
    var key = "" { didSet { if key != oldValue { asked = false } } }
    private(set) var keySaved = false
    /// The person wants another key, and the saved one stays as it is for whoever uses it.
    private(set) var ownKey = false
    private(set) var plan: OpenCodePlan
    private(set) var planIsByHand = false
    /// The account answered which plan this key has.
    private(set) var found = false
    @ObservationIgnored private var asked = false { didSet { if !asked { found = false } } }
    @ObservationIgnored private var suggested: [SharedKeyService.Use: String]

    init(model: ShellModel, service: SharedKeyService, uses: [SharedKeyService.Use]) {
        self.service = service
        self.uses = uses
        let entries = uses.map { model.entry(turningOn: $0, of: service) }
        chosen = Set(uses)
        suggested = Dictionary(uniqueKeysWithValues: zip(uses, entries.map(\.model)))
        names = suggested
        plan = entries.lazy.compactMap(\.openCodePlan).first ?? .balance
    }

    var needsKey: Bool { !keySaved || ownKey }
    var secret: Secret? { needsKey && !key.isEmpty ? Secret(key) : nil }
    var canSave: Bool {
        !chosen.isEmpty && !chosen.contains { name(of: $0).isEmpty } && !(ownKey && key.isEmpty)
    }

    func name(of use: SharedKeyService.Use) -> String {
        (names[use] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func entry(for use: SharedKeyService.Use, model: ShellModel) -> ConfiguredProvider {
        let name = name(of: use)
        return model.entry(turningOn: use, of: service, model: name.isEmpty ? nil : name,
                           ownKey: ownKey, plan: service == .openCode ? plan : nil)
    }

    func lookForSavedKey(model: ShellModel) async {
        for use in uses where await !model.hasSavedKey(for: service.preset(use), of: service) { return }
        keySaved = true
    }

    func useAnotherKey(_ another: Bool) {
        ownKey = another
        key = ""
        asked = false
    }

    func choose(_ plan: OpenCodePlan) {
        self.plan = plan
        planIsByHand = true
        asked = false
    }

    /// Proves the key at no cost, then sets the plan and the models by what the account has.
    func test(model: ShellModel) {
        guard service == .openCode, !tooShort(model) else { return }
        let secret = secret
        model.perform { [self] in
            let entry = entry(for: uses[0], model: model)
            let (report, account) = await model.openCodeTester(for: entry, key: secret).checkOpenCodeKey(entry)
            if report.isSuccess { try await adopt(account, key: secret, model: model) }
            model.notice = report.messagePtBR
        }
    }

    func save(model: ShellModel, done: @escaping () -> Void) {
        guard model.ready, !model.busy, canSave, !tooShort(model) else { return }
        // The field keeps the key if a model is refused, and loses it if the form closes: from here on, this copy.
        let secret = secret
        model.perform { [self] in
            if service == .openCode, !asked, secret != nil || keySaved {
                let entry = entry(for: uses[0], model: model)
                try await adopt(model.openCodeTester(for: entry, key: secret).openCodeAccount(for: entry), key: secret, model: model)
            }
            try await model.save(uses.filter(chosen.contains).map { entry(for: $0, model: model) }, key: secret)
            done()
        }
    }

    private func adopt(_ account: ProviderConnectionTester.OpenCodeAccount?, key secret: Secret?, model: ShellModel) async throws {
        let typed = key
        if let account, !planIsByHand { plan = account.plan }
        let entry = entry(for: uses[0], model: model)
        if let models = await model.openCodeModels(for: entry, key: secret) {
            // A name the person typed is theirs; `save` refuses it when it does not work.
            for use in uses where name(of: use) == suggested[use] {
                guard let name = models.suggestion(for: self.entry(for: use, model: model)) else {
                    if chosen.contains(use) { throw UnsuitableModel(group: use.group, plan: plan) }
                    continue
                }
                suggested[use] = name
                names[use] = name
            }
        }
        // Another key typed meanwhile was not asked about.
        guard typed == key else { return }
        asked = true
        found = account != nil
    }

    private func tooShort(_ model: ShellModel) -> Bool {
        guard secret != nil, key.trimmingCharacters(in: .whitespacesAndNewlines).count < OnboardingFlow.minimumAPIKeyLength else { return false }
        model.notice = appText("A chave é curta demais. Confira e tente novamente.", "The key is too short. Check it and try again.", chinese: "密钥过短，请检查后重试。")
        return true
    }
}

/// Adds a service whose one key decides and writes: the key once, and a model for each use.
struct SharedKeyEditor: View {
    let model: ShellModel
    let service: SharedKeyService
    let uses: [SharedKeyService.Use]
    let done: () -> Void
    @State private var draft: SharedKeyDraft

    init(model: ShellModel, service: SharedKeyService, uses: [SharedKeyService.Use], done: @escaping () -> Void) {
        self.init(model: model, draft: SharedKeyDraft(model: model, service: service, uses: uses), done: done)
    }

    init(model: ShellModel, draft: SharedKeyDraft, done: @escaping () -> Void) {
        self.model = model
        service = draft.service
        uses = draft.uses
        self.done = done
        _draft = State(initialValue: draft)
    }

    var body: some View {
        @Bindable var fields = draft
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text(service.displayName).font(.headline)
                Spacer()
                Button(appText("Cancelar", "Cancel", chinese: "取消"), action: done)
            }
            if draft.needsKey {
                SecureField(appText("Chave de API", "API key", chinese: "API 密钥"), text: $fields.key).privacySensitive().onSubmit(save)
                HStack {
                    ProviderKeyLink(entry: service.preset(.decision))
                    if draft.ownKey {
                        Button(appText("Usar a chave salva", "Use the saved key", chinese: "使用已保存的密钥")) { draft.useAnotherKey(false) }.disabled(model.busy)
                    }
                    Spacer()
                    Text(appText("A chave só vai para \(service.host).", "The key only goes to \(service.host).", chinese: "密钥只会发送到 \(service.host)。"))
                        .font(.caption).foregroundStyle(Color.setupSecondary)
                }
            } else {
                HStack {
                    Text(appText("Usa a chave do \(service.displayName) que já está salva.", "Uses the \(service.displayName) key that is already saved.", chinese: "使用已保存的 \(service.displayName) 密钥。"))
                        .font(.callout).foregroundStyle(Color.setupSecondary)
                    Spacer()
                    Button(appText("Usar outra chave", "Use Another Key", chinese: "使用其他密钥")) { draft.useAnotherKey(true) }.disabled(model.busy)
                }
            }
            if service == .openCode {
                OpenCodePlanField(plan: draft.plan, note: planNote, choose: draft.choose).disabled(model.busy)
            }
            ForEach(uses, id: \.self) { use in
                if uses.count > 1 {
                    Toggle(use.switchTitle, isOn: Binding(
                        get: { draft.chosen.contains(use) },
                        set: { on in if on { draft.chosen.insert(use) } else { draft.chosen.remove(use) } }
                    ))
                } else {
                    Text(use.switchTitle).font(.callout.weight(.medium))
                }
                if draft.chosen.contains(use) {
                    ProviderModelField(model: model, name: name(for: use), canList: true) {
                        (draft.entry(for: use, model: model), draft.secret)
                    }
                }
            }
            HStack {
                Button(appText("Salvar provedor", "Save Provider", chinese: "保存服务商"), action: save)
                    .buttonStyle(SetupButtonStyle(prominent: true))
                    .disabled(!draft.canSave)
                if service == .openCode {
                    Button(appText("Testar chave", "Test Key", chinese: "测试密钥")) { draft.test(model: model) }
                        .disabled(draft.needsKey && draft.key.isEmpty)
                }
            }
        }
        .dobraSurface()
        .task { await draft.lookForSavedKey(model: model) }
        .onDisappear { draft.key = "" }
    }

    private var planNote: String {
        if draft.planIsByHand { return appText("Escolhido por você.", "Chosen by you.", chinese: "由你选择。") }
        guard draft.found else {
            return appText("O Versailles descobre ao testar ou salvar a chave.", "Versailles finds out when it tests or saves the key.", chinese: "Versailles 会在测试或保存密钥时确认。")
        }
        return draft.plan == .go ? appText("Esta chave tem o plano Go.", "This key has the Go plan.", chinese: "此密钥使用 Go 套餐。")
            : appText("Esta chave usa o saldo da API.", "This key uses the API balance.", chinese: "此密钥使用 API 余额。")
    }

    private func name(for use: SharedKeyService.Use) -> Binding<String> {
        Binding(get: { draft.names[use] ?? "" }, set: { draft.names[use] = $0 })
    }

    private func save() { draft.save(model: model, done: done) }
}

extension OpenCodePlan {
    var title: String {
        self == .go ? appText("Plano Go", "Go Plan", chinese: "Go 套餐") : appText("Saldo da API", "API Balance", chinese: "API 余额")
    }
}

/// What pays for OpenCode, found by the app and open to change.
struct OpenCodePlanField: View {
    let plan: OpenCodePlan
    var note: String?
    let choose: (OpenCodePlan) -> Void

    var body: some View {
        HStack {
            Picker(appText("Pago com", "Paid with", chinese: "付款方式"), selection: Binding(get: { plan }, set: { if $0 != plan { choose($0) } })) {
                ForEach([OpenCodePlan.balance, .go], id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented).fixedSize()
            if let note { Text(note).font(.caption).foregroundStyle(Color.setupSecondary) }
        }
    }
}

/// In the editor of one use: the same key can do the other one too.
struct SharedKeyNotes: View {
    let model: ShellModel
    let entry: ConfiguredProvider

    var body: some View {
        if let service = entry.sharedKeyService, let use = SharedKeyService.Use.allCases.first(where: { $0.group == entry.functionGroup }) {
            let other = use.other
            if model.configuration.missingUses(of: service).contains(other) {
                Button(other == .decision ? appText("Usar esta chave também para decidir", "Use this key for deciding too", chinese: "也用此密钥决策")
                    : appText("Usar esta chave também para escrever", "Use this key for writing too", chinese: "也用此密钥写作")) {
                    model.perform { try await model.turnOn(other, of: service, withKeyOf: entry) }
                }
            } else {
                Text(other == .decision ? appText("A mesma chave também serve para decidir.", "The same key also works for deciding.", chinese: "同一密钥也可用于决策。")
                    : appText("A mesma chave também serve para escrever.", "The same key also works for writing.", chinese: "同一密钥也可用于写作。"))
                    .font(.caption).foregroundStyle(Color.setupSecondary)
            }
        }
    }
}

/// A model that cannot do what the entry is for, or that the Go plan does not have on.
struct UnsuitableModel: Error {
    /// Nil when nothing in the account's list serves.
    var model: String?
    let group: ProviderFunctionGroup
    /// Set when the account's list, and not the kind of model, is the reason.
    var plan: OpenCodePlan?

    var message: String {
        guard let model else {
            return group == .decision
                ? appText("Esta conta do OpenCode não tem nenhum modelo de decisão ligado. Ligue um em opencode.ai/console ou desligue “Usar para decidir”.", "This OpenCode account has no decision model turned on. Turn one on at opencode.ai/console or turn off “Use for deciding”.", chinese: "这个 OpenCode 账户没有开启决策模型。请在 opencode.ai/console 开启一个，或关闭“用于决策”。")
                : appText("Esta conta do OpenCode não tem nenhum modelo de texto que o Versailles saiba usar. Ligue um em opencode.ai/console ou desligue “Usar para escrever”.", "This OpenCode account has no text model that Versailles can use. Turn one on at opencode.ai/console or turn off “Use for writing”.", chinese: "这个 OpenCode 账户没有 Versailles 可用的文本模型。请在 opencode.ai/console 开启一个，或关闭“用于写作”。")
        }
        if plan == .go {
            return appText("O modelo \(model) não está ligado no plano Go desta conta. Ligue-o em opencode.ai/console ou escolha um da lista.", "The model \(model) isn't turned on in this account's Go plan. Turn it on at opencode.ai/console or choose one from the list.", chinese: "模型 \(model) 未在此账户的 Go 套餐中开启。请在 opencode.ai/console 开启，或从列表中另选一个。")
        }
        return group == .decision
            ? appText("O modelo \(model) não serve para decidir. Escolha um da lista.", "The model \(model) doesn't work for deciding. Choose one from the list.", chinese: "模型 \(model) 不能用于决策。请从列表中另选一个。")
            : appText("O modelo \(model) não funciona no Versailles. Escolha um da lista.", "The model \(model) doesn't work in Versailles. Choose one from the list.", chinese: "模型 \(model) 不能在 Versailles 中使用。请从列表中另选一个。")
    }
}

extension ShellModel {
    func turnOn(_ use: SharedKeyService.Use, of service: SharedKeyService, withKeyOf chosen: ConfiguredProvider? = nil) async throws {
        var entry = entry(turningOn: use, of: service, withKeyOf: chosen)
        if let plan = entry.openCodePlan, let models = await openCodeModels(for: entry, key: nil) {
            guard let name = models.suggestion(for: entry) else { throw UnsuitableModel(group: use.group, plan: plan) }
            entry.model = name
        }
        try await save(entry)
    }

    /// Of several entries of the service, a new use reads the key of one that works, not of one without a key.
    /// `chosen` comes first when it works.
    func entry(
        turningOn use: SharedKeyService.Use, of service: SharedKeyService, model: String? = nil, withKeyOf chosen: ConfiguredProvider? = nil,
        ownKey: Bool = false, plan: OpenCodePlan? = nil
    ) -> ConfiguredProvider {
        let working = ((chosen.map { [$0] } ?? []) + configuration.providers).first { entry in
            entry.enabled && entry.sharedKeyService == service && !issues.contains { $0.providerID == entry.id }
        }
        return configuration.entry(turningOn: use, of: service, model: model, workingKey: working?.secretRef, ownKey: ownKey, plan: plan)
    }

    /// The service of a text model already working whose key could decide too, while no decision key is saved.
    var writerThatCanDecide: SharedKeyService? {
        SharedKeyService.allCases.first { service in
            configuration.missingUses(of: service) == [.decision] && configuration.providers.contains { entry in
                entry.enabled && entry.sharedKeyService == service && !issues.contains { $0.providerID == entry.id }
            }
        }
    }

    func hasSavedKey(for preset: ConfiguredProvider, of service: SharedKeyService) async -> Bool {
        let use = SharedKeyService.Use.allCases.first { $0.group == preset.functionGroup } ?? .decision
        let entry = entry(turningOn: use, of: service)
        guard configuration.mayUseSavedKey(entry), let ref = entry.secretRef else { return false }
        return ((try? await secrets.secret(for: ref))?.reveal().isEmpty == false)
    }

    /// Reads the pasted key, or the saved one only when `entry` may use it.
    func openCodeTester(for entry: ConfiguredProvider, key: Secret?, timeout: Duration = .seconds(10)) -> ProviderConnectionTester {
        let store: any SecretStore = key == nil && configuration.mayUseSavedKey(entry)
            ? secrets : DraftSecret(reference: entry.secretRef, value: key)
        return ProviderConnectionTester(secretStore: store, transport: modelTransport, timeout: timeout)
    }

    /// The models of this key's account, or nil when the list cannot be read.
    func openCodeModels(for entry: ConfiguredProvider, key: Secret?) async -> [ProviderModelInfo]? {
        guard case let .loaded(models) = await openCodeTester(for: entry, key: key, timeout: .seconds(3)).catalog(for: entry) else { return nil }
        return models
    }

    /// The entries with the route and the capabilities of their models. OpenCode's list says both; when it cannot
    /// be read, the name decides.
    func fitted(_ entries: [ConfiguredProvider], key: Secret?) async throws -> [ConfiguredProvider] {
        struct Account: Hashable { let plan: OpenCodePlan, ref: SecretRef? }
        var lists: [Account: [ProviderModelInfo]?] = [:]
        var result: [ConfiguredProvider] = []
        for entry in entries {
            guard let plan = entry.openCodePlan else {
                result.append(entry.fitted())
                continue
            }
            if configuration.providers.contains(where: {
                $0.id == entry.id && $0.model == entry.model && $0.baseURL == entry.baseURL
            }) {
                result.append(entry)
                continue
            }
            let account = Account(plan: plan, ref: entry.secretRef)
            if lists[account] == nil { lists[account] = .some(await openCodeModels(for: entry, key: key)) }
            let models = lists[account] ?? nil
            let info = models?.first { $0.id == entry.model }
            if let info, !info.serves(entry) { throw UnsuitableModel(model: entry.model, group: entry.functionGroup) }
            if models != nil, info == nil, plan == .go { throw UnsuitableModel(model: entry.model, group: entry.functionGroup, plan: .go) }
            result.append(entry.fitted(to: info))
        }
        return result
    }

    /// `entry` and whoever shares its key, paid the way the new key's account pays.
    func following(_ key: Secret, in entry: ConfiguredProvider) async -> [ConfiguredProvider] {
        guard let account = await openCodeTester(for: entry, key: key).openCodeAccount(for: entry) else { return [entry] }
        let others = configuration.providers.filter {
            $0.id != entry.id && $0.secretRef == entry.secretRef && $0.openCodePlan != nil && $0.openCodePlan != account.plan
        }.map { $0.paid(by: account.plan) }
        let first = entry.paid(by: account.plan)
        guard !others.isEmpty, let models = await openCodeModels(for: first, key: key) else { return [first] + others }
        // The person is not looking at these: a model the account does not have gives way to one it has.
        return [first] + others.map { other in
            guard let name = models.suggestion(for: other) else { return other }
            var copy = other
            copy.model = name
            return copy
        }
    }
}
