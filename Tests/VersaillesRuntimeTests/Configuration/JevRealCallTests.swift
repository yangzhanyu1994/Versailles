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

private actor JevPermissionsFake: PermissionsProvider {
    func status(_ permission: Permission) async -> PermissionStatus { .notDetermined }
    func request(_ permission: Permission) async -> PermissionStatus { .notDetermined }
    func openSystemSettings(for permission: Permission) async {}
}

/// Regression suite for the Jev "real call" test: the 422 the user saw came from the test
/// sending `criteria` as a string for a `noul` question (the server wants an object there).
@Suite("Jev real call test")
struct JevRealCallTests {
    static let jevKey = "jev-secret-key-123456"
    static let okBody = "{\"model\":\"jev-1.16.0\",\"answers\":{\"ping\":{\"type\":\"noul\",\"noul\":0.71}}}"
    static let fastAPI422 = """
    {"detail":[{"type":"model_attributes_type","loc":["body","questions","ping","noul","criteria"],\
    "msg":"Input should be a valid dictionary or object to extract fields from","input":"SENSITIVE-INPUT-ECHO"}]}
    """

    private func tester(
        _ transport: any HTTPTransport, timeout: Duration = .seconds(5)
    ) async throws -> ProviderConnectionTester {
        let secrets = InMemorySecretStore()
        try await secrets.setSecret(Secret(Self.jevKey), for: SecretRef(name: "provider.jev.apiKey"))
        return ProviderConnectionTester(secretStore: secrets, transport: transport, timeout: timeout)
    }

    /// Jev is HTTPS-only, so the entry keeps an https address and `LoopbackRedirect` moves the
    /// request to the local server (path preserved) while still using a real socket.
    private func jev(baseURL: URL) -> ConfiguredProvider {
        var entry = ConfiguredProvider.jev()
        entry.baseURL = URL(string: "https://api.typesafe.ai" + baseURL.path)
        return entry
    }

    private func assertNoKey(_ report: ProviderConnectionReport) {
        #expect(!report.messagePtBR.contains(Self.jevKey))
        #expect(!String(describing: report).contains(Self.jevKey))
    }

    // MARK: - Wire body

    @Test func bodyMatchesProductionProviderAndHasNoCriteriaString() async throws {
        let transport = StubTransport { _ in HTTPResponse(statusCode: 200, body: Data(Self.okBody.utf8)) }
        let report = await (try await tester(transport)).testJevWithRealCall(ConfiguredProvider.jev())
        #expect(report.isSuccess)

        let sent = try #require(transport.recordedRequests().first)
        let sentBody = try #require(sent.body)
        let sentJSON = try JSONSerialization.jsonObject(with: sentBody)
        let sentObject = try #require(sentJSON as? NSDictionary)

        // The same request built by the production provider for the same decision.
        let reference = StubTransport { _ in HTTPResponse(statusCode: 200, body: Data(Self.okBody.utf8)) }
        let provider = JevDecisionProvider(
            configuration: .init(apiKey: Secret(Self.jevKey)), transport: reference
        )
        _ = try await provider.decide(DecisionRequest(
            evidence: [NamedEvidence(key: "state", value: .text("ping"))],
            questions: ["ping": DecisionQuestion(instructions: "Is the state a connection test ping?", kind: .noul)]
        ))
        let referenceBody = try #require(reference.recordedRequests().first?.body)
        let referenceJSON = try JSONSerialization.jsonObject(with: referenceBody)
        let referenceObject = try #require(referenceJSON as? NSDictionary)
        #expect(sentObject == referenceObject)

        // Exactly the minimal body verified live: 200 with `state` = "ping", no `criteria`.
        let questions = sentObject["questions"] as? NSDictionary
        let question = try #require(questions?["ping"] as? NSDictionary)
        #expect(question["type"] as? String == "noul")
        #expect(question["criteria"] == nil)
        #expect(sentObject["state"] as? String == "ping")
    }

    // MARK: - Status mapping over a real loopback server

