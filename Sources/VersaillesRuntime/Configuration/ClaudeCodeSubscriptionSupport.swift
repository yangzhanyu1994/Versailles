import Foundation
import VersaillesCore
import VersaillesProviders

/// The person's acceptance of the risk notice for using their Claude subscription inside this app.
///
/// Only a boolean and the date it was given are kept, in `UserDefaults`; never a secret. Without it the provider
/// does not run (``ClaudeCodeGenerator`` asks ``isAccepted`` before every request and warm-up).
public struct ClaudeCodeRiskConsent: Sendable {
    /// `UserDefaults` key of the acceptance (`Bool`).
    public static let acceptedKey = "Versailles.claudeCode.riskAccepted"
    /// `UserDefaults` key of when it was accepted (`Date`).
    public static let acceptedAtKey = "Versailles.claudeCode.riskAcceptedAt"

    /// `UserDefaults` is documented as thread-safe; the suite name keeps tests apart from the app.
    private nonisolated(unsafe) let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Whether the person accepted the notice. A missing value reads as not accepted.
    public var isAccepted: Bool {
        defaults.object(forKey: Self.acceptedKey) as? Bool ?? false
    }

    /// When the notice was accepted, if it was.
    public var acceptedAt: Date? {
        isAccepted ? defaults.object(forKey: Self.acceptedAtKey) as? Date : nil
    }

    /// Records the acceptance ("Entendo o risco e quero usar").
    public func accept(at date: Date = Date()) {
        defaults.set(true, forKey: Self.acceptedKey)
        defaults.set(date, forKey: Self.acceptedAtKey)
    }

    /// Withdraws the acceptance: the provider stops running at once.
    public func revoke() {
        defaults.removeObject(forKey: Self.acceptedKey)
        defaults.removeObject(forKey: Self.acceptedAtKey)
    }
}

/// The texts of the risk notice. True statements only: the risk is real and is never played down.
public enum ClaudeCodeRiskNotice {
    public static func title(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        appText("Usar a sua assinatura do Claude", "Use your Claude subscription", chinese: "使用你的 Claude 订阅", preferredLanguages: preferredLanguages)
    }

    public static func body(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        appText("Usar a assinatura do Claude dentro de outros apps vai contra os termos atuais da Anthropic. A sua conta do Claude pode ser limitada ou suspensa. O Versailles não guarda nem vê o seu login: ele usa o Claude Code que você já tem instalado. Se preferir sem risco, use uma chave de API.",
                "Using your Claude subscription inside other apps goes against Anthropic's current terms. Your Claude account may be limited or suspended. Versailles does not store or see your login: it uses the Claude Code you already have installed. If you prefer no risk, use an API key.",
                chinese: "在其他应用中使用 Claude 订阅违反 Anthropic 当前条款。你的 Claude 账户可能被限制或停用。Versailles 不会保存或查看你的登录信息：它使用你已安装的 Claude Code。如果不想承担风险，请改用 API 密钥。",
                preferredLanguages: preferredLanguages)
    }

    public static func acceptButton(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        appText("Entendo o risco e quero usar", "I understand the risk and want to use it", chinese: "我了解风险并希望使用", preferredLanguages: preferredLanguages)
    }

    public static func cancelButton(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        appText("Cancelar", "Cancel", chinese: "取消", preferredLanguages: preferredLanguages)
    }
}

public extension ConfiguredProvider {
    /// Claude Code's default model for this provider: the fast one. Sonnet and Opus are offered in the settings.
    static let defaultClaudeCodeModel = ClaudeCodeGenerator.Configuration.defaultModel

    /// The person's own Claude plan through their Claude Code. No address and no key: nothing is stored.
    static func claudeCodeSubscription(
        model: String = defaultClaudeCodeModel,
        priority: Int = 90,
        enabled: Bool = true
    ) -> ConfiguredProvider {
        ConfiguredProvider(
            id: ClaudeCodeGenerator.Configuration.defaultID,
            type: .claudeCodeSubscription,
            displayName: ClaudeCodeGenerator.Configuration.defaultDisplayName,
            capabilities: [.textInput, .imageInput, .textGeneration, .streamingOutput],
            priority: priority,
            enabled: enabled,
            model: model,
            limits: ProviderLimits(timeoutSeconds: 60)
        )
    }
}

