import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import VersaillesRuntime
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport

/// Scripted transport that records requests and answers via a handler (or throws).
final class StubTransport: HTTPTransport, @unchecked Sendable {
    typealias Handler = @Sendable (HTTPRequest) async throws -> HTTPResponse

    private let lock = NSLock()
    private var recorded: [HTTPRequest] = []
    private let handler: Handler

    init(handler: @escaping Handler) {
        self.handler = handler
    }

    func recordedRequests() -> [HTTPRequest] {
        lock.withLock { recorded }
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        lock.withLock { recorded.append(request) }
        return try await handler(request)
    }

    func stream(_ request: HTTPRequest) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { continuation in
            continuation.finish(throwing: VersaillesError.unsupported("stream not used in these tests"))
        }
    }
}

private actor CancellingSecretStore: SecretStore {
    func secret(for ref: SecretRef) async throws -> Secret? { throw CancellationError() }
    func setSecret(_ secret: Secret, for ref: SecretRef) async throws {}
    func removeSecret(for ref: SecretRef) async throws {}
}

private actor RealConnectionPermissionsFake: PermissionsProvider {
    func status(_ permission: Permission) async -> PermissionStatus { .notDetermined }
    func request(_ permission: Permission) async -> PermissionStatus { .notDetermined }
    func openSystemSettings(for permission: Permission) async {}
}

@Suite("Real connection tester")
struct ProviderConnectionTesterTests {
    var fakeKey: String { "qg-sk-TESTSECRET1234567890" }

    private func quebraEntry(baseURL: URL? = URL(string: "https://api.quebragalho.dev/v1")) -> ConfiguredProvider {
        var entry = ConfiguredProvider.quebraGalho()
        entry.baseURL = baseURL
        return entry
    }

    private func testerWithKey(_ transport: any HTTPTransport, timeout: Duration = .seconds(10)) async throws -> ProviderConnectionTester {
        let secrets = InMemorySecretStore()
        try await secrets.setSecret(Secret(fakeKey), for: SecretRef(name: "provider.quebragalho.apiKey"))
        return ProviderConnectionTester(secretStore: secrets, transport: transport, timeout: timeout)
    }

    private func assertReportHasNoKey(_ report: ProviderConnectionReport) throws {
        #expect(!report.messagePtBR.contains(fakeKey))
        #expect(!String(describing: report).contains(fakeKey))
        let encoded = String(decoding: try JSONEncoder().encode(report), as: UTF8.self)
        #expect(!encoded.contains(fakeKey))
    }

    // MARK: - Status mapping (MockTransport-style stub)

    @Test func okOn200SendsBearerToModelsAndNeverLeaksKey() async throws {
        let transport = StubTransport { _ in HTTPResponse(statusCode: 200, body: Data("{}".utf8)) }
        let tester = try await testerWithKey(transport)
        let report = await tester.test(quebraEntry())

        #expect(report.isSuccess)
        #expect(report.failure == nil)
        #expect(report.checkedEndpoint == "/v1/models")
        #expect(report.messagePtBR.contains(appText("funcionando", "working", chinese: "连接成功")))
        let requests = transport.recordedRequests()
        #expect(requests.count == 1)
        #expect(requests[0].method == "GET")
        #expect(requests[0].url.path == "/v1/models")
        #expect(requests[0].headers["Authorization"] == "Bearer \(fakeKey)")
        try assertReportHasNoKey(report)
        // Even the request's own debug form redacts the header.
        #expect(!requests[0].debugDescription.contains(fakeKey))
    }

    @Test func rejectedKeyOn401And403() async throws {
        for status in [401, 403] {
            let transport = StubTransport { _ in HTTPResponse(statusCode: status, body: Data("{\"error\":{\"code\":\"invalid_api_key\"}}".utf8)) }
            let tester = try await testerWithKey(transport)
            let report = await tester.test(quebraEntry())
            #expect(report.isSuccess == false)
            #expect(report.failure == .rejectedKey)
            #expect(report.httpStatus == status)
            #expect(report.messagePtBR.contains(appText("recusada", "rejected", chinese: "被拒绝")))
            try assertReportHasNoKey(report)
        }
    }