    @Test func status400And422AreRefusalsNotTransient() async throws {
        let server = try LocalHTTPServer { path in
            if path.hasSuffix("/bad400/systemone") {
                return .init(status: 400, body: "{\"error\":{\"message\":\"Invalid image request\"}}")
            }
            return .init(status: 422, body: Self.fastAPI422)
        }
        defer { server.stop() }
        let tester = try await tester(LoopbackRedirect(server))

        let r422 = await tester.testJevWithRealCall(jev(baseURL: server.url("/v1")))
        #expect(r422.failure == .requestRejected)
        #expect(r422.httpStatus == nil || r422.httpStatus == 422)
        #expect(r422.messagePtBR.hasPrefix(appText("O provedor recusou o pedido de teste (422): ", "The provider rejected the test request (422): ", chinese: "服务商拒绝了测试请求（422）：")))
        #expect(r422.messagePtBR.contains("questions.ping.noul.criteria"))
        #expect(r422.messagePtBR.contains("Input should be a valid dictionary"))
        #expect(!r422.messagePtBR.contains(appText("Tente de novo", "Try again", chinese: "重试")))
        #expect(!r422.messagePtBR.contains("SENSITIVE-INPUT-ECHO"), "never echo the request input")
        #expect(r422.performedPaidCall)
        assertNoKey(r422)

        let r400 = await tester.testJevWithRealCall(jev(baseURL: server.url("/bad400")))
        #expect(r400.failure == .requestRejected)
        #expect(r400.messagePtBR == appText("O provedor recusou o pedido de teste (400): Invalid image request", "The provider rejected the test request (400): Invalid image request", chinese: "服务商拒绝了测试请求（400）：Invalid image request"))
    }

    @Test func status429And503AreTransient() async throws {
        let server = try LocalHTTPServer { path in
            path.hasSuffix("/slow-down/systemone")
                ? .init(status: 429, body: "{\"detail\":\"rate limit\"}")
                : .init(status: 503, body: "upstream unavailable")
        }
        defer { server.stop() }
        let tester = try await tester(LoopbackRedirect(server))

        let r429 = await tester.testJevWithRealCall(jev(baseURL: server.url("/slow-down")))
        #expect(r429.failure == .rateLimited)
        #expect(r429.messagePtBR.contains(appText("(429)", "(429)", chinese: "（429）")))
        #expect(r429.messagePtBR.contains(appText("Tente de novo em instantes", "Try again in a moment", chinese: "稍后重试")))

        let r503 = await tester.testJevWithRealCall(jev(baseURL: server.url("/v1")))
        #expect(r503.failure == .serverError)
        #expect(r503.messagePtBR.contains(appText("(503)", "(503)", chinese: "（503）")))
        #expect(r503.messagePtBR.contains(appText("Tente de novo em instantes", "Try again in a moment", chinese: "稍后重试")))
        assertNoKey(r429)
        assertNoKey(r503)
    }

    @Test func timeoutIsTransient() async throws {
        let server = try LocalHTTPServer { _ in .init(status: 200, body: Self.okBody, delaySeconds: 2) }
        defer { server.stop() }
        let impatient = try await tester(LoopbackRedirect(server), timeout: .milliseconds(300))
        let report = await impatient.testJevWithRealCall(jev(baseURL: server.baseURL))
        #expect(report.failure == .timeout)
        #expect(report.messagePtBR.contains(appText("Tente de novo em instantes", "Try again in a moment", chinese: "稍后重试")))
    }

    /// The request's own `timeoutInterval` equals the tester's deadline, so URLSession can give
    /// up first. Its `URLError.timedOut` must still read as a timeout, not as "unreachable".
    @Test func transportTimeoutBeforeTheDeadlineIsTransient() async throws {
        let transport = StubTransport { _ in throw URLError(.timedOut) }
        let report = await (try await tester(transport)).testJevWithRealCall(ConfiguredProvider.jev())
        #expect(report.failure == .timeout)
        #expect(report.messagePtBR.contains(appText("Tente de novo em instantes", "Try again in a moment", chinese: "稍后重试")))
    }