/// Rules of the `claudeCodeSubscription` type shared by the validator, the factory and the connection tester.
enum ClaudeCodeSubscriptionSupport {
    /// The entry carries no address and no key (the login stays inside Claude Code), and its model must be a plain
    /// token that can never read as a command-line flag.
    static func validate(_ entry: ConfiguredProvider, path: String) -> String? {
        guard entry.type == .claudeCodeSubscription else { return nil }
        if entry.baseURL != nil { return "\(path).baseURL is not allowed for claudeCodeSubscription providers" }
        if entry.secretRef != nil { return "\(path).secretRef is not allowed for claudeCodeSubscription providers" }
        if !ClaudeCodeGenerator.isValidModel(entry.model) {
            return "\(path).model is not a valid Claude Code model name"
        }
        return nil
    }

    static func failure(for error: ClaudeCodeError) -> ProviderConnectionFailure {
        switch error {
        case .riskNotAccepted: return .invalidConfiguration
        case .notInstalled: return .unreachable
        case .signInRequired: return .rejectedKey
        case .usageLimitReached: return .rateLimited
        case .temporarilyUnavailable, .processEnded: return .serverError
        case .incompleteResponse: return .decoding
        case .requestRejected: return .requestRejected
        }
    }

    static func report(_ entry: ConfiguredProvider, error: ClaudeCodeError) -> ProviderConnectionReport {
        ProviderConnectionReport(
            providerID: entry.id, isSuccess: false, failure: failure(for: error),
            messagePtBR: error.message()
        )
    }

    /// The free check: risk accepted, program found, and `claude auth status` says signed in. Nothing is generated.
    static func test(
        _ entry: ConfiguredProvider, consent: ClaudeCodeRiskConsent, discovery: ClaudeCodeDiscovery
    ) async -> ProviderConnectionReport {
        guard consent.isAccepted else { return report(entry, error: .riskNotAccepted) }
        switch await discovery.state() {
        case .notInstalled: return report(entry, error: .notInstalled)
        case .notSignedIn: return report(entry, error: .signInRequired)
        case .ready:
            return ProviderConnectionReport(
                providerID: entry.id, isSuccess: true,
                messagePtBR: appText("O Claude Code está instalado e conectado.", "Claude Code is installed and connected.")
            )
        }
    }
}

/// What the settings screen needs about the "Claude (sua assinatura)" provider, without any view code.
///
/// The screen reads ``state()``, shows the notice from ``ClaudeCodeRiskNotice`` until ``acceptRisk()``, offers
/// ``suggestedModels`` and calls ``testConnection(model:)``. See `interface.md` of this delivery for the texts.
public struct ClaudeCodeSubscriptionModel: Sendable {
    /// Where the provider stands, in the order the screen should explain it.
    public enum State: Hashable, Sendable {
        /// The notice was not accepted: show it before anything else.
        case riskNotAccepted
        /// No `claude` program: explain how to install it.
        case notInstalled
        /// Installed, not signed in: tell the person to open Terminal and run `claude` once.
        case notSignedIn
        /// Ready to use.
        case ready
    }

    /// Outcome of the connection test, with the time to first text when it answered.
    public struct TestResult: Hashable, Sendable {
        public var isSuccess: Bool
        public var message: String
        public var timeToFirstText: Duration?
    }

    public static let suggestedModels = ClaudeCodeGenerator.Configuration.suggestedModels

    public let consent: ClaudeCodeRiskConsent
    private let discovery: ClaudeCodeDiscovery
    private let pool: ClaudeCodeProcessPool
    private let environment: [String: String]