    @Test func insufficientBalanceOn402() async throws {
        let transport = StubTransport { _ in HTTPResponse(statusCode: 402, body: Data("{\"error\":{\"code\":\"insufficient_balance\"}}".utf8)) }
        let tester = try await testerWithKey(transport)
        let report = await tester.test(quebraEntry())
        #expect(report.failure == .insufficientBalance)
        #expect(report.httpStatus == 402)
        #expect(report.messagePtBR.contains(appText("Sem saldo", "No balance", chinese: "余额不足")))
        try assertReportHasNoKey(report)
    }

    @Test func endpointNotFoundOn404AndServerErrorOn500() async throws {
        let notFound = StubTransport { _ in HTTPResponse(statusCode: 404, body: Data()) }
        let report404 = await (try await testerWithKey(notFound)).test(quebraEntry())
        #expect(report404.failure == .endpointNotFound)
        #expect(report404.messagePtBR.contains("404"))

        let broken = StubTransport { _ in HTTPResponse(statusCode: 500, body: Data()) }
        let report500 = await (try await testerWithKey(broken)).test(quebraEntry())
        #expect(report500.failure == .serverError)
        #expect(report500.httpStatus == 500)
    }

    @Test func timeoutWhenTransportNeverAnswersInTime() async throws {
        let transport = StubTransport { _ in
            try await Task.sleep(for: .seconds(30))
            return HTTPResponse(statusCode: 200)
        }
        let tester = try await testerWithKey(transport, timeout: .milliseconds(200))
        let report = await tester.test(quebraEntry())
        #expect(report.failure == .timeout)
        #expect(report.messagePtBR.contains(appText("demorou", "took too long", chinese: "超时")))
        try assertReportHasNoKey(report)
    }

    @Test func transportHttpErrorWithKeyInBodyPreviewIsScrubbed() async throws {
        // A transport error whose preview contains the key must not reach the report.
        let transport = StubTransport { _ in
            throw VersaillesError.http(status: 401, bodyPreview: "denied for \(fakeKey)")
        }
        let tester = try await testerWithKey(transport)
        let report = await tester.test(quebraEntry())
        #expect(report.failure == .rejectedKey)
        try assertReportHasNoKey(report)
    }

    @Test func missingSecretSkipsNetworkEntirely() async throws {
        let transport = StubTransport { _ in HTTPResponse(statusCode: 200) }
        let tester = ProviderConnectionTester(secretStore: InMemorySecretStore(), transport: transport)
        let report = await tester.test(quebraEntry())
        #expect(report.failure == .missingSecret)
        #expect(transport.recordedRequests().isEmpty)
    }

    @Test func invalidBaseURLSkipsNetwork() async throws {
        let transport = StubTransport { _ in HTTPResponse(statusCode: 200) }
        let tester = try await testerWithKey(transport)
        var entry = quebraEntry()
        entry.baseURL = nil
        let report = await tester.test(entry)
        #expect(report.failure == .invalidConfiguration)
        #expect(transport.recordedRequests().isEmpty)
    }

    // MARK: - A1: invalid base addresses never reach the network (same validator as persistence)

    private var hostileBaseURLs: [String] {
        [
            "https://user:passPROBE@evil.example/v1",
            "https://user@evil.example/v1",
            "http://192.168.1.50:9999/v1",
            "http://api.example.com/v1",
            "file:///tmp/evil",
            "ftp://api.example.com/v1",
            "https://api.example.com:99999/v1",
            "https://api.example.com:0/v1",
            "https://api.example.com/v1?api_key=segredo123456",
            "https://api.example.com/v1#frag",
        ]
    }

    @Test func invalidBaseURLMatrixMakesZeroRequestsOnTest() async throws {
        for raw in hostileBaseURLs {
            let transport = StubTransport { _ in HTTPResponse(statusCode: 200, body: Data("{}".utf8)) }
            let tester = try await testerWithKey(transport)
            var entry = quebraEntry()
            entry.baseURL = URL(string: raw)
            let report = await tester.test(entry)
            #expect(report.failure == .invalidConfiguration, "case: \(raw)")
            #expect(report.isSuccess == false, "case: \(raw)")
            #expect(report.messagePtBR.contains(appText("inválido", "Invalid", chinese: "无效")), "case: \(raw)")
            #expect(report.messagePtBR.contains(appText("Nenhuma chamada", "No call", chinese: "未发送请求")), "case: \(raw)")
            #expect(transport.recordedRequests().isEmpty, "case: \(raw)")
            try assertReportHasNoKey(report)
        }
    }