    @Test func okResponseWithUnreadableBodyIsADecodingFailure() async throws {
        let transport = StubTransport { _ in HTTPResponse(statusCode: 200, body: Data("{}".utf8)) }
        let report = await (try await tester(transport)).testJevWithRealCall(ConfiguredProvider.jev())
        #expect(report.isSuccess == false)
        #expect(report.failure == .decoding)
        #expect(report.performedPaidCall)
    }

    // MARK: - Reason hygiene

    @Test func reasonIsCutScrubbedAndKeyFree() async throws {
        let long = String(repeating: "campo inválido ", count: 40)
        let body = "{\"detail\":\"\(long) \(Self.jevKey) sk-live-ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789\"}"
        let transport = StubTransport { _ in HTTPResponse(statusCode: 422, body: Data(body.utf8)) }
        let report = await (try await tester(transport)).testJevWithRealCall(ConfiguredProvider.jev())
        let reason = try #require(report.messagePtBR.split(maxSplits: 1, whereSeparator: { $0 == ":" || $0 == "：" }).last)
        #expect(reason.trimmingCharacters(in: .whitespaces).count <= ProviderConnectionTester.reasonLimit)
        assertNoKey(report)
        #expect(!report.messagePtBR.contains("sk-live"))

        // Key placed early in the reason is replaced, not merely cut off.
        let early = "{\"detail\":\"chave \(Self.jevKey) recusada\"}"
        let t2 = StubTransport { _ in HTTPResponse(statusCode: 400, body: Data(early.utf8)) }
        let report2 = await (try await tester(t2)).testJevWithRealCall(ConfiguredProvider.jev())
        assertNoKey(report2)
        #expect(report2.messagePtBR.contains("<redacted>"))
    }

    @Test func htmlOrEmptyBodiesGiveNoReason() async throws {
        for body in ["", "<html><body>Bad Request</body></html>"] {
            let transport = StubTransport { _ in HTTPResponse(statusCode: 422, body: Data(body.utf8)) }
            let report = await (try await tester(transport)).testJevWithRealCall(ConfiguredProvider.jev())
            #expect(report.messagePtBR == appText("O provedor recusou o pedido de teste (422).", "The provider rejected the test request (422).", chinese: "服务商拒绝了测试请求（422）。"))
        }
    }

    // MARK: - Per-provider status through the flow

    private func makeFlow(
        transport: any HTTPTransport, secrets: InMemorySecretStore, directory: URL
    ) -> OnboardingFlow {
        OnboardingFlow(
            permissions: JevPermissionsFake(),
            hardware: FakeHardwareProfile(hardwareInfo: HardwareInfo(
                chip: "Apple M4", architecture: "arm64", physicalMemoryBytes: 16 * 1_073_741_824,
                performanceCores: 4, efficiencyCores: 6, hasNeuralEngine: true, osName: "macOS",
                osVersion: OSVersion(major: 27, minor: 3, patch: 0)
            )),
            secretStore: secrets,
            configurationStore: ConfigurationStore(fileURL: directory.appendingPathComponent("providers.json")),
            transport: transport,
            stateStore: OnboardingStateStore(fileURL: directory.appendingPathComponent("onboarding.json"))
        )
    }

