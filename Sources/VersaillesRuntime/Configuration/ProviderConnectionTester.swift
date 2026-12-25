import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders

/// Why a real connection check failed. Raw values double as closed persisted codes.
public enum ProviderConnectionFailure: String, Hashable, Codable, Sendable {
    case invalidConfiguration
    case missingSecret
    case secretStoreError
    case rejectedKey
    case insufficientBalance
    case endpointNotFound
    case serverError
    case unreachable
    case timeout
    case noFreeEndpoint
    case decoding
    case cancelled
    /// The provider understood the request and refused it (HTTP 400/422 and other
    /// non-transient 4xx). Retrying the same request cannot help.
    case requestRejected
    /// HTTP 429: transient, the provider asked the client to slow down.
    case rateLimited
}

/// Outcome of one real connection check against a configured provider.
/// Contains no secret values in any field.
public struct ProviderConnectionReport: Hashable, Codable, Sendable {
    public var providerID: ProviderID
    public var isSuccess: Bool
    public var failure: ProviderConnectionFailure?
    public var httpStatus: Int?
    /// Ready-to-show message in the person's language, always secret-free.
    public var messagePtBR: String
    /// Consulted endpoint path (never carries the key), when a request was made.
    public var checkedEndpoint: String?
    /// True when checking this provider costs money (Jev). On the default test
    /// nothing was called; see `performedPaidCall`.
    public var mayCostMoney: Bool
    /// True only when the explicit paid Jev call was actually performed.
    public var performedPaidCall: Bool

    public init(
        providerID: ProviderID,
        isSuccess: Bool,
        failure: ProviderConnectionFailure? = nil,
        httpStatus: Int? = nil,
        messagePtBR: String,
        checkedEndpoint: String? = nil,
        mayCostMoney: Bool = false,
        performedPaidCall: Bool = false
    ) {
        self.providerID = providerID
        self.isSuccess = isSuccess
        self.failure = failure
        self.httpStatus = httpStatus
        self.messagePtBR = messagePtBR
        self.checkedEndpoint = checkedEndpoint
        self.mayCostMoney = mayCostMoney
        self.performedPaidCall = performedPaidCall
    }
}

/// One model returned by a provider's model list, with whatever the spec sheet exposed.
public struct ProviderModelInfo: Hashable, Codable, Sendable {
    public var id: String
    public var displayName: String?
    public var supportsImageInput: Bool
    public var supportsTools: Bool
    public var contextWindowTokens: Int?
    /// The entry's `type` field (e.g. QuebraGalho image/video models), when present.
    public var kind: String?
    /// Normalized raw fragments from the spec sheet (capability names, endpoints).
    public var capabilityHints: [String]
    /// How the app talks to this text model, when the list declares routes and one of them is known here.
    public var textRoute: TextModelRoute?
    /// The list declares a price of zero for text in and out.
    public var isFree: Bool

    public init(
        id: String,
        displayName: String? = nil,
        supportsImageInput: Bool = false,
        supportsTools: Bool = false,
        contextWindowTokens: Int? = nil,
        kind: String? = nil,
        capabilityHints: [String] = [],
        textRoute: TextModelRoute? = nil,
        isFree: Bool = false
    ) {
        self.id = id
        self.displayName = displayName
        self.supportsImageInput = supportsImageInput
        self.supportsTools = supportsTools
        self.contextWindowTokens = contextWindowTokens
        self.kind = kind
        self.capabilityHints = capabilityHints
        self.textRoute = textRoute
        self.isFree = isFree
    }
}

/// Result of listing a provider's models. `.unavailable` carries the report the
/// UI should explain; the UI falls back to a free-text model field in that case.
public enum ModelListResult: Hashable, Sendable {
    case loaded([ProviderModelInfo])
    case unavailable(ProviderConnectionReport)
}

/// Real, cheap connection checks for configured providers.
///
/// The default `test(_:)` never performs a paid call: Jev has no free endpoint
/// (only `POST /v1/systemone`), so it reports `noFreeEndpoint` without touching
/// the network; OpenCode is asked with a model that costs nothing. The separate `testJevWithRealCall(_:)` performs exactly one
/// minimal paid call and must only be invoked from an explicit user action.
/// Reports never contain the resolved secret: messages are fixed pt-BR strings
/// (status codes aside) and any transport error text is scrubbed first.
public struct ProviderConnectionTester: Sendable {
    public static let defaultTimeout: Duration = .seconds(10)

    private let secretStore: any SecretStore
    private let transport: any HTTPTransport
    private let chatGPTGate: ChatGPTSessionGate
    private let timeout: Duration
    private let claudeCodeConsent: ClaudeCodeRiskConsent
    private let claudeCodeDiscovery: ClaudeCodeDiscovery

    public init(
        secretStore: any SecretStore,
        transport: any HTTPTransport,
        timeout: Duration = ProviderConnectionTester.defaultTimeout,
        chatGPTGate: ChatGPTSessionGate = .shared,
        claudeCodeConsent: ClaudeCodeRiskConsent = ClaudeCodeRiskConsent(),
        claudeCodeDiscovery: ClaudeCodeDiscovery = ClaudeCodeDiscovery()
    ) {
        self.claudeCodeConsent = claudeCodeConsent
        self.claudeCodeDiscovery = claudeCodeDiscovery
        self.chatGPTGate = chatGPTGate
        self.secretStore = secretStore
        self.transport = transport
        self.timeout = timeout
    }

    /// Title of the explicit paid Jev action, in the system language.
    public static func realCallActionTitlePtBR() -> String {
        appText("Testar com chamada real (pode custar centavos)", "Test with a Real Call (May Cost a Few Cents)", chinese: "实际调用测试（可能产生少量费用）")
    }

    // MARK: - Default (free) test