    @Test func invalidBaseURLMatrixMakesZeroRequestsOnListModels() async throws {
        for raw in hostileBaseURLs {
            let transport = StubTransport { _ in HTTPResponse(statusCode: 200, body: Data("{}".utf8)) }
            let tester = try await testerWithKey(transport)
            var entry = quebraEntry()
            entry.baseURL = URL(string: raw)
            let result = await tester.listModels(for: entry)
            guard case let .unavailable(report) = result else {
                Issue.record("Expected unavailable for \(raw), got \(result)")
                continue
            }
            #expect(report.failure == .invalidConfiguration, "case: \(raw)")
            #expect(transport.recordedRequests().isEmpty, "case: \(raw)")
        }
    }

    @Test func invalidBaseURLMatrixMakesZeroRequestsOnJevRealCall() async throws {
        for raw in hostileBaseURLs {
            let transport = StubTransport { _ in HTTPResponse(statusCode: 200, body: Data("{}".utf8)) }
            let secrets = InMemorySecretStore()
            try await secrets.setSecret(Secret("jev-secret-key-123456"), for: SecretRef(name: "provider.jev.apiKey"))
            let tester = ProviderConnectionTester(secretStore: secrets, transport: transport)
            var entry = ConfiguredProvider.jev()
            entry.baseURL = URL(string: raw)
            let report = await tester.testJevWithRealCall(entry)
            #expect(report.failure == .invalidConfiguration, "case: \(raw)")
            #expect(report.performedPaidCall == false, "case: \(raw)")
            #expect(report.mayCostMoney == true, "case: \(raw)")
            #expect(transport.recordedRequests().isEmpty, "case: \(raw)")
        }
    }

    @Test func flowRejectsCallerSuppliedInvalidBaseURLWithoutNetwork() async throws {
        let transport = StubTransport { _ in HTTPResponse(statusCode: 200, body: Data("{}".utf8)) }
        let secrets = InMemorySecretStore()
        try await secrets.setSecret(Secret(fakeKey), for: SecretRef(name: "provider.quebragalho.apiKey"))
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("versailles-realtest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let flow = OnboardingFlow(
            permissions: RealConnectionPermissionsFake(),
            hardware: FakeHardwareProfile(hardwareInfo: HardwareInfo(
                chip: "Apple M4", architecture: "arm64", physicalMemoryBytes: 16 * 1_073_741_824,
                performanceCores: 4, efficiencyCores: 6, hasNeuralEngine: true, osName: "macOS",
                osVersion: OSVersion(major: 27, minor: 3, patch: 0)
            )),
            secretStore: secrets,
            configurationStore: ConfigurationStore(fileURL: dir.appendingPathComponent("providers.json")),
            transport: transport
        )
        var entry = ConfiguredProvider.quebraGalho()
        entry.baseURL = URL(string: "https://user:passPROBE@evil.example/v1")
        let config = ProvidersConfiguration(providers: [entry])
        let report = await flow.testProviderConnection(providerID: ProviderID(rawValue: "quebragalho"), in: config)
        #expect(report?.failure == .invalidConfiguration)
        let listed = await flow.listProviderModels(providerID: ProviderID(rawValue: "quebragalho"), in: config)
        guard case let .unavailable(listedReport)? = listed else {
            Issue.record("Expected unavailable listing, got \(String(describing: listed))")
            return
        }
        #expect(listedReport.failure == .invalidConfiguration)
        #expect(transport.recordedRequests().isEmpty)
    }

    // MARK: - A3: final endpoint URL for every preset