    public init(
        consent: ClaudeCodeRiskConsent = ClaudeCodeRiskConsent(),
        discovery: ClaudeCodeDiscovery = ClaudeCodeDiscovery(),
        pool: ClaudeCodeProcessPool = .shared,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.consent = consent
        self.discovery = discovery
        self.pool = pool
        self.environment = environment
    }

    /// Current state. Runs `claude auth status` when the notice was accepted and the program exists.
    public func state() async -> State {
        guard consent.isAccepted else { return .riskNotAccepted }
        switch await discovery.state() {
        case .notInstalled: return .notInstalled
        case .notSignedIn: return .notSignedIn
        case .ready: return .ready
        }
    }

    /// The person pressed "Entendo o risco e quero usar".
    public func acceptRisk(at date: Date = Date()) { consent.accept(at: date) }

    /// The person turned the provider off or withdrew the acceptance: stop and close the warm process.
    public func revokeRisk() async {
        consent.revoke()
        await pool.closeAll()
    }

    /// The configuration with this provider's model changed (adding the provider first when it is missing).
    public func choosingModel(_ model: String, in configuration: ProvidersConfiguration) throws -> ProvidersConfiguration {
        guard ClaudeCodeGenerator.isValidModel(model) else {
            throw VersaillesError.invalidInput("provider.model is not a valid Claude Code model name")
        }
        var copy = configuration
        if let index = copy.providers.firstIndex(where: { $0.type == .claudeCodeSubscription }) {
            copy.providers[index].model = model
        } else {
            try copy.addClaudeCodeSubscription(model: model)
        }
        return copy
    }

    /// Message for a state, in the system language (nil for `.ready`).
    public static func message(for state: State, preferredLanguages: [String] = Locale.preferredLanguages) -> String? {
        switch state {
        case .riskNotAccepted: return ClaudeCodeError.riskNotAccepted.message(preferredLanguages: preferredLanguages)
        case .notInstalled: return ClaudeCodeError.notInstalled.message(preferredLanguages: preferredLanguages)
        case .notSignedIn: return ClaudeCodeError.signInRequired.message(preferredLanguages: preferredLanguages)
        case .ready: return nil
        }
    }

    /// One short real request through the person's Claude Code (counts toward the plan's usage, costs no money):
    /// proves the whole path and measures the time to first text.
    public func testConnection(
        model: String = ClaudeCodeGenerator.Configuration.defaultModel,
        timeout: Duration = .seconds(30),
        preferredLanguages: [String] = Locale.preferredLanguages
    ) async -> TestResult {
        let current = await state()
        if let message = Self.message(for: current, preferredLanguages: preferredLanguages) {
            return TestResult(isSuccess: false, message: message)
        }
        let consent = self.consent
        let generator = ClaudeCodeGenerator(
            configuration: .init(model: model, timeout: timeout),
            isRiskAccepted: { consent.isAccepted },
            // A pool of its own that keeps nothing warm: the test leaves no process behind and does not become
            // the launch the shortcut warms up.
            pool: ClaudeCodeProcessPool(keepsWarm: false), discovery: discovery, environment: environment
        )
        let request = GenerationRequest(messages: [
            ChatMessage(role: .system, content: [.text("Answer with the single word: ok")]),
            ChatMessage(role: .user, content: [.text("ok?")]),
        ])
        do {
            var firstText: Duration?
            for try await event in generator.generate(request) {
                if case let .finished(usage) = event { firstText = usage.timeToFirstToken }
            }
            let pt = SpokenMessages.isPortuguese(preferredLanguages)
            return TestResult(
                isSuccess: true,
                message: pt ? "Conexão funcionando. O Claude respondeu." : "Connection working. Claude answered.",
                timeToFirstText: firstText
            )
        } catch let error as ClaudeCodeError {
            return TestResult(isSuccess: false, message: error.message(preferredLanguages: preferredLanguages))
        } catch {
            return TestResult(
                isSuccess: false,
                message: SpokenMessages.textModelFailure(error, preferredLanguages: preferredLanguages)
                    ?? ClaudeCodeError.temporarilyUnavailable.message(preferredLanguages: preferredLanguages)
            )
        }
    }
}