    /// Runs the cheapest network check for `entry` with a short deadline.
    /// Never throws; the secret is only sent as an auth header, never logged.
    public func test(_ entry: ConfiguredProvider) async -> ProviderConnectionReport {
        // Same validator as persistence (`ConfigurationStore`/`ProviderFactory`):
        // an entry the store would refuse must never reach the network with a key.
        if let invalid = invalidConfigurationReport(for: entry, mayCostMoney: entry.needsPaidTest) {
            return invalid
        }
        if entry.type == .doubaoASR || entry.type == .doubaoTTS {
            return Self.report(providerID: entry.id, failure: .noFreeEndpoint,
                               message: appText("Teste por voz após salvar. Pode haver cobrança.",
                                                "Test by voice after saving. Charges may apply.",
                                                chinese: "保存后请实际测试语音服务，可能产生费用。"), mayCostMoney: true)
        }
        if entry.sharedKeyService == .openCode {
            let (report, account) = await checkOpenCodeKey(entry)
            return Self.comparing(report, of: entry, with: account)
        }
        if entry.type == .apple {
            return Self.report(
                providerID: entry.id, isSuccess: true,
                message: appText("Este provedor roda no próprio Mac: não precisa de conexão nem de chave.", "This provider runs on your Mac, so it needs no connection and no key.", chinese: "此服务在 Mac 上运行，无需联网或提供密钥。")
            )
        }
        if entry.type == .claudeCodeSubscription {
            return await ClaudeCodeSubscriptionSupport.test(entry, consent: claudeCodeConsent, discovery: claudeCodeDiscovery)
        }
        if entry.needsPaidTest {
            return Self.report(
                providerID: entry.id,
                failure: .noFreeEndpoint,
                message: appText("Este provedor não tem teste gratuito: testar a chave exige uma chamada de decisão (paga). Nada foi enviado. Se quiser, use “\(Self.realCallActionTitlePtBR())”.", "This provider has no free test: testing the key takes a paid decision call. Nothing was sent. If you want, use “\(Self.realCallActionTitlePtBR())”.", chinese: "此服务没有免费测试接口。验证密钥需要发起付费决策请求，目前未发送任何内容。如需继续，请选择“\(Self.realCallActionTitlePtBR())”。"),
                mayCostMoney: true
            )
        }

        guard let endpoint = modelsEndpoint(for: entry) else {
            return Self.report(
                providerID: entry.id, failure: .invalidConfiguration,
                message: appText("Endereço do provedor inválido. Confira o endereço digitado.", "Invalid provider address. Check the address you entered.", chinese: "服务商地址无效，请检查输入的地址。")
            )
        }

        switch await resolveSecret(for: entry) {
        case let .failure(report):
            return report
        case let .success(secret):
            let request = makeModelsRequest(endpoint: endpoint, entry: entry, secret: secret)
            switch await perform(request, providerID: entry.id, secret: secret) {
            case .success:
                return Self.report(
                    providerID: entry.id, isSuccess: true,
                    message: appText("Conexão funcionando. O servidor respondeu.", "Connection working. The server responded.", chinese: "连接成功，服务器已响应。"),
                    checkedEndpoint: endpoint.path
                )
            case let .failure(report):
                return await explainingChatGPT(report, for: entry, token: secret)
            }
        }
    }

    // MARK: - Explicit paid Jev call

    /// Performs exactly one minimal paid decision call in the Jev format. Only for `entry.type == .jev`; any other
    /// entry is refused without network I/O. This is the single entry point for a paid check, and it must stay user-triggered only.
    public func testJevWithRealCall(_ entry: ConfiguredProvider) async -> ProviderConnectionReport {
        guard entry.type == .jev else {
            return Self.report(
                providerID: entry.id, failure: .invalidConfiguration,
                message: appText("A chamada real de teste só existe para o Jev. Os demais provedores usam o teste normal, sem custo.", "The real test call is only for Jev. Other providers use the regular test, at no cost.", chinese: "实际调用测试仅适用于 Jev，其他服务商使用免费的常规测试。")
            )
        }

        if let invalid = invalidConfigurationReport(for: entry, mayCostMoney: true) {
            return invalid
        }

        guard let baseURL = entry.baseURL ?? URL(string: "https://api.typesafe.ai/v1"),
              let endpoint = Self.appendingPath(["systemone"], to: baseURL) else {
            return Self.report(
                providerID: entry.id, failure: .invalidConfiguration,
                message: appText("Endereço do provedor inválido. Confira o endereço digitado.", "Invalid provider address. Check the address you entered.", chinese: "服务商地址无效，请检查输入的地址。"),
                mayCostMoney: true, performedPaidCall: false
            )
        }

        switch await resolveSecret(for: entry) {
        case let .failure(report):
            var refused = report
            refused.mayCostMoney = true
            return refused
        case let .success(secret):
            let (outcome, recorder) = await askPing(of: entry.id, at: baseURL, model: entry.model, key: secret)
            let attempted = recorder.attempts > 0
            switch outcome {
            case .success:
                return Self.report(
                    providerID: entry.id, isSuccess: true,
                    message: entry.sharedKeyService == nil
                        ? appText("Conexão funcionando (foi feita uma chamada real mínima ao Jev).", "Connection working (one minimal real call was made to Jev).", chinese: "连接成功，已向 Jev 发起一次最小规模的实际调用。")
                        : appText("A chave funciona (foi feita uma chamada real mínima de decisão).", "The key works (one minimal real decision call was made).", chinese: "密钥可用，已发起一次最小规模的实际决策调用。"),
                    httpStatus: recorder.lastResponse?.statusCode,
                    checkedEndpoint: endpoint.path,
                    mayCostMoney: true, performedPaidCall: true
                )
            case let .failure(error):
                var failed: ProviderConnectionReport
                if let response = recorder.lastResponse, !(200..<300).contains(response.statusCode) {
                    if case let .failure(report) = mapStatus(
                        response, checkedEndpoint: endpoint.path, providerID: entry.id, secret: secret
                    ) {
                        failed = report
                    } else {
                        failed = mapError(error, providerID: entry.id, checkedEndpoint: endpoint.path)
                    }
                } else {
                    failed = mapError(error, providerID: entry.id, checkedEndpoint: endpoint.path)
                }
                failed.mayCostMoney = true
                failed.performedPaidCall = attempted
                return failed
            }
        }
    }

    /// One minimal decision, asked by the production `JevDecisionProvider` (through a recording transport) so the
    /// test body can never drift from what real decisions send.
    private func askPing(
        of id: ProviderID, at baseURL: URL, model: String, key: Secret?
    ) async -> (Result<DecisionResponse, any Error>, RecordingTransport) {
        let recorder = RecordingTransport(wrapping: transport)
        let provider = JevDecisionProvider(
            configuration: JevDecisionProvider.Configuration(
                id: id, baseURL: baseURL, model: model, apiKey: key, timeout: timeout
            ),
            transport: recorder
        )
        let decision = DecisionRequest(
            evidence: [NamedEvidence(key: "state", value: .text("ping"))],
            questions: ["ping": DecisionQuestion(instructions: "Is the state a connection test ping?", kind: .noul)]
        )
        let deadline = timeout
        do {
            let response = try await withThrowingTaskGroup(of: DecisionResponse.self) { group in
                group.addTask { try await provider.decide(decision) }
                group.addTask {
                    try await Task.sleep(for: deadline)
                    throw VersaillesError.timeout
                }
                guard let first = try await group.next() else { throw VersaillesError.timeout }
                group.cancelAll()
                return first
            }
            return (.success(response), recorder)
        } catch {
            return (.failure(error), recorder)
        }
    }

    // MARK: - OpenCode

    /// What an OpenCode key's account can pay with.
    public struct OpenCodeAccount: Hashable, Sendable {
        public var plan: OpenCodePlan
        /// One of the plan's limits is fully used.
        public var reachedLimit = false
    }

    /// A free decision model: any good key gets an answer at no cost, whatever the plan.
    static let openCodeFreeModel = "jev-1.13-free"