    @Test func statusIsPerProviderAndTracksTheLastRealTest() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("versailles-jevstatus-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let answers = LockedBox<Int>(422)
        let transport = StubTransport { _ in
            let status = answers.value
            return HTTPResponse(
                statusCode: status,
                body: Data((status == 200 ? Self.okBody : Self.fastAPI422).utf8)
            )
        }
        let secrets = InMemorySecretStore()
        try await secrets.setSecret(Secret(Self.jevKey), for: SecretRef(name: "provider.jev.apiKey"))
        let flow = makeFlow(transport: transport, secrets: secrets, directory: dir)

        var quebra = ConfiguredProvider.quebraGalho()
        quebra.baseURL = URL(string: "https://api.quebragalho.dev/v1")
        let config = ProvidersConfiguration(providers: [.jev(), quebra])
        let jevID = ProviderID(rawValue: "jev")
        let quebraID = quebra.id

        // Nothing tested yet: both are just "key saved".
        let initial = await flow.connectionStatuses(in: config)
        #expect(initial[jevID]?.state == .keySaved)
        #expect(initial[quebraID]?.state == .keySaved)
        #expect(initial[jevID]?.labelPtBR == appText("Chave salva", "Key saved", chinese: "已保存密钥"))

        // 422 → failed with a closed code; the other provider is untouched.
        _ = await flow.testProviderWithRealCall(providerID: jevID, in: config)
        let failed = await flow.connectionStatus(for: jevID)
        #expect(failed.state == .failed)
        #expect(failed.code == "request_rejected")
        #expect(failed.labelPtBR == appText("Falhou no último teste", "Failed the last test", chinese: "上次测试失败"))
        #expect(failed.detailPtBR == appText("O provedor recusou o pedido de teste.", "The provider rejected the test request.", chinese: "服务商拒绝了测试请求。"))
        let untouched = await flow.connectionStatus(for: quebraID)
        #expect(untouched.state == .keySaved)

        // Success → verified, and it survives a persist/restore round trip as closed codes only.
        answers.value = 200
        _ = await flow.testProviderWithRealCall(providerID: jevID, in: config)
        let verified = await flow.connectionStatus(for: jevID)
        #expect(verified.state == .verified)
        #expect(verified.code == "paid_call_ok")
        try await flow.persist()
        let raw = try String(contentsOf: dir.appendingPathComponent("onboarding.json"), encoding: .utf8)
        #expect(raw.contains("providerConnectionRecords"))
        #expect(!raw.contains(Self.jevKey))
        let decoded = try OnboardingStateStore.decode(Data(raw.utf8))
        #expect(decoded.providerConnectionRecords == [
            ProviderConnectionRecord(providerID: jevID, outcome: .passed, code: "paid_call_ok"),
        ])

        // Saving a new key invalidates the previous verdict for providers that use it.
        try await flow.saveProvidersConfiguration(config)
        let afterConfigSave = await flow.connectionStatus(for: jevID)
        #expect(afterConfigSave.state == .verified, "same settings keep the verdict")
        var changed = config
        changed.providers[0].model = "jev-1.15.0"
        try await flow.saveProvidersConfiguration(changed)
        let afterModelChange = await flow.connectionStatus(for: jevID)
        #expect(afterModelChange.state == .keySaved, "a different model is a different test")
    }

    @Test func staleOrForgedRecordsAreRejectedOnLoad() throws {
        let forged = """
        {"version":1,"currentStep":"welcome","providerConnectionRecords":[{"providerID":"jev","outcome":"passed","code":"free text with spaces"}]}
        """
        #expect(throws: (any Error).self) { try OnboardingStateStore.decode(Data(forged.utf8)) }
        let extraKey = """
        {"version":1,"currentStep":"welcome","providerConnectionRecords":[{"providerID":"jev","outcome":"passed","code":"paid_call_ok","note":"x"}]}
        """
        #expect(throws: (any Error).self) { try OnboardingStateStore.decode(Data(extraKey.utf8)) }
        let legacy = "{\"version\":1,\"currentStep\":\"welcome\"}"
        let state = try OnboardingStateStore.decode(Data(legacy.utf8))
        #expect(state.providerConnectionRecords.isEmpty, "old files without the field still load")
    }
}

/// Sends the request to a local server instead of the real host, keeping the path.
private struct LoopbackRedirect: HTTPTransport {
    let inner = URLSessionTransport()
    let port: Int
    init(_ server: LocalHTTPServer) { port = server.baseURL.port ?? 0 }

    private func redirected(_ request: HTTPRequest) -> HTTPRequest {
        var components = URLComponents(url: request.url, resolvingAgainstBaseURL: false)
        components?.scheme = "http"
        components?.host = "127.0.0.1"
        components?.port = port
        var copy = request
        if let url = components?.url { copy.url = url }
        return copy
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse { try await inner.send(redirected(request)) }
    func stream(_ request: HTTPRequest) -> AsyncThrowingStream<Data, Error> { inner.stream(redirected(request)) }
}

/// Tiny thread-safe mutable box for scripted stub handlers.
private final class LockedBox<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