    @Test func modelsEndpointIsCorrectForEveryPreset() {
        let tester = ProviderConnectionTester(
            secretStore: InMemorySecretStore(),
            transport: StubTransport { _ in HTTPResponse(statusCode: 200) }
        )
        let cases: [(ConfiguredProvider, String?)] = [
            (ConfiguredProvider.jev(), "https://api.typesafe.ai/v1/systemone"),
            (ConfiguredProvider.geminiDecision(), "https://generativelanguage.googleapis.com/v1beta/models"),
            (ConfiguredProvider.gemini(), "https://generativelanguage.googleapis.com/v1beta/models"),
            (ConfiguredProvider.anthropic(), "https://api.anthropic.com/v1/models"),
            (ConfiguredProvider.openAI(), "https://api.openai.com/v1/models"),
            (ConfiguredProvider.openRouter(), "https://openrouter.ai/api/v1/models"),
            (ConfiguredProvider.ollama(), "http://localhost:11434/v1/models"),
            (ConfiguredProvider.lmStudio(), "http://localhost:1234/v1/models"),
            (ConfiguredProvider.quebraGalho(), "https://api.quebragalho.dev/v1/models"),
            (ConfiguredProvider.quebraGalhoAnthropic(), "https://api.quebragalho.dev/v1/models"),
            (ConfiguredProvider.openAISpeechToText(), "https://api.openai.com/v1/models"),
            (ConfiguredProvider.openAITextToSpeech(), "https://api.openai.com/v1/models"),
            (ConfiguredProvider.appleSpeech(), nil),
        ]
        for (entry, expected) in cases {
            #expect(tester.modelsEndpoint(for: entry)?.absoluteString == expected, "preset: \(entry.id.rawValue)")
        }
        // Speech base already carrying `/v1` must not duplicate the segment.
        var speech = ConfiguredProvider.openAISpeechToText()
        speech.baseURL = URL(string: "https://api.openai.com/v1")
        #expect(tester.modelsEndpoint(for: speech)?.absoluteString == "https://api.openai.com/v1/models")
    }