    /// Asks whether the key has the Go plan. Nil when there is no key or OpenCode did not answer.
    public func openCodeAccount(for entry: ConfiguredProvider) async -> OpenCodeAccount? {
        guard entry.sharedKeyService == .openCode, invalidConfigurationReport(for: entry) == nil,
              case let .success(secret?) = await resolveSecret(for: entry) else { return nil }
        let request = HTTPRequest(
            url: OpenCodePlan.goUsage, method: "GET",
            headers: ["Accept": "application/json", "Authorization": "Bearer \(secret.reveal())"], timeout: timeout
        )
        switch await perform(request, providerID: entry.id, secret: secret) {
        case let .success(response):
            let root = (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any]
            let periods = (root?["usage"] as? [String: Any])?.values.compactMap { $0 as? [String: Any] } ?? []
            return OpenCodeAccount(plan: .go, reachedLimit: periods.contains {
                (($0["percent"] as? NSNumber)?.doubleValue ?? 0) >= 100
            })
        case let .failure(report):
            return report.httpStatus == nil ? nil : OpenCodeAccount(plan: .balance)
        }
    }

    /// Proves the key at no cost and says what the account pays with.
    public func checkOpenCodeKey(_ entry: ConfiguredProvider) async -> (ProviderConnectionReport, OpenCodeAccount?) {
        if let invalid = invalidConfigurationReport(for: entry) { return (invalid, nil) }
        switch await resolveSecret(for: entry) {
        case let .failure(report):
            return (report, nil)
        case let .success(secret):
            async let found = openCodeAccount(for: entry)
            let address = OpenCodePlan.balance.decisions
            let (outcome, recorder) = await askPing(of: entry.id, at: address, model: Self.openCodeFreeModel, key: secret)
            let account = await found
            let path = address.path + "/systemone"
            switch outcome {
            case .success:
                let reached = account?.reachedLimit == true
                let message = switch account?.plan {
                case .go where reached:
                    appText("A chave funciona, mas o plano Go chegou ao limite de uso.", "The key works, but the Go plan reached its usage limit.", chinese: "密钥可用，但 Go 套餐已达使用上限。")
                case .go: appText("A chave funciona. Esta conta tem o plano Go.", "The key works. This account has the Go plan.", chinese: "密钥可用，该账户已订阅 Go 套餐。")
                case .balance: appText("A chave funciona. Esta conta usa o saldo da API.", "The key works. This account uses the API balance.", chinese: "密钥可用，该账户使用 API 余额。")
                case nil: appText("A chave funciona.", "The key works.", chinese: "密钥可用。")
                }
                return (Self.report(
                    providerID: entry.id, isSuccess: true, message: message,
                    httpStatus: recorder.lastResponse?.statusCode, checkedEndpoint: path
                ), account)
            case let .failure(error):
                if let refusal = OpenCodeRefusal(error) {
                    return (Self.report(refusal, providerID: entry.id, status: recorder.lastResponse?.statusCode, endpoint: path), account)
                }
                if let response = recorder.lastResponse, case let .failure(report) = mapStatus(
                    response, checkedEndpoint: path, providerID: entry.id, secret: secret
                ) { return (report, account) }
                return (mapError(error, providerID: entry.id, checkedEndpoint: path), account)
            }
        }
    }

    /// A good key whose account does not pay the way `entry` asks is not a working entry.
    private static func comparing(
        _ report: ProviderConnectionReport, of entry: ConfiguredProvider, with account: OpenCodeAccount?
    ) -> ProviderConnectionReport {
        guard report.isSuccess, let account, let plan = entry.openCodePlan else { return report }
        var result = report
        if plan == .go, account.plan == .balance {
            result.isSuccess = false
            result.failure = .insufficientBalance
            result.messagePtBR = appText("A chave funciona, mas esta conta não tem o plano Go. Escolha “Saldo da API”.", "The key works, but this account doesn't have the Go plan. Choose “API Balance”.", chinese: "密钥可用，但此账户未订阅 Go 套餐。请选择“API 余额”。")
        } else if plan == .balance, account.plan == .go {
            result.messagePtBR = appText("A chave funciona e tem o plano Go, mas este provedor usa o saldo da API. Para usar a assinatura, escolha “Plano Go”.", "The key works and has the Go plan, but this provider uses the API balance. To use the subscription, choose “Go Plan”.", chinese: "密钥可用，账户已订阅 Go 套餐，但当前服务使用 API 余额。要使用订阅，请选择“Go 套餐”。")
        } else if plan == .go, account.reachedLimit {
            result.isSuccess = false
            result.failure = .rateLimited
        }
        return result
    }

    private static func report(
        _ refusal: OpenCodeRefusal, providerID: ProviderID, status: Int?, endpoint: String
    ) -> ProviderConnectionReport {
        let failure: ProviderConnectionFailure = switch refusal {
        case .noBalance: .insufficientBalance
        case .goLimit: .rateLimited
        case .modelOff: .requestRejected
        }
        return report(
            providerID: providerID, failure: failure, message: SpokenMessages.openCodeRefusal(refusal),
            httpStatus: status, checkedEndpoint: endpoint
        )
    }

    // MARK: - Model listing

    /// Lists the models that do what `entry` is for. Falls back to
    /// `.unavailable(report)` so the UI can offer a free-text model field.
    public func listModels(for entry: ConfiguredProvider) async -> ModelListResult {
        Self.useful(await catalog(for: entry), for: entry)
    }

    /// `result` without the models that cannot serve `entry` (`ProviderModelInfo.serves`).
    public static func useful(_ result: ModelListResult, for entry: ConfiguredProvider) -> ModelListResult {
        guard case let .loaded(models) = result else { return result }
        let useful = models.filter { $0.serves(entry) }
        guard useful.isEmpty else { return .loaded(useful) }
        return .unavailable(report(
            providerID: entry.id, failure: .decoding,
            message: appText("A lista deste provedor não tem nenhum modelo que sirva aqui. Digite o nome do modelo.", "This provider's list has no models that work here. Enter the model name.", chinese: "列表中没有适用于此功能的模型，请手动输入模型名称。")
        ))
    }

