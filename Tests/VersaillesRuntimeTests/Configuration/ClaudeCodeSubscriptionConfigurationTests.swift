import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

/// A `claude` stand-in that answers every request with the same stream-json lines, then keeps running.
private final class ScriptedClaude: ClaudeCodeLauncher, ClaudeCodeCommandRunner, @unchecked Sendable {
    let lines: [String]
    let loggedIn: Bool
    private let lock = NSLock()
    private(set) var launches = 0

    init(lines: [String], loggedIn: Bool = true) {
        self.lines = lines
        self.loggedIn = loggedIn
    }

    func launch(_ launch: ClaudeCodeLaunch) throws -> any ClaudeCodeProcessHandle {
        lock.withLock { launches += 1 }
        return Handle(lines: lines)
    }

    func run(
        executable: URL, arguments: [String], environment: [String: String], timeout: Duration
    ) async -> (status: Int32, output: Data)? {
        (loggedIn ? 0 : 1, Data(#"{"loggedIn":\#(loggedIn)}"#.utf8))
    }

    final class Handle: ClaudeCodeProcessHandle, @unchecked Sendable {
        let lines: AsyncStream<String>
        let processIdentifier: Int32 = 4242
        private let continuation: AsyncStream<String>.Continuation
        private let script: [String]
        private let lock = NSLock()
        private var running = true

        init(lines script: [String]) {
            self.script = script
            (lines, continuation) = AsyncStream<String>.makeStream()
        }

        var isRunning: Bool { lock.withLock { running } }

        func send(_ line: String) throws {
            script.forEach { continuation.yield($0) }
        }

        func terminate() {
            lock.withLock { running = false }
            continuation.finish()
        }
    }
}

@Suite("Claude Code subscription configuration", .timeLimit(.minutes(1)))
struct ClaudeCodeSubscriptionConfigurationTests {
    static let executable = "/opt/homebrew/bin/claude"
    static let answer = [
        #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"oi"}}}"#,
        #"{"type":"result","is_error":false,"usage":{}}"#,
    ]
    static let limit = [
        #"{"type":"assistant","message":{"content":[]},"error":"rate_limit"}"#,
        #"{"type":"result","is_error":true}"#,
    ]

    private func consent(accepted: Bool) -> ClaudeCodeRiskConsent {
        let defaults = UserDefaults(suiteName: "claude-code-tests-\(UUID().uuidString)")!
        let consent = ClaudeCodeRiskConsent(defaults: defaults)
        if accepted { consent.accept(at: Date(timeIntervalSince1970: 1_800_000_000)) }
        return consent
    }

    private func discovery(_ claude: ScriptedClaude, installed: Bool = true) -> ClaudeCodeDiscovery {
        ClaudeCodeDiscovery(
            environment: ["HOME": "/Users/tester"],
            runner: claude,
            isExecutable: { installed && $0 == Self.executable }
        )
    }

    private func claudeGenerator(_ claude: ScriptedClaude, accepted: Bool) -> ClaudeCodeGenerator {
        let consent = consent(accepted: accepted)
        return ClaudeCodeGenerator(
            configuration: .init(executable: URL(fileURLWithPath: Self.executable)),
            isRiskAccepted: { consent.isAccepted },
            pool: ClaudeCodeProcessPool(launcher: claude, keepsWarm: false),
            environment: ["PATH": "/usr/bin"]
        )
    }

    private func text(_ stream: AsyncThrowingStream<GenerationEvent, Error>) async throws -> String {
        var text = ""
        for try await event in stream {
            if case let .textDelta(delta) = event { text += delta }
        }
        return text
    }

    private static let request = GenerationRequest(messages: [ChatMessage(role: .user, content: [.text("oi")])])

    // MARK: - Consent

    @Test func consentKeepsOnlyABooleanAndADate() {
        let defaults = UserDefaults(suiteName: "claude-code-tests-\(UUID().uuidString)")!
        let consent = ClaudeCodeRiskConsent(defaults: defaults)
        #expect(!consent.isAccepted)
        #expect(consent.acceptedAt == nil)
        let when = Date(timeIntervalSince1970: 1_800_000_000)
        consent.accept(at: when)
        #expect(consent.isAccepted)
        #expect(consent.acceptedAt == when)
        let stored = defaults.dictionaryRepresentation().filter { $0.key.hasPrefix("Versailles.claudeCode") }
        #expect(Set(stored.keys) == [ClaudeCodeRiskConsent.acceptedKey, ClaudeCodeRiskConsent.acceptedAtKey])
        consent.revoke()
        #expect(!consent.isAccepted)
    }

    @Test func noticeSaysTheRiskIsReal() {
        let pt = ClaudeCodeRiskNotice.body(preferredLanguages: ["pt-BR"])
        #expect(pt.contains("vai contra os termos atuais da Anthropic"))
        #expect(pt.contains("pode ser limitada ou suspensa"))
        let en = ClaudeCodeRiskNotice.body(preferredLanguages: ["en-US"])
        #expect(en.contains("against Anthropic's current terms"))
        #expect(ClaudeCodeRiskNotice.acceptButton(preferredLanguages: ["pt-BR"]) == "Entendo o risco e quero usar")
        #expect(ClaudeCodeRiskNotice.cancelButton(preferredLanguages: ["en"]) == "Cancel")
    }

    // MARK: - Configuration

    @Test func presetBelongsToTheTextGroupWithNoKeyAndNoAddress() throws {
        var configuration = ProvidersConfiguration.defaults
        let entry = try configuration.addClaudeCodeSubscription()
        #expect(entry.type == .claudeCodeSubscription)
        #expect(entry.functionGroup == .text)
        #expect(entry.secretRef == nil && entry.baseURL == nil)
        #expect(entry.model == "claude-haiku-5-5")
        #expect(throws: VersaillesError.self) { try configuration.addClaudeCodeSubscription() }
    }

    @Test func validatorRefusesAKeyAnAddressOrAFlagAsModel() {
        var withKey = ConfiguredProvider.claudeCodeSubscription()
        withKey.secretRef = SecretRef(name: "provider.anthropic.apiKey")
        #expect(ConfigurationValidator.validate(withKey) != nil)
        var withURL = ConfiguredProvider.claudeCodeSubscription()
        withURL.baseURL = URL(string: "https://example.invalid")
        #expect(ConfigurationValidator.validate(withURL) != nil)
        #expect(ConfigurationValidator.validate(.claudeCodeSubscription(model: "-dangerously")) != nil)
        #expect(ConfigurationValidator.validate(.claudeCodeSubscription(model: "opus")) == nil)
    }

    @Test func savedConfigurationRoundTrips() throws {
        var configuration = ProvidersConfiguration()
        try configuration.addClaudeCodeSubscription(model: "sonnet")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ConfigurationStore(fileURL: folder.appendingPathComponent("providers.json"))
        try store.save(configuration)
        #expect(try store.load() == configuration)
    }

    @Test func factoryBuildsTheGeneratorWithoutAnySecret() async throws {
        let factory = ProviderFactory(
            secretStore: InMemorySecretStore(), transport: MockHTTPTransport(),
            claudeCodeConsent: consent(accepted: true),
            claudeCodePool: ClaudeCodeProcessPool(launcher: ScriptedClaude(lines: Self.answer), keepsWarm: false)
        )
        let built = await factory.build(configuration: ProvidersConfiguration(providers: [.claudeCodeSubscription()]))
        #expect(built.issues.isEmpty)
        let generator = try #require(await built.registry.generatorProvider())
        #expect(generator is ClaudeCodeGenerator)
        #expect(generator.displayName == appText("Claude (sua assinatura)", "Claude (your subscription)", chinese: "Claude（已有订阅）"))
    }

    // MARK: - Retry on the next text model

    @Test func withoutConsentTheNextTextModelAnswers() async throws {
        let claude = ScriptedClaude(lines: Self.answer)
        let fallback = try #require(GeneratorFallback.make([claudeGenerator(claude, accepted: false), FakeGeneratorProvider()]))
        #expect(try await text(fallback.generate(Self.request)) == "ok")
        #expect(claude.launches == 0, "nothing runs without the acceptance")
    }

    @Test func usageLimitMovesToTheNextTextModel() async throws {
        let claude = ScriptedClaude(lines: Self.limit)
        let fallback = try #require(GeneratorFallback.make([claudeGenerator(claude, accepted: true), FakeGeneratorProvider()]))
        #expect(try await text(fallback.generate(Self.request)) == "ok")
        #expect(claude.launches == 1)
        #expect(GeneratorFallback.movesOn(after: ClaudeCodeError.processEnded))
        #expect(GeneratorFallback.movesOn(after: ClaudeCodeError.signInRequired))
    }

    @Test func pillMessagesFollowTheSystemLanguage() {
        #expect(SpokenMessages.textModelFailure(ClaudeCodeError.usageLimitReached, preferredLanguages: ["pt-BR"])?
            .contains("limite de uso do seu plano do Claude") == true)
        #expect(SpokenMessages.textModelFailure(ClaudeCodeError.usageLimitReached, preferredLanguages: ["en-US"])?
            .contains("usage limit") == true)
        #expect(SpokenMessages.textModelFailure(ClaudeCodeError.signInRequired, preferredLanguages: ["pt-BR"])?
            .contains("rode claude uma vez") == true)
        #expect(SpokenMessages.textModelFailure(ClaudeCodeError.processEnded, preferredLanguages: ["en"])?
            .contains("closed before finishing") == true)
    }

    // MARK: - Settings model and connection test

    @Test func modelStatesInOrder() async {
        let claude = ScriptedClaude(lines: Self.answer)
        #expect(await ClaudeCodeSubscriptionModel(consent: consent(accepted: false), discovery: discovery(claude)).state() == .riskNotAccepted)
        #expect(await ClaudeCodeSubscriptionModel(consent: consent(accepted: true), discovery: discovery(claude, installed: false)).state() == .notInstalled)
        let signedOut = ScriptedClaude(lines: Self.answer, loggedIn: false)
        #expect(await ClaudeCodeSubscriptionModel(consent: consent(accepted: true), discovery: discovery(signedOut)).state() == .notSignedIn)
        #expect(await ClaudeCodeSubscriptionModel(consent: consent(accepted: true), discovery: discovery(claude)).state() == .ready)
    }

    @Test func acceptingTheRiskChangesTheState() async {
        let model = ClaudeCodeSubscriptionModel(consent: consent(accepted: false), discovery: discovery(ScriptedClaude(lines: Self.answer)))
        #expect(await model.state() == .riskNotAccepted)
        model.acceptRisk()
        #expect(await model.state() == .ready)
        await model.revokeRisk()
        #expect(await model.state() == .riskNotAccepted)
    }

    @Test func choosingAModelAddsOrUpdatesTheEntry() throws {
        let model = ClaudeCodeSubscriptionModel(consent: consent(accepted: true))
        let added = try model.choosingModel("opus", in: ProvidersConfiguration())
        #expect(added.providers.map(\.model) == ["opus"])
        let changed = try model.choosingModel("sonnet", in: added)
        #expect(changed.providers.map(\.model) == ["sonnet"])
        #expect(throws: VersaillesError.self) { try model.choosingModel("--tools", in: added) }
        #expect(ClaudeCodeSubscriptionModel.suggestedModels == ["claude-haiku-5-5", "sonnet", "opus"])
    }

    @Test func connectionTesterChecksWithoutGenerating() async {
        let claude = ScriptedClaude(lines: Self.answer)
        let tester = { (accepted: Bool, installed: Bool) in
            ProviderConnectionTester(
                secretStore: InMemorySecretStore(), transport: MockHTTPTransport(),
                claudeCodeConsent: self.consent(accepted: accepted),
                claudeCodeDiscovery: self.discovery(claude, installed: installed)
            )
        }
        let refused = await tester(false, true).test(.claudeCodeSubscription())
        #expect(!refused.isSuccess && refused.failure == .invalidConfiguration)
        let missing = await tester(true, false).test(.claudeCodeSubscription())
        #expect(!missing.isSuccess && missing.messagePtBR.contains(appText("não está instalado", "not installed")))
        let ready = await tester(true, true).test(.claudeCodeSubscription())
        #expect(ready.isSuccess)
        #expect(claude.launches == 0, "the free check never starts a generation")
        let models = await tester(true, true).listModels(for: .claudeCodeSubscription())
        #expect(models == .loaded(["claude-haiku-5-5", "sonnet", "opus"].map { ProviderModelInfo(id: $0) }))
    }
}