    @Test func openAISpeechTestAndListHitV1Models() async throws {
        let transport = StubTransport { _ in HTTPResponse(statusCode: 200, body: Data("{\"data\":[{\"id\":\"whisper-1\"}]}".utf8)) }
        let secrets = InMemorySecretStore()
        try await secrets.setSecret(Secret("openai-secret-key-123456"), for: SecretRef(name: "provider.openai.apiKey"))
        let tester = ProviderConnectionTester(secretStore: secrets, transport: transport)
        let entry = ConfiguredProvider.openAISpeechToText()
        let report = await tester.test(entry)
        #expect(report.isSuccess)
        let listed = await tester.listModels(for: entry)
        guard case let .loaded(models) = listed else {
            Issue.record("Expected loaded speech models, got \(listed)")
            return
        }
        #expect(models.map(\.id) == ["whisper-1"])
        #expect(transport.recordedRequests().map { $0.url.absoluteString } == [
            "https://api.openai.com/v1/models", "https://api.openai.com/v1/models",
        ])
    }

    @Test func status405MessageNames405Not404() async throws {
        let transport = StubTransport { _ in HTTPResponse(statusCode: 405, body: Data()) }
        let tester = try await testerWithKey(transport)
        let report = await tester.test(quebraEntry())
        #expect(report.failure == .endpointNotFound)
        #expect(report.messagePtBR.contains(appText("(405)", "(405)", chinese: "（405）")))
        #expect(!report.messagePtBR.contains("(404)"))
    }

    @Test func cancellationWhileResolvingSecretReportsCancelled() async throws {
        let transport = StubTransport { _ in HTTPResponse(statusCode: 200) }
        let tester = ProviderConnectionTester(secretStore: CancellingSecretStore(), transport: transport)
        let report = await tester.test(quebraEntry())
        #expect(report.failure == .cancelled)
        #expect(transport.recordedRequests().isEmpty)
    }

    // MARK: - Jev: free test never calls; paid call is explicit and singular

    @Test func jevDefaultTestMakesNoRequestAtAll() async throws {
        let transport = StubTransport { _ in HTTPResponse(statusCode: 200) }
        let tester = ProviderConnectionTester(secretStore: InMemorySecretStore(), transport: transport)
        let report = await tester.test(ConfiguredProvider.jev())
        #expect(report.isSuccess == false)
        #expect(report.failure == .noFreeEndpoint)
        #expect(report.mayCostMoney == true)
        #expect(report.performedPaidCall == false)
        #expect(report.messagePtBR.contains(appText("Nada foi enviado", "Nothing was sent", chinese: "未发送任何内容")))
        #expect(transport.recordedRequests().isEmpty)
    }

    @Test func jevRealCallIsOneMinimalSystemonePost() async throws {
        let transport = StubTransport { _ in HTTPResponse(statusCode: 200, body: Data("{\"model\":\"jev-1.16.0\",\"answers\":{\"ping\":{\"type\":\"noul\",\"noul\":0.71}}}".utf8)) }
        let secrets = InMemorySecretStore()
        try await secrets.setSecret(Secret("jev-secret-key-123456"), for: SecretRef(name: "provider.jev.apiKey"))
        let tester = ProviderConnectionTester(secretStore: secrets, transport: transport, timeout: .seconds(5))

        let report = await tester.testJevWithRealCall(ConfiguredProvider.jev())
        #expect(report.isSuccess)
        #expect(report.mayCostMoney == true)
        #expect(report.performedPaidCall == true)
        let requests = transport.recordedRequests()
        #expect(requests.count == 1)
        #expect(requests[0].method == "POST")
        #expect(requests[0].url.path == "/v1/systemone")
        let body = String(decoding: requests[0].body ?? Data(), as: UTF8.self)
        #expect(body.contains("\"ping\""))
        #expect(body.contains("jev-1.16.0"))
        #expect(!String(describing: report).contains("jev-secret-key-123456"))
    }

    @Test func jevRealCallMaps401And402() async throws {
        for (status, expected) in [(401, ProviderConnectionFailure.rejectedKey), (402, ProviderConnectionFailure.insufficientBalance)] {
            let transport = StubTransport { _ in HTTPResponse(statusCode: status, body: Data()) }
            let secrets = InMemorySecretStore()
            try await secrets.setSecret(Secret("jev-secret-key-123456"), for: SecretRef(name: "provider.jev.apiKey"))
            let tester = ProviderConnectionTester(secretStore: secrets, transport: transport)
            let report = await tester.testJevWithRealCall(ConfiguredProvider.jev())
            #expect(report.failure == expected)
            #expect(report.performedPaidCall == true)
            #expect(transport.recordedRequests().count == 1)
        }
    }

    @Test func realCallRefusesNonJevWithoutNetwork() async throws {
        let transport = StubTransport { _ in HTTPResponse(statusCode: 200) }
        let tester = try await testerWithKey(transport)
        let report = await tester.testJevWithRealCall(quebraEntry())
        #expect(report.failure == .invalidConfiguration)
        #expect(report.performedPaidCall == false)
        #expect(transport.recordedRequests().isEmpty)
    }

    // MARK: - Model listing and parsing

    @Test func listModelsParsesOpenAIStyleWithSpecSheet() async throws {
        let body = """
        {"data":[
          {"id":"muse-ember-1.1","context_length":1048576,"vision":true,"tools":true,"type":"text"},
          {"id":"qg-image-1","type":"image"},
          {"id":"kimi-k3.1-pro","capabilities":["vision","tool_calling"]}
        ]}
        """
        let transport = StubTransport { _ in HTTPResponse(statusCode: 200, body: Data(body.utf8)) }
        let tester = try await testerWithKey(transport)
        let result = await tester.listModels(for: quebraEntry())
        guard case let .loaded(models) = result else {
            Issue.record("Expected loaded models, got \(result)")
            return
        }
        // Sorted by id, and without the one that only draws.
        try #require(models.map(\.id) == ["kimi-k3.1-pro", "muse-ember-1.1"])
        #expect(models[1].supportsImageInput == true)
        #expect(models[1].supportsTools == true)
        #expect(models[1].contextWindowTokens == 1048576)
        #expect(models[0].supportsImageInput == true)
        #expect(models[0].supportsTools == true)
    }

    @Test func listModelsParsesGeminiAndAnthropicStyles() async throws {
        let geminiBody = """
        {"models":[{"name":"models/gemini-3.5-flash-lite","displayName":"Gemini 3.5 Flash-Lite","supportedGenerationMethods":["generateContent"]}]}
        """
        let geminiTransport = StubTransport { _ in HTTPResponse(statusCode: 200, body: Data(geminiBody.utf8)) }
        let secrets = InMemorySecretStore()
        try await secrets.setSecret(Secret("gemini-key-123456"), for: SecretRef(name: "provider.gemini.apiKey"))
        let geminiTester = ProviderConnectionTester(secretStore: secrets, transport: geminiTransport)
        var geminiEntry = ConfiguredProvider.gemini()
        geminiEntry.baseURL = URL(string: "https://generativelanguage.googleapis.com/v1beta")
        let geminiResult = await geminiTester.listModels(for: geminiEntry)
        guard case let .loaded(geminiModels) = geminiResult, let first = geminiModels.first else {
            Issue.record("Expected Gemini models, got \(geminiResult)")
            return
        }
        #expect(first.id == "gemini-3.5-flash-lite")
        #expect(first.displayName == "Gemini 3.5 Flash-Lite")
        // Key travels in a header, never in the URL.
        #expect(geminiTransport.recordedRequests().first?.url.absoluteString.contains("gemini-key") == false)
        #expect(geminiTransport.recordedRequests().first?.headers["x-goog-api-key"] == "gemini-key-123456")

        let anthropicBody = """
        {"data":[{"id":"claude-haiku-5-5","display_name":"Claude Haiku","max_input_tokens":200000}]}
        """
        let anthropicTransport = StubTransport { _ in HTTPResponse(statusCode: 200, body: Data(anthropicBody.utf8)) }
        let anthropicSecrets = InMemorySecretStore()
        try await anthropicSecrets.setSecret(Secret("anthropic-key-123456"), for: SecretRef(name: "provider.anthropic.apiKey"))
        let anthropicTester = ProviderConnectionTester(secretStore: anthropicSecrets, transport: anthropicTransport)
        let result = await anthropicTester.listModels(for: ConfiguredProvider.anthropic())
        guard case let .loaded(models) = result, let model = models.first else {
            Issue.record("Expected Anthropic models, got \(result)")
            return
        }
        #expect(model.id == "claude-haiku-5-5")
        #expect(model.displayName == "Claude Haiku")
        #expect(anthropicTransport.recordedRequests().first?.url.path == "/v1/models")
    }

    @Test func listModelsUnavailableOn404ForFreeTextFallback() async throws {
        let transport = StubTransport { _ in HTTPResponse(statusCode: 404, body: Data()) }
        let tester = try await testerWithKey(transport)
        let result = await tester.listModels(for: quebraEntry())
        guard case let .unavailable(report) = result else {
            Issue.record("Expected unavailable, got \(result)")
            return
        }
        #expect(report.failure == .endpointNotFound)
    }

    @Test func parseModelsHandlesPortugueseSpecSheetKeys() {
        // QuebraGalho ficha in pt-BR naming (docs, 19/12/2026): ferramentas/visão/contexto.
        let body = Data("""
        {"data":[{"id":"modelo-x","ferramentas":true,"visão":true,"contexto":262144}]}
        """.utf8)
        let models = ProviderConnectionTester.parseModels(from: body)
        #expect(models?.count == 1)
        #expect(models?.first?.supportsTools == true)
        #expect(models?.first?.supportsImageInput == true)
        #expect(models?.first?.contextWindowTokens == 262144)
    }

    // MARK: - Real loopback HTTP server

    @Test func localServer200401402AndTimeout() async throws {
        let server = try LocalHTTPServer { path in
            if path.hasSuffix("/slow/models") {
                return LocalHTTPServer.StubResponse(status: 200, body: "{}", delaySeconds: 2)
            }
            if path.hasSuffix("/unauthorized/models") {
                return LocalHTTPServer.StubResponse(status: 401, body: "{\"error\":{\"code\":\"invalid_api_key\"}}")
            }
            if path.hasSuffix("/broke/models") {
                return LocalHTTPServer.StubResponse(status: 402, body: "{\"error\":{\"code\":\"insufficient_balance\"}}")
            }
            return LocalHTTPServer.StubResponse(status: 200, body: "{\"data\":[{\"id\":\"muse-ember-1.1\"}]}")
        }
        defer { server.stop() }

        // 200 + model list over a real socket.
        let okTransport = URLSessionTransport()
        let okTester = try await testerWithKey(okTransport)
        let okReport = await okTester.test(quebraEntry(baseURL: server.baseURL))
        #expect(okReport.isSuccess)
        let listed = await okTester.listModels(for: quebraEntry(baseURL: server.baseURL))
        guard case let .loaded(models) = listed else {
            Issue.record("Expected loaded from local server, got \(listed)")
            return
        }
        #expect(models.map(\.id) == ["muse-ember-1.1"])

        // 401 → rejectedKey; 402 → insufficientBalance.
        let report401 = await okTester.test(quebraEntry(baseURL: server.url("/unauthorized")))
        #expect(report401.failure == .rejectedKey)
        let report402 = await okTester.test(quebraEntry(baseURL: server.url("/broke")))
        #expect(report402.failure == .insufficientBalance)

        // Timeout: server delays 2s, tester deadline is 300ms.
        let impatient = try await testerWithKey(okTransport, timeout: .milliseconds(300))
        let slowReport = await impatient.test(quebraEntry(baseURL: server.url("/slow")))
        #expect(slowReport.failure == .timeout)
    }

    @Test func unreachableWhenLoopbackPortIsClosed() async throws {
        let server = try LocalHTTPServer { _ in LocalHTTPServer.StubResponse(status: 200, body: "{}") }
        let deadBase = server.url("/v1")
        server.stop()

        let tester = try await testerWithKey(URLSessionTransport(), timeout: .seconds(5))
        let report = await tester.test(quebraEntry(baseURL: deadBase))
        #expect(report.failure == .unreachable)
        #expect(report.messagePtBR.contains(appText("endereço", "address", chinese: "地址")))
        try assertReportHasNoKey(report)
    }

    // MARK: - OnboardingFlow wiring

    @Test func flowRealTestPersistsOnlyClosedCodes() async throws {
        let transport = StubTransport { _ in HTTPResponse(statusCode: 402, body: Data()) }
        let secrets = InMemorySecretStore()
        try await secrets.setSecret(Secret(fakeKey), for: SecretRef(name: "provider.quebragalho.apiKey"))
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("versailles-realtest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        var config = ProvidersConfiguration(providers: [])
        _ = try config.addQuebraGalho()

        let flow = OnboardingFlow(
            permissions: RealConnectionPermissionsFake(),
            hardware: FakeHardwareProfile(hardwareInfo: HardwareInfo(
                chip: "Apple M4", architecture: "arm64", physicalMemoryBytes: 16 * 1_073_741_824,
                performanceCores: 4, efficiencyCores: 6, hasNeuralEngine: true, osName: "macOS",
                osVersion: OSVersion(major: 27, minor: 3, patch: 0)
            )),
            secretStore: secrets,
            configurationStore: ConfigurationStore(fileURL: dir.appendingPathComponent("providers.json")),
            transport: transport,
            stateStore: OnboardingStateStore(fileURL: dir.appendingPathComponent("onboarding.json"))
        )

        let report = await flow.testProviderConnection(providerID: ProviderID(rawValue: "quebragalho"), in: config)
        #expect(report?.failure == .insufficientBalance)
        let persisted = await flow.currentState().lastConnectionTest
        #expect(persisted == .failed(providerID: ProviderID(rawValue: "quebragalho"), message: "insufficient_balance"))

        // Unknown provider id → nil, no invented report.
        let missing = await flow.testProviderConnection(providerID: ProviderID(rawValue: "nope"), in: config)
        #expect(missing == nil)
    }

    @Test func flowJevDefaultIsFreeAndRealCallIsExplicit() async throws {
        let transport = StubTransport { _ in HTTPResponse(statusCode: 200, body: Data("{\"model\":\"jev-1.16.0\",\"answers\":{\"ping\":{\"type\":\"noul\",\"noul\":0.71}}}".utf8)) }
        let secrets = InMemorySecretStore()
        try await secrets.setSecret(Secret("jev-secret-key-123456"), for: SecretRef(name: "provider.jev.apiKey"))
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("versailles-realtest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let flow = OnboardingFlow(
            permissions: RealConnectionPermissionsFake(),
            hardware: FakeHardwareProfile(hardwareInfo: HardwareInfo(
                chip: "Apple M4", architecture: "arm64", physicalMemoryBytes: 16 * 1_073_741_824,
                performanceCores: 4, efficiencyCores: 6, hasNeuralEngine: true, osName: "macOS",
                osVersion: OSVersion(major: 27, minor: 3, patch: 0)
            )),
            secretStore: secrets,
            configurationStore: ConfigurationStore(fileURL: dir.appendingPathComponent("providers.json")),
            transport: transport
        )
        let config = ProvidersConfiguration(providers: [.jev()])

        let free = await flow.testProviderConnection(providerID: ProviderID(rawValue: "jev"), in: config)
        #expect(free?.failure == .noFreeEndpoint)
        #expect(transport.recordedRequests().isEmpty)
        let persistedFree = await flow.currentState().lastConnectionTest
        #expect(persistedFree == .failed(providerID: ProviderID(rawValue: "jev"), message: "no_free_endpoint"))

        let paid = await flow.testProviderWithRealCall(providerID: ProviderID(rawValue: "jev"), in: config)
        #expect(paid?.isSuccess == true)
        #expect(paid?.performedPaidCall == true)
        #expect(transport.recordedRequests().count == 1)
        let persistedPaid = await flow.currentState().lastConnectionTest
        #expect(persistedPaid == .passed(providerID: ProviderID(rawValue: "jev"), detail: "paid_call_ok"))
    }
}