    /// Everything the provider lists, whatever each model does.
    public func catalog(for entry: ConfiguredProvider) async -> ModelListResult {
        if let invalid = invalidConfigurationReport(for: entry, mayCostMoney: entry.needsPaidTest) {
            return .unavailable(invalid)
        }
        if entry.type == .doubaoTTS { return .loaded([ProviderModelInfo(id: DoubaoTTS.resource)]) }
        if entry.type == .doubaoASR {
            return .loaded(DoubaoASR.resources.map { ProviderModelInfo(id: $0) })
        }
        if entry.type == .apple {
            return .loaded([ProviderModelInfo(id: entry.model, displayName: entry.displayName ?? "Apple Speech")])
        }
        if entry.type == .claudeCodeSubscription {
            // Claude Code has no model list command: the default (fast) model and the two larger ones by alias.
            return .loaded(ClaudeCodeGenerator.Configuration.suggestedModels.map { ProviderModelInfo(id: $0) })
        }
        if entry.type == .jev, entry.sharedKeyService == nil {
            return .unavailable(Self.report(
                providerID: entry.id, failure: .noFreeEndpoint,
                message: appText("Este provedor não tem lista gratuita de modelos. Digite o nome do modelo.", "This provider has no free model list. Enter the model name.", chinese: "此服务不提供免费的模型列表，请手动输入模型名称。"),
                mayCostMoney: true
            ))
        }
        if entry.type == .geminiDecision {
            return .unavailable(Self.report(
                providerID: entry.id, failure: .endpointNotFound,
                message: appText("Este provedor não oferece lista automática de modelos. Digite o nome do modelo.", "This provider doesn't offer an automatic model list. Enter the model name.", chinese: "此服务不支持自动获取模型列表，请手动输入模型名称。")
            ))
        }

        guard let endpoint = modelsEndpoint(for: entry) else {
            return .unavailable(Self.report(
                providerID: entry.id, failure: .invalidConfiguration,
                message: appText("Endereço do provedor inválido. Confira o endereço digitado.", "Invalid provider address. Check the address you entered.", chinese: "服务商地址无效，请检查输入的地址。")
            ))
        }

        var resolution = await resolveSecret(for: entry)
        if case let .failure(report) = resolution, report.failure == .missingSecret,
           Self.hasPublicModelCatalog(entry) {
            // These catalogs are public: listing works without a key.
            resolution = .success(nil)
        }
        switch resolution {
        case let .failure(report):
            return .unavailable(report)
        case let .success(secret):
            return await collectModels(for: entry, endpoint: endpoint, secret: secret)
        }
    }

    /// Hard stop for pagination loops, so a misbehaving server can never spin forever.
    static let maxModelPages = 25

    /// Hosts whose `GET /models` needs no key.
    private static func hasPublicModelCatalog(_ entry: ConfiguredProvider) -> Bool {
        entry.sharedKeyService == .openCode
            || entry.type == .openAICompatible && entry.baseURL?.host?.lowercased() == "openrouter.ai"
    }

    /// Fetches every page of the catalog (Anthropic and Gemini paginate), then
    /// de-duplicates and sorts by id. Never returns an empty `.loaded`, except for OpenCode's Go plan.
    private func collectModels(
        for entry: ConfiguredProvider, endpoint: URL, secret: Secret?
    ) async -> ModelListResult {
        var collected: [ProviderModelInfo] = []
        var cursor: String?
        var seenCursors = Set<String>()
        var currentEndpoint = endpoint
        var lastStatus: Int?
        var triedOllamaFallback = false

        for _ in 0..<Self.maxModelPages {
            guard let pageURL = Self.pageURL(for: entry, base: currentEndpoint, cursor: cursor) else {
                break
            }
            let request = makeModelsRequest(endpoint: pageURL, entry: entry, secret: secret)
            switch await perform(request, providerID: entry.id, secret: secret) {
            case let .failure(report):
                if cursor != nil, !collected.isEmpty {
                    // A later page failed: keep what was already loaded rather than lose it.
                    return .loaded(Self.normalized(collected, keepingOrder: entry.type == .chatGPTSubscription))
                }
                if report.httpStatus == 404, !triedOllamaFallback, collected.isEmpty,
                   let native = Self.ollamaNativeEndpoint(for: entry) {
                    triedOllamaFallback = true
                    currentEndpoint = native
                    continue
                }
                return .unavailable(await explainingChatGPT(report, for: entry, token: secret))
            case .success(response: let response):
                lastStatus = response.statusCode
                guard let page = Self.parseModelPage(from: response.body, type: entry.type) else {
                    if !collected.isEmpty { return .loaded(Self.normalized(collected, keepingOrder: entry.type == .chatGPTSubscription)) }
                    return .unavailable(Self.report(
                        providerID: entry.id, failure: .decoding,
                        message: Self.unexpectedBodyMessage(for: response.body),
                        httpStatus: response.statusCode,
                        checkedEndpoint: endpoint.path
                    ))
                }
                collected.append(contentsOf: page.models)
                guard let next = page.nextCursor, !next.isEmpty, seenCursors.insert(next).inserted else {
                    return finish(collected, entry: entry, endpoint: endpoint, status: lastStatus)
                }
                cursor = next
            }
        }
        return finish(collected, entry: entry, endpoint: endpoint, status: lastStatus)
    }

    private func finish(
        _ models: [ProviderModelInfo], entry: ConfiguredProvider, endpoint: URL, status: Int?
    ) -> ModelListResult {
        let result = Self.normalized(models, keepingOrder: entry.type == .chatGPTSubscription)
        if result.isEmpty {
            // Everything can be turned off in the account, and the person needs to hear that.
            if entry.openCodePlan == .go { return .loaded([]) }
            return .unavailable(Self.report(
                providerID: entry.id, failure: .decoding,
                message: appText("O provedor respondeu, mas não listou nenhum modelo para esta chave. Digite o nome do modelo.", "The provider responded but listed no models for this key. Enter the model name.", chinese: "服务商已响应，但未列出此密钥可用的模型。请手动输入模型名称。"),
                httpStatus: status,
                checkedEndpoint: endpoint.path
            ))
        }
        return .loaded(result)
    }

    /// Drops repeated ids, keeping the first, and sorts by id (case-insensitive, then exact).
    /// The ChatGPT catalog keeps the server's order, as OpenAI asks.
    static func normalized(
        _ models: [ProviderModelInfo], keepingOrder: Bool = false
    ) -> [ProviderModelInfo] {
        var seen = Set<String>()
        let unique = models.filter { seen.insert($0.id).inserted }
        if keepingOrder { return unique }
        return unique.sorted {
            let left = $0.id.lowercased(), right = $1.id.lowercased()
            return left == right ? $0.id < $1.id : left < right
        }
    }

    /// Adds page-size and cursor query items for the providers that paginate.
    /// Anthropic: `limit` (max 1000) + `after_id`. Gemini: `pageSize` (max 1000) + `pageToken`.
    private static func pageURL(for entry: ConfiguredProvider, base: URL, cursor: String?) -> URL? {
        if entry.sharedKeyService == .openCode { return base }
        var items: [URLQueryItem] = []
        switch entry.type {
        case .anthropic:
            items.append(URLQueryItem(name: "limit", value: "1000"))
            if let cursor { items.append(URLQueryItem(name: "after_id", value: cursor)) }
        case .gemini:
            items.append(URLQueryItem(name: "pageSize", value: "1000"))
            if let cursor { items.append(URLQueryItem(name: "pageToken", value: cursor)) }
        default:
            return base
        }
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        components.queryItems = items
        return components.url
    }

    /// Ollama also serves its native listing at `/api/tags`, used when `/v1/models` is missing
    /// (very old builds).
    private static func ollamaNativeEndpoint(for entry: ConfiguredProvider) -> URL? {
        guard entry.id.rawValue == "ollama", let base = entry.baseURL,
              var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        components.path = "/api/tags"
        components.queryItems = nil
        return components.url
    }

    private static func unexpectedBodyMessage(for body: Data) -> String {
        guard let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else {
            return appText("O endereço respondeu, mas não parece ser uma API de modelos (veio uma página ou texto). Confira o endereço do provedor ou digite o nome do modelo.", "The address responded, but it doesn't look like a model API (it returned a page or text). Check the provider address or enter the model name.", chinese: "该地址返回了网页或纯文本。请检查 API 地址，或手动输入模型名称。")
        }
        if object["error"] != nil {
            return appText("O provedor respondeu com um erro no lugar da lista de modelos. Digite o nome do modelo.", "The provider responded with an error instead of the model list. Enter the model name.", chinese: "获取模型列表时服务商返回错误，请手动输入模型名称。")
        }
        return appText("O servidor respondeu, mas a lista de modelos veio em formato inesperado. Digite o nome do modelo.", "The server responded, but the model list came in an unexpected format. Enter the model name.", chinese: "服务器返回的模型列表格式异常，请手动输入模型名称。")
    }

    // MARK: - Endpoint construction

    func modelsEndpoint(for entry: ConfiguredProvider) -> URL? {
        guard let baseURL = entry.baseURL else { return nil }
        if let plan = entry.openCodePlan { return plan.models }
        switch entry.type {
        case .openAICompatible, .chatGPTSubscription:
            return Self.appendingPath(["models"], to: baseURL)
        case .doubaoASR, .doubaoTTS: return nil
        case .openAISpeech:
            // Speech presets use a bare host base (`https://api.openai.com`),
            // so the version segment must be added here (deduplicated when the
            // configured base already ends in `/v1`).
            return Self.appendingPath(["v1", "models"], to: baseURL, deduplicatingPrefix: ["v1"])
        case .anthropic:
            return Self.appendingPath(["v1", "models"], to: baseURL, deduplicatingPrefix: ["v1"])
        case .gemini, .geminiDecision:
            return Self.appendingPath(["v1beta", "models"], to: baseURL, deduplicatingPrefix: ["v1beta"])
        case .jev:
            return Self.appendingPath([entry.sharedKeyService == nil ? "systemone" : "models"], to: baseURL)
        case .apple, .claudeCodeSubscription:
            return nil
        }
    }

    private func makeModelsRequest(endpoint: URL, entry: ConfiguredProvider, secret: Secret?) -> HTTPRequest {
        var headers: [String: String] = ["Accept": "application/json"]
        switch entry.sharedKeyService == .openCode ? .openAICompatible : entry.type {
        case .anthropic:
            if let secret, !secret.reveal().isEmpty {
                headers["x-api-key"] = secret.reveal()
            }
            headers["anthropic-version"] = entry.options["apiVersion"] ?? AnthropicGenerator.defaultAPIVersion
        case .gemini, .geminiDecision:
            // Header auth only: keys must never travel in the URL (logs/history).
            if let secret, !secret.reveal().isEmpty {
                headers["x-goog-api-key"] = secret.reveal()
            }
        default:
            if let secret, !secret.reveal().isEmpty {
                headers["Authorization"] = "Bearer \(secret.reveal())"
            }
        }
        return HTTPRequest(url: endpoint, method: "GET", headers: headers, timeout: timeout)
    }

    /// Joins path components onto a base URL, deduplicating a trailing copy of the
    /// full suffix or of `deduplicatingPrefix` (e.g. base already ending in `/v1`).
    static func appendingPath(
        _ suffix: [String],
        to baseURL: URL,
        deduplicatingPrefix: [String] = []
    ) -> URL? {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            return nil
        }
        var segments = components.path
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)
        if segments.count >= suffix.count, Array(segments.suffix(suffix.count)) == suffix {
            // Base already points at the full endpoint.
        } else {
            if !deduplicatingPrefix.isEmpty,
               segments.count >= deduplicatingPrefix.count,
               Array(segments.suffix(deduplicatingPrefix.count)) == deduplicatingPrefix {
                segments.removeLast(deduplicatingPrefix.count)
            }
            segments += suffix
        }
        components.path = "/" + segments.joined(separator: "/")
        components.queryItems = nil
        components.fragment = nil
        return components.url
    }

    // MARK: - Secret resolution

    private enum SecretResolution {
        case success(Secret?)
        case failure(ProviderConnectionReport)
    }

    private func resolveSecret(for entry: ConfiguredProvider) async -> SecretResolution {
        if entry.type == .chatGPTSubscription { return await resolveChatGPTToken(for: entry) }
        guard let ref = entry.secretRef else {
            if requiresSecretWithoutRef(entry) {
                return .failure(Self.report(
                    providerID: entry.id, failure: .missingSecret,
                    message: appText("Falta adicionar a chave deste provedor.", "This provider's key hasn't been added yet.", chinese: "尚未添加此服务商的密钥。")
                ))
            }
            return .success(nil)
        }
        do {
            let secret = try await secretStore.secret(for: ref)
            if let secret, !secret.reveal().isEmpty {
                return .success(secret)
            }
            return .failure(Self.report(
                providerID: entry.id, failure: .missingSecret,
                message: appText("Falta adicionar a chave deste provedor.", "This provider's key hasn't been added yet.", chinese: "尚未添加此服务商的密钥。")
            ))
        } catch {
            if error is CancellationError || Task.isCancelled {
                return .failure(Self.report(
                    providerID: entry.id, failure: .cancelled,
                    message: appText("O teste foi cancelado.", "The test was canceled.", chinese: "已取消测试。")
                ))
            }
            return .failure(Self.report(
                providerID: entry.id, failure: .secretStoreError,
                message: SecretAccessProblem(error: error)?.messagePtBR
                    ?? appText("Não foi possível ler a chave salva. Tente salvar a chave de novo.", "The saved key couldn't be read. Try saving the key again.", chinese: "无法读取已保存的密钥，请尝试重新保存。")
            ))
        }
    }

    /// For the ChatGPT plan, words a refusal in terms of the account and, on a 401, records that
    /// the person has to sign in again. Other providers pass through.
    private func explainingChatGPT(
        _ report: ProviderConnectionReport, for entry: ConfiguredProvider, token: Secret?
    ) async -> ProviderConnectionReport {
        guard entry.type == .chatGPTSubscription else { return report }
        if report.httpStatus == 401, let token {
            await ChatGPTSession(secretStore: secretStore, transport: transport, gate: chatGPTGate).reject(token)
        }
        return ChatGPTSubscriptionSupport.explaining(report)
    }

    private func resolveChatGPTToken(for entry: ConfiguredProvider) async -> SecretResolution {
        let session = ChatGPTSession(secretStore: secretStore, transport: transport, gate: chatGPTGate)
        do {
            guard try await session.tokens() != nil else {
                return .failure(Self.report(
                    providerID: entry.id, failure: .missingSecret,
                    message: ChatGPTSubscriptionSupport.signInMessagePtBR
                ))
            }
            return .success(try await session.accessToken())
        } catch {
            guard !Task.isCancelled, let error = error as? ChatGPTSubscriptionError else {
                return .failure(Self.report(
                    providerID: entry.id, failure: .cancelled, message: appText("O teste foi cancelado.", "The test was canceled.", chinese: "已取消测试。")
                ))
            }
            return .failure(Self.report(
                providerID: entry.id, failure: ChatGPTSubscriptionSupport.failure(for: error),
                message: error.messagePtBR
            ))
        }
    }

    /// Rejects entries the persistence validator would refuse, before any
    /// secret is resolved or request is built. The message is a fixed pt-BR
    /// string: the offending address is never echoed back.
    private func invalidConfigurationReport(
        for entry: ConfiguredProvider,
        mayCostMoney: Bool = false
    ) -> ProviderConnectionReport? {
        let isInvalid = ConfigurationValidator.validate(entry) != nil
            || entry.baseURL.map {
                ConfigurationValidator.validateBaseURL($0, for: entry.type) != nil
            } ?? false
        guard isInvalid else { return nil }
        return Self.report(
            providerID: entry.id, failure: .invalidConfiguration,
            message: appText("Endereço do provedor inválido. Confira o endereço digitado. Nenhuma chamada foi enviada.", "Invalid provider address. Check the address you entered. No call was sent.", chinese: "服务商地址无效，未发送请求。请检查地址。"),
            mayCostMoney: mayCostMoney
        )
    }

    private func requiresSecretWithoutRef(_ entry: ConfiguredProvider) -> Bool {
        switch entry.type {
        case .jev, .geminiDecision, .gemini, .anthropic, .chatGPTSubscription:
            return true
        case .doubaoASR, .doubaoTTS: return true
        case .openAICompatible, .openAISpeech:
            return !entry.isLoopbackBaseURL
        case .apple, .claudeCodeSubscription:
            return false
        }
    }

    // MARK: - Transport with deadline

    private enum PerformOutcome {
        case success(response: HTTPResponse)
        case failure(ProviderConnectionReport)
    }

    private func perform(_ request: HTTPRequest, providerID: ProviderID, secret: Secret? = nil) async -> PerformOutcome {
        let transport = self.transport
        let deadline = self.timeout
        do {
            let response = try await withThrowingTaskGroup(of: HTTPResponse.self) { group in
                group.addTask {
                    try await transport.send(request)
                }
                group.addTask {
                    try await Task.sleep(for: deadline)
                    throw VersaillesError.timeout
                }
                guard let first = try await group.next() else {
                    throw VersaillesError.timeout
                }
                group.cancelAll()
                return first
            }
            if let refusal = OpenCodeRefusal(
                status: response.statusCode, body: String(decoding: response.body, as: UTF8.self), url: request.url
            ) {
                return .failure(Self.report(refusal, providerID: providerID, status: response.statusCode, endpoint: request.url.path))
            }
            return mapStatus(response, checkedEndpoint: request.url.path, providerID: providerID, secret: secret)
        } catch {
            return .failure(mapError(error, providerID: providerID, checkedEndpoint: request.url.path))
        }
    }

    private func mapStatus(
        _ response: HTTPResponse, checkedEndpoint: String, providerID: ProviderID, secret: Secret? = nil
    ) -> PerformOutcome {
        var status = response.statusCode
        if (200..<300).contains(status) {
            return .success(response: response)
        }
        if checkedEndpoint.hasPrefix("/v1beta/") {
            status = GoogleKeyRefusal.status(status, body: String(decoding: response.body, as: UTF8.self))
        }
        let failure: ProviderConnectionFailure
        let message: String
        switch status {
        case 401, 403:
            failure = .rejectedKey
            message = appText("A chave foi recusada (\(status)). Confira se ela está certa e ativa.", "The key was rejected (\(status)). Check that it's correct and active.", chinese: "密钥被拒绝（\(status)），请检查密钥是否正确且仍有效。")
        case 402:
            failure = .insufficientBalance
            message = appText("Sem saldo para esta chave (402). Adicione crédito no provedor e tente de novo.", "No balance for this key (402). Add credit with the provider and try again.", chinese: "此密钥余额不足（402），请向服务商充值后重试。")
        case 404, 405:
            failure = .endpointNotFound
            message = appText("O servidor não encontrou este endereço (\(status)). Confira o endereço do provedor.", "The server couldn't find this address (\(status)). Check the provider address.", chinese: "服务器找不到该地址（\(status)），请检查服务商地址。")
        case 429:
            failure = .rateLimited
            message = appText("O provedor pediu para esperar (429). Tente de novo em instantes.", "The provider asked to wait (429). Try again in a moment.", chinese: "请求过于频繁（429），请稍后重试。")
        case 408, 500...599:
            failure = .serverError
            message = appText("O servidor do provedor falhou (\(status)). Tente de novo em instantes.", "The provider's server failed (\(status)). Try again in a moment.", chinese: "服务商的服务器出错（\(status)），请稍后重试。")
        case 400...499:
            // Not transient: the provider refused this exact request, so retrying cannot help.
            failure = .requestRejected
            let reason = Self.serverReason(from: response.body, secret: secret)
            message = appText("O provedor recusou o pedido de teste (\(status))", "The provider rejected the test request (\(status))", chinese: "服务商拒绝了测试请求（\(status)）")
                + (reason.map { appText(": ", ": ", chinese: "：") + $0 } ?? appText(".", ".", chinese: "。"))
        default:
            failure = .serverError
            message = appText("O servidor respondeu de um jeito inesperado (\(status)). Tente de novo em instantes.", "The server responded in an unexpected way (\(status)). Try again in a moment.", chinese: "服务器响应异常（\(status)），请稍后重试。")
        }
        return .failure(Self.report(
            providerID: providerID, failure: failure,
            message: message, httpStatus: status, checkedEndpoint: checkedEndpoint
        ))
    }

    private func mapError(_ error: any Error, providerID: ProviderID, checkedEndpoint: String) -> ProviderConnectionReport {
        if Task.isCancelled || error is CancellationError {
            return Self.report(
                providerID: providerID, failure: .cancelled,
                message: appText("O teste foi cancelado.", "The test was canceled.", chinese: "已取消测试。"), checkedEndpoint: checkedEndpoint
            )
        }
        if let versaillesError = error as? VersaillesError {
            switch versaillesError {
            case .timeout:
                return timeoutReport(providerID: providerID, checkedEndpoint: checkedEndpoint)
            case let .http(status, _):
                // Reuse the status mapping without leaking the body preview.
                let mapped = mapStatus(
                    HTTPResponse(statusCode: status), checkedEndpoint: checkedEndpoint, providerID: providerID
                )
                if case let .failure(report) = mapped { return report }
                return Self.report(
                    providerID: providerID, failure: .serverError,
                    message: appText("O servidor do provedor falhou (\(status)). Tente de novo em instantes.", "The provider's server failed (\(status)). Try again in a moment.", chinese: "服务商的服务器出错（\(status)），请稍后重试。"),
                    httpStatus: status, checkedEndpoint: checkedEndpoint
                )
            case .cancelled:
                return Self.report(
                    providerID: providerID, failure: .cancelled,
                    message: appText("O teste foi cancelado.", "The test was canceled.", chinese: "已取消测试。"), checkedEndpoint: checkedEndpoint
                )
            case .decoding:
                return Self.report(
                    providerID: providerID, failure: .decoding,
                    message: appText("O provedor respondeu, mas num formato que o Versailles não entende. Confira o modelo e o endereço.", "The provider responded, but in a format Versailles doesn't understand. Check the model and the address.", chinese: "无法解析服务商的响应，请检查模型和地址。"),
                    checkedEndpoint: checkedEndpoint
                )
            default:
                break
            }
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut:
                return timeoutReport(providerID: providerID, checkedEndpoint: checkedEndpoint)
            case .cancelled:
                return Self.report(
                    providerID: providerID, failure: .cancelled,
                    message: appText("O teste foi cancelado.", "The test was canceled.", chinese: "已取消测试。"), checkedEndpoint: checkedEndpoint
                )
            default:
                break
            }
        }
        // Fixed text only: transport error details can embed URLs, so never echo them.
        return Self.report(
            providerID: providerID, failure: .unreachable,
            message: appText("Não conseguiu falar com o servidor. Confira o endereço do provedor e sua internet.", "Couldn't reach the server. Check the provider address and your internet connection.", chinese: "无法连接服务器，请检查服务商地址和网络连接。"),
            checkedEndpoint: checkedEndpoint
        )
    }

    private func timeoutReport(providerID: ProviderID, checkedEndpoint: String) -> ProviderConnectionReport {
        Self.report(
            providerID: providerID, failure: .timeout,
            message: appText("O servidor demorou demais para responder. Tente de novo em instantes.", "The server took too long to respond. Try again in a moment.", chinese: "服务器响应超时，请稍后重试。"),
            checkedEndpoint: checkedEndpoint
        )
    }

    private static func report(
        providerID: ProviderID,
        isSuccess: Bool = false,
        failure: ProviderConnectionFailure? = nil,
        message: String,
        httpStatus: Int? = nil,
        checkedEndpoint: String? = nil,
        mayCostMoney: Bool = false,
        performedPaidCall: Bool = false
    ) -> ProviderConnectionReport {
        ProviderConnectionReport(
            providerID: providerID,
            isSuccess: isSuccess,
            failure: failure,
            httpStatus: httpStatus,
            messagePtBR: message,
            checkedEndpoint: checkedEndpoint,
            mayCostMoney: mayCostMoney,
            performedPaidCall: performedPaidCall
        )
    }

    // MARK: - Server reason (short, key-free)

    /// Maximum length of the server-provided reason shown to the user.
    static let reasonLimit = 140

    /// Extracts a short human-readable refusal reason from an error body. Understands FastAPI
    /// (`detail: [{loc, msg}]`), OpenAI-style (`error.message`) and flat (`message`/`detail`)
    /// shapes. Never echoes the offending `input`. Scrubs the key and anything key-shaped,
    /// collapses whitespace and cuts at `reasonLimit` characters. Returns `nil` for empty or
    /// HTML bodies.
    static func serverReason(from body: Data, secret: Secret?) -> String? {
        guard !body.isEmpty else { return nil }
        var raw: String?
        if let object = try? JSONSerialization.jsonObject(with: body) {
            raw = reasonText(from: object)
        } else if let text = String(data: body, encoding: .utf8) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.hasPrefix("<") { raw = trimmed }
        }
        guard let raw else { return nil }
        return sanitizedReason(raw, secret: secret)
    }

    private static func reasonText(from object: Any) -> String? {
        if let text = object as? String { return text }
        if let list = object as? [Any] {
            return list.compactMap { reasonText(from: $0) }.first
        }
        guard let dictionary = object as? [String: Any] else { return nil }
        if let message = dictionary["msg"] as? String {
            let location = (dictionary["loc"] as? [Any] ?? [])
                .map { String(describing: $0) }
                .filter { $0 != "body" }
                .joined(separator: ".")
            return location.isEmpty ? message : "\(location): \(message)"
        }
        for key in ["detail", "error", "message", "error_description"] {
            if let value = dictionary[key], let text = reasonText(from: value) { return text }
        }
        return nil
    }

    private static func sanitizedReason(_ raw: String, secret: Secret?) -> String? {
        var text = raw
        if let revealed = secret?.reveal(), !revealed.isEmpty {
            text = text.replacingOccurrences(of: revealed, with: "<redacted>")
            let base64 = Data(revealed.utf8).base64EncodedString()
            if !base64.isEmpty { text = text.replacingOccurrences(of: base64, with: "<redacted>") }
        }
        text = Redactor.redact(text)
        let words = text.split(whereSeparator: \.isWhitespace).map { word -> String in
            let piece = String(word)
            return SecretHeuristics.containsSuspectedSecret(piece) ? "<redacted>" : piece
        }
        let collapsed = words.joined(separator: " ")
        guard !collapsed.isEmpty else { return nil }
        guard collapsed.count > reasonLimit else { return collapsed }
        return String(collapsed.prefix(reasonLimit - 1)) + "…"
    }

    // MARK: - /models parsing

    /// One decoded page of a model listing plus the cursor for the next one, if any.
    struct ModelPage {
        var models: [ProviderModelInfo]
        var nextCursor: String?
    }

    /// Decodes a page and its pagination cursor for the provider `type`.
    /// Anthropic: `has_more` + `last_id`. Gemini: `nextPageToken`. Others never paginate.
    /// Gemini results keep only models that can `generateContent` (text/chat generation).
    static func parseModelPage(from body: Data, type: ConfiguredProviderType) -> ModelPage? {
        if type == .chatGPTSubscription {
            return ChatGPTSubscriptionSupport.parseModels(from: body).map { ModelPage(models: $0) }
        }
        let geminiTextOnly = type == .gemini
        guard let models = parseModels(from: body, geminiTextOnly: geminiTextOnly),
              let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else {
            return nil
        }
        var cursor: String?
        switch type {
        case .anthropic:
            if (object["has_more"] as? Bool) == true { cursor = object["last_id"] as? String }
        case .gemini:
            cursor = object["nextPageToken"] as? String
        default:
            break
        }
        return ModelPage(models: models, nextCursor: cursor)
    }

    /// Parses OpenAI-style (`data`), Anthropic-style (`data`), Gemini-style (`models`)
    /// and Ollama-style (`models[].name`) list payloads, including per-model
    /// spec-sheet fields when present.
    static func parseModels(from body: Data, geminiTextOnly: Bool = false) -> [ProviderModelInfo]? {
        guard let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else {
            return nil
        }
        let entries: [[String: Any]]
        if let data = object["data"] as? [[String: Any]] {
            entries = data
        } else if let models = object["models"] as? [[String: Any]] {
            entries = models
        } else if let bare = object["models"] as? [String] {
            return bare.map { ProviderModelInfo(id: normalizedModelID($0)) }
        } else {
            return nil
        }
        // Real Gemini lists carry live/duplex/Genie models with no `supportedGenerationMethods`
        // at all, so the method filter is strict whenever the page declares methods anywhere.
        // A Gemini provider still keeps only ids that start with `gemini-`, so a foreign
        // catalog (OpenRouter and the like) cannot fill this list.
        let pageDeclaresMethods = entries.contains { $0["supportedGenerationMethods"] is [String] }
        let filterToTextGenerators = geminiTextOnly && pageDeclaresMethods
        return entries.compactMap { entry in
            guard let rawID = (entry["id"] as? String) ?? (entry["name"] as? String),
                  !rawID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }
            let id = normalizedModelID(rawID)
            if geminiTextOnly {
                let lowered = id.lowercased()
                guard lowered.hasPrefix("gemini-"), !lowered.contains("embedding") else { return nil }
            }
            if filterToTextGenerators,
               !((entry["supportedGenerationMethods"] as? [String]) ?? []).contains("generateContent") {
                return nil
            }
            let hints = capabilityHints(from: entry)
            let rawName = (entry["display_name"] as? String)
                ?? (entry["displayName"] as? String)
                ?? ((entry["name"] as? String).flatMap { $0.hasPrefix("models/") ? nil : $0 })
            let kind = (entry["type"] as? String).flatMap { $0 == "model" ? nil : $0 }
            return ProviderModelInfo(
                id: id,
                displayName: rawName.flatMap { $0 == id ? nil : $0 },
                supportsImageInput: boolHint(in: entry, keys: ["vision", "supports_vision", "supports_image", "image_input", "visao", "imagem"]) || hints.contains("vision") || hints.contains("image") || hints.contains("image_input"),
                supportsTools: boolHint(in: entry, keys: ["tools", "supports_tools", "tool_calling", "tool_use", "ferramentas"]) || hints.contains("tools") || hints.contains("tool_calling") || hints.contains("tool_use"),
                contextWindowTokens: intHint(in: entry, keys: ["context_window", "context_length", "context_tokens", "max_context", "max_input_tokens", "inputtokenlimit", "contexto", "context"]),
                kind: kind,
                capabilityHints: hints,
                textRoute: textRoute(from: entry),
                isFree: isFree(entry)
            )
        }
    }

    /// OpenCode: `api` has one key per route, and `recommended_api` names the preferred one.
    private static func textRoute(from entry: [String: Any]) -> TextModelRoute? {
        guard let routes = entry["api"] as? [String: Any] else { return nil }
        let preferred = (entry["recommended_api"] as? String).map { [$0] } ?? []
        return (preferred + routes.keys.sorted()).lazy
            .filter { routes[$0] != nil }.compactMap(TextModelRoute.init(rawValue:)).first
    }

    /// OpenCode: `cost.text.input.price` and `cost.text.output.price`.
    private static func isFree(_ entry: [String: Any]) -> Bool {
        guard let text = (entry["cost"] as? [String: Any])?["text"] as? [String: Any] else { return false }
        return ["input", "output"].allSatisfy { ((text[$0] as? [String: Any])?["price"] as? NSNumber)?.doubleValue == 0 }
    }

    private static func normalizedModelID(_ raw: String) -> String {
        raw.hasPrefix("models/") ? String(raw.dropFirst("models/".count)) : raw
    }

    /// Folds accents and case so pt-BR spec-sheet keys (`visão`, `ferramentas`) match.
    private static func fold(_ key: String) -> String {
        key.lowercased()
            .replacingOccurrences(of: "á", with: "a")
            .replacingOccurrences(of: "é", with: "e")
            .replacingOccurrences(of: "í", with: "i")
            .replacingOccurrences(of: "ó", with: "o")
            .replacingOccurrences(of: "ú", with: "u")
            .replacingOccurrences(of: "â", with: "a")
            .replacingOccurrences(of: "ê", with: "e")
            .replacingOccurrences(of: "ô", with: "o")
            .replacingOccurrences(of: "ã", with: "a")
            .replacingOccurrences(of: "õ", with: "o")
            .replacingOccurrences(of: "ç", with: "c")
    }

    private static func foldedEntry(_ entry: [String: Any]) -> [String: Any] {
        var result: [String: Any] = [:]
        for (key, value) in entry {
            result[fold(key)] = value
        }
        return result
    }

    private static func boolHint(in entry: [String: Any], keys: [String]) -> Bool {
        let folded = foldedEntry(entry)
        for key in keys {
            if let value = folded[key] as? Bool, value { return true }
            if let value = folded[key] as? NSNumber, value.boolValue { return true }
            if let text = folded[key] as? String, ["true", "yes", "sim"].contains(text.lowercased()) { return true }
        }
        return false
    }

    private static func intHint(in entry: [String: Any], keys: [String]) -> Int? {
        let folded = foldedEntry(entry)
        for key in keys {
            if let value = folded[key] as? Int { return value }
            if let value = folded[key] as? NSNumber { return value.intValue }
            if let text = folded[key] as? String, let value = Int(text) { return value }
        }
        return nil
    }

    private static func capabilityHints(from entry: [String: Any]) -> [String] {
        var hints: [String] = []
        let folded = foldedEntry(entry)
        for key in ["capabilities", "supported_generation_methods", "supportedgenerationmethods", "supported_endpoints", "modalities", "input_modalities", "supported_parameters"] {
            if let list = folded[key] as? [String] {
                hints.append(contentsOf: list.map { fold($0).lowercased() })
            }
        }
        if let nested = folded["capabilities"] as? [String: Any] {
            for (key, value) in nested {
                if (value as? Bool) == true || (value as? NSNumber)?.boolValue == true {
                    hints.append(fold(key).lowercased())
                } else if let detail = value as? [String: Any], (detail["supported"] as? Bool) == true {
                    // Anthropic: {"image_input": {"supported": true}}
                    hints.append(fold(key).lowercased())
                }
            }
        }
        if let modalities = folded["modalities"] as? [String: Any], let inputs = modalities["input"] as? [String] {
            // OpenCode: modalities.input holds MIME types.
            hints.append(contentsOf: inputs.map { $0.hasPrefix("image/") ? "image" : $0.lowercased() })
        }
        if let architecture = folded["architecture"] as? [String: Any],
           let inputs = architecture["input_modalities"] as? [String] {
            // OpenRouter: architecture.input_modalities
            hints.append(contentsOf: inputs.map { fold($0).lowercased() })
        }
        return Array(Set(hints)).sorted()
    }
}

/// Forwards to a wrapped transport and remembers the last response, so a decision-provider
/// failure (which discards the body) can still be classified from the real HTTP status.
private final class RecordingTransport: HTTPTransport, @unchecked Sendable {
    private let inner: any HTTPTransport
    private let lock = NSLock()
    private var response: HTTPResponse?
    private var sent = 0

    init(wrapping inner: any HTTPTransport) {
        self.inner = inner
    }

    var lastResponse: HTTPResponse? { lock.withLock { response } }
    var attempts: Int { lock.withLock { sent } }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        lock.withLock { sent += 1 }
        let result = try await inner.send(request)
        lock.withLock { response = result }
        return result
    }

    func stream(_ request: HTTPRequest) -> AsyncThrowingStream<Data, Error> {
        inner.stream(request)
    }
}
