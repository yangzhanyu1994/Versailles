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

/// "Listar modelos" for every provider type and preset, against bodies shaped like
/// each provider's official documentation (OpenAI, Anthropic, Gemini, OpenRouter,
/// Ollama, LM Studio, QuebraGalho).
@Suite struct ModelListingTests {
    // MARK: - Helpers

    private func tester(
        for entry: ConfiguredProvider,
        key: String? = "test-key-1234567890",
        transport: any HTTPTransport
    ) async throws -> ProviderConnectionTester {
        let secrets = InMemorySecretStore()
        if let key, let ref = entry.secretRef {
            try await secrets.setSecret(Secret(key), for: ref)
        }
        return ProviderConnectionTester(secretStore: secrets, transport: transport)
    }

    private func json(_ text: String) -> HTTPResponse {
        HTTPResponse(statusCode: 200, body: Data(text.utf8))
    }

    private func loaded(_ result: ModelListResult, sourceLocation: SourceLocation = #_sourceLocation) -> [ProviderModelInfo] {
        guard case let .loaded(models) = result else {
            Issue.record("Expected loaded models, got \(result)", sourceLocation: sourceLocation)
            return []
        }
        return models
    }

    private func unavailable(_ result: ModelListResult, sourceLocation: SourceLocation = #_sourceLocation) -> ProviderConnectionReport? {
        guard case let .unavailable(report) = result else {
            Issue.record("Expected unavailable, got \(result)", sourceLocation: sourceLocation)
            return nil
        }
        return report
    }

    private func query(_ request: HTTPRequest) -> [String: String] {
        let items = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
    }

    // MARK: - Anthropic (GET /v1/models, x-api-key + anthropic-version, after_id pagination)

    @Test func anthropicFollowsAfterIDPaginationAndReadsNestedCapabilities() async throws {
        let page1 = """
        {"data":[
          {"type":"model","id":"claude-sonnet-5-5","display_name":"Claude Sonnet 5.5","created_at":"2026-06-01T00:00:00Z",
           "max_input_tokens":1000000,"max_tokens":64000,
           "capabilities":{"image_input":{"supported":true},"batch":{"supported":true},"citations":{"supported":false}}},
          {"type":"model","id":"claude-haiku-5-5","display_name":"Claude Haiku 5.5","created_at":"2026-05-01T00:00:00Z"}
        ],"has_more":true,"first_id":"claude-sonnet-5-5","last_id":"claude-haiku-5-5"}
        """
        let page2 = """
        {"data":[
          {"type":"model","id":"claude-opus-5-5","display_name":"Claude Opus 5.5","created_at":"2026-04-01T00:00:00Z"},
          {"type":"model","id":"claude-haiku-5-5","display_name":"Claude Haiku 5.5","created_at":"2026-05-01T00:00:00Z"}
        ],"has_more":false,"first_id":"claude-opus-5-5","last_id":"claude-haiku-5-5"}
        """
        let transport = StubTransport { [self] request in
            query(request)["after_id"] == nil ? json(page1) : json(page2)
        }
        let entry = ConfiguredProvider.anthropic()
        let result = try await tester(for: entry, transport: transport).listModels(for: entry)
        let models = loaded(result)
        // Sorted by id, duplicate `claude-haiku-5-5` dropped.
        #expect(models.map(\.id) == ["claude-haiku-5-5", "claude-opus-5-5", "claude-sonnet-5-5"])
        let sonnet = try #require(models.last)
        #expect(sonnet.displayName == "Claude Sonnet 5.5")
        #expect(sonnet.contextWindowTokens == 1_000_000)
        #expect(sonnet.supportsImageInput)
        #expect(sonnet.kind == nil)

        let requests = transport.recordedRequests()
        #expect(requests.count == 2)
        #expect(requests[0].url.path == "/v1/models")
        #expect(query(requests[0])["limit"] == "1000")
        #expect(query(requests[0])["after_id"] == nil)
        #expect(query(requests[1])["after_id"] == "claude-haiku-5-5")
        for request in requests {
            #expect(request.method == "GET")
            #expect(request.headers["x-api-key"] == "test-key-1234567890")
            #expect(request.headers["anthropic-version"] == AnthropicGenerator.defaultAPIVersion)
            #expect(request.headers["Authorization"] == nil)
        }
    }

    @Test func anthropicStopsWhenLastIDRepeatsOrHasMoreIsMissing() async throws {
        // Misbehaving server: always says has_more with the same cursor.
        let loop = """
        {"data":[{"type":"model","id":"claude-a"}],"has_more":true,"last_id":"claude-a"}
        """
        let transport = StubTransport { [self] _ in json(loop) }
        let entry = ConfiguredProvider.anthropic()
        let models = loaded(try await tester(for: entry, transport: transport).listModels(for: entry))
        #expect(models.map(\.id) == ["claude-a"])
        #expect(transport.recordedRequests().count == 2)
    }

    @Test func laterPageFailureKeepsWhatWasAlreadyLoaded() async throws {
        let page1 = """
        {"data":[{"type":"model","id":"claude-a"}],"has_more":true,"last_id":"claude-a"}
        """
        let transport = StubTransport { [self] request in
            query(request)["after_id"] == nil ? json(page1) : HTTPResponse(statusCode: 500)
        }
        let entry = ConfiguredProvider.anthropic()
        let models = loaded(try await tester(for: entry, transport: transport).listModels(for: entry))
        #expect(models.map(\.id) == ["claude-a"])
    }

    // MARK: - Gemini (GET /v1beta/models, models/ prefix, pageToken, supportedGenerationMethods)

    @Test func geminiPaginatesStripsPrefixAndKeepsOnlyTextGenerators() async throws {
        let page1 = """
        {"models":[
          {"name":"models/gemini-3.5-flash","version":"3.5","displayName":"Gemini 3.5 Flash","inputTokenLimit":1048576,
           "outputTokenLimit":65536,"supportedGenerationMethods":["generateContent","countTokens"]},
          {"name":"models/text-embedding-5","displayName":"Text Embedding 5","supportedGenerationMethods":["embedContent"]},
          {"name":"models/imagen-5.0-generate","displayName":"Imagen 5","supportedGenerationMethods":["predict"]}
        ],"nextPageToken":"PAGE2TOKEN"}
        """
        let page2 = """
        {"models":[
          {"name":"models/gemini-3.5-pro","displayName":"Gemini 3.5 Pro","inputTokenLimit":2097152,
           "supportedGenerationMethods":["generateContent"]},
          {"name":"models/gemini-3.5-flash","displayName":"Gemini 3.5 Flash","supportedGenerationMethods":["generateContent"]},
          {"name":"models/aqa","displayName":"AQA","supportedGenerationMethods":["generateAnswer"]}
        ]}
        """
        let transport = StubTransport { [self] request in
            query(request)["pageToken"] == nil ? json(page1) : json(page2)
        }
        let entry = ConfiguredProvider.gemini()
        let models = loaded(try await tester(for: entry, transport: transport).listModels(for: entry))
        #expect(models.map(\.id) == ["gemini-3.5-flash", "gemini-3.5-pro"])
        #expect(models.first?.displayName == "Gemini 3.5 Flash")
        #expect(models.first?.contextWindowTokens == 1_048_576)
        #expect(models.allSatisfy { !$0.id.hasPrefix("models/") })

        let requests = transport.recordedRequests()
        #expect(requests.count == 2)
        #expect(requests[0].url.path == "/v1beta/models")
        #expect(query(requests[0])["pageSize"] == "1000")
        #expect(query(requests[1])["pageToken"] == "PAGE2TOKEN")
        for request in requests {
            #expect(request.headers["x-goog-api-key"] == "test-key-1234567890")
            #expect(!request.url.absoluteString.contains("test-key"))
        }
    }

    @Test func geminiDropsModelsWithoutMethodsWhenTheListDeclaresThem() {
        // Real list: gemini-live-*/genie-* have no supportedGenerationMethods and are not text generators.
        let body = Data("""
        {"models":[{"name":"models/gemini-3.5-flash","supportedGenerationMethods":["generateContent"]},
                   {"name":"models/gemini-live-1"},{"name":"models/genie-4"},
                   {"name":"models/embed","supportedGenerationMethods":["embedContent"]},
                   {"name":"models/gemini-3.5-live","supportedGenerationMethods":["bidiGenerateContent","countTokens"]}]}
        """.utf8)
        let page = ProviderConnectionTester.parseModelPage(from: body, type: .gemini)
        #expect(page?.models.map(\.id) == ["gemini-3.5-flash"])
        #expect(page?.nextCursor == nil)
    }

    @Test func geminiShapedProxyThatNeverDeclaresMethodsIsNotFiltered() {
        let body = Data("{\"models\":[{\"name\":\"models/gemini-proxy-a\"},{\"name\":\"models/gemini-proxy-b\"}]}".utf8)
        let page = ProviderConnectionTester.parseModelPage(from: body, type: .gemini)
        #expect(page?.models.map(\.id) == ["gemini-proxy-a", "gemini-proxy-b"])
    }

    @Test func geminiListKeepsOnlyGeminiGenerateContentModels() {
        let body = Data("""
        {"models":[
          {"name":"models/gemini-3.5-flash","supportedGenerationMethods":["generateContent"]},
          {"name":"models/gemma-3-27b","supportedGenerationMethods":["generateContent"]},
          {"name":"models/learnlm-2.0","supportedGenerationMethods":["generateContent"]},
          {"name":"models/gemini-embedding-001","supportedGenerationMethods":["embedContent"]},
          {"name":"models/imagen-5.0-generate","supportedGenerationMethods":["predict"]},
          {"name":"models/veo-3.0","supportedGenerationMethods":["predict"]},
          {"name":"models/aqa","supportedGenerationMethods":["generateAnswer"]},
          {"id":"openai/gpt-6","supportedGenerationMethods":["generateContent"]}
        ]}
        """.utf8)
        let page = ProviderConnectionTester.parseModelPage(from: body, type: .gemini)
        #expect(page?.models.map(\.id) == ["gemini-3.5-flash"])
    }

    @Test func geminiDecisionPresetHasNoAutomaticList() async throws {
        let transport = StubTransport { _ in HTTPResponse(statusCode: 200) }
        let entry = ConfiguredProvider.geminiDecision()
        let report = unavailable(try await tester(for: entry, transport: transport).listModels(for: entry))
        #expect(report?.messagePtBR.isEmpty == false)
        #expect(transport.recordedRequests().isEmpty)
    }

    // MARK: - OpenAI and OpenAI-compatible (GET /v1/models, Bearer, no pagination)

    @Test func openAIListsWithBearerAndDocumentedShape() async throws {
        let body = """
        {"object":"list","data":[
          {"id":"gpt-6","object":"model","created":1790000000,"owned_by":"system"},
          {"id":"gpt-4o-mini-transcribe","object":"model","created":1740000000,"owned_by":"system"},
          {"id":"gpt-6","object":"model","created":1790000000,"owned_by":"system"}
        ]}
        """
        let transport = StubTransport { [self] _ in json(body) }
        let entry = ConfiguredProvider.openAI()
        let models = loaded(try await tester(for: entry, transport: transport).listModels(for: entry))
        #expect(models.map(\.id) == ["gpt-4o-mini-transcribe", "gpt-6"])
        let request = try #require(transport.recordedRequests().first)
        #expect(request.url.absoluteString == "https://api.openai.com/v1/models")
        #expect(request.headers["Authorization"] == "Bearer test-key-1234567890")
        #expect(transport.recordedRequests().count == 1)
    }

    @Test func openAISpeechPresetsListThroughV1Models() async throws {
        let body = """
        {"object":"list","data":[{"id":"whisper-1","object":"model","owned_by":"openai-internal"},{"id":"tts-1","object":"model"}]}
        """
        for entry in [ConfiguredProvider.openAISpeechToText(), ConfiguredProvider.openAITextToSpeech()] {
            let transport = StubTransport { [self] _ in json(body) }
            let models = loaded(try await tester(for: entry, transport: transport).listModels(for: entry))
            #expect(models.map(\.id) == ["tts-1", "whisper-1"], "preset \(entry.id.rawValue)")
            #expect(transport.recordedRequests().first?.url.absoluteString == "https://api.openai.com/v1/models")
        }
    }

    @Test func openRouterListsWithoutAKey() async throws {
        let body = """
        {"data":[{"id":"openai/gpt-6","name":"OpenAI: GPT-6","context_length":400000,
          "architecture":{"modality":"text+image->text","input_modalities":["text","image"],"output_modalities":["text"]},
          "supported_parameters":["max_tokens","tools","tool_choice"]}],"total_count":1}
        """
        let transport = StubTransport { [self] _ in json(body) }
        let entry = ConfiguredProvider.openRouter()
        // No key stored: the catalog is public.
        let models = loaded(try await tester(for: entry, key: nil, transport: transport).listModels(for: entry))
        let model = try #require(models.first)
        #expect(model.id == "openai/gpt-6")
        #expect(model.displayName == "OpenAI: GPT-6")
        #expect(model.contextWindowTokens == 400_000)
        #expect(model.supportsImageInput)
        #expect(model.supportsTools)
        let request = try #require(transport.recordedRequests().first)
        #expect(request.url.absoluteString == "https://openrouter.ai/api/v1/models")
        #expect(request.headers["Authorization"] == nil)
    }

    @Test func otherPresetsStillRequireAKey() async throws {
        let transport = StubTransport { _ in HTTPResponse(statusCode: 200) }
        let entry = ConfiguredProvider.openAI()
        let report = unavailable(try await tester(for: entry, key: nil, transport: transport).listModels(for: entry))
        #expect(report?.failure == .missingSecret)
        #expect(transport.recordedRequests().isEmpty)
    }

    @Test func openRouterSizedBodyOf500ModelsOverARealSocket() async throws {
        var rows: [String] = []
        for index in 0..<500 {
            // Shuffled-looking ids, every 50th repeated, to exercise sort and dedupe at scale.
            let slot = (index * 37) % 500
            let id = "vendor-\(slot % 25)/model-\(String(format: "%03d", slot))"
            rows.append("""
            {"id":"\(id)","canonical_slug":"\(id)-20261201","name":"Vendor: Model \(slot)","created":1790000000,
             "description":"\(String(repeating: "x", count: 300))","context_length":\(8192 * (1 + slot % 8)),
             "architecture":{"modality":"text->text","input_modalities":["text"],"output_modalities":["text"]},
             "pricing":{"prompt":"0.000001","completion":"0.000002"},
             "supported_parameters":["max_tokens","temperature","tools"]}
            """)
        }
        rows.append(rows[0])
        let body = "{\"data\":[\(rows.joined(separator: ","))],\"total_count\":500}"
        #expect(body.utf8.count > 250_000)
        let server = try LocalHTTPServer { _ in LocalHTTPServer.StubResponse(status: 200, body: body) }
        defer { server.stop() }
        let entry = ConfiguredProvider.openAICompatible(
            id: ProviderID(rawValue: "openrouter-sized"), displayName: "OpenRouter-like", baseURL: server.baseURL,
            model: "vendor-0/model-000", secretRef: nil, priority: 1
        )
        let models = loaded(try await tester(for: entry, key: nil, transport: URLSessionTransport()).listModels(for: entry))
        #expect(models.count == 500)
        let ids: [String] = models.map { $0.id }
        #expect(ids == ids.sorted { $0.lowercased() < $1.lowercased() })
        #expect(Set(ids).count == 500)
        #expect(models.allSatisfy { $0.supportsTools })
    }

    // MARK: - Ollama and LM Studio (local, no key)

    @Test func ollamaListsThroughOpenAICompatibleRoute() async throws {
        let server = try LocalHTTPServer { path in
            path == "/v1/models"
                ? LocalHTTPServer.StubResponse(status: 200, body: """
                {"object":"list","data":[{"id":"llama4:latest","object":"model","created":1790000000,"owned_by":"library"},
                 {"id":"qwen3:8b","object":"model","owned_by":"library"}]}
                """)
                : LocalHTTPServer.StubResponse(status: 404, body: "not found")
        }
        defer { server.stop() }
        let entry = ConfiguredProvider.ollama(baseURL: server.baseURL)
        let models = loaded(try await tester(for: entry, key: nil, transport: URLSessionTransport()).listModels(for: entry))
        #expect(models.map(\.id) == ["llama4:latest", "qwen3:8b"])
    }

    @Test func ollamaFallsBackToNativeTagsWhenV1ModelsIsMissing() async throws {
        let tags = """
        {"models":[
          {"name":"qwen3:8b","model":"qwen3:8b","modified_at":"2026-12-01T10:00:00Z","size":5200000000,"digest":"abc",
           "details":{"format":"gguf","family":"qwen3","parameter_size":"8B","quantization_level":"Q4_K_M"}},
          {"name":"llama4:latest","model":"llama4:latest","size":4700000000}
        ]}
        """
        let server = try LocalHTTPServer { path in
            path == "/api/tags"
                ? LocalHTTPServer.StubResponse(status: 200, body: tags)
                : LocalHTTPServer.StubResponse(status: 404, body: "404 page not found")
        }
        defer { server.stop() }
        let entry = ConfiguredProvider.ollama(baseURL: server.baseURL)
        let models = loaded(try await tester(for: entry, key: nil, transport: URLSessionTransport()).listModels(for: entry))
        #expect(models.map(\.id) == ["llama4:latest", "qwen3:8b"])
        #expect(models.allSatisfy { $0.displayName == nil })
    }

    @Test func lmStudioListsOpenAIStyleLocally() async throws {
        let server = try LocalHTTPServer { _ in
            LocalHTTPServer.StubResponse(status: 200, body: """
            {"data":[{"id":"qwen3-8b-instruct","object":"model","owned_by":"organization_owner"},
                     {"id":"text-embedding-nomic-embed-text-v1.5","object":"model","owned_by":"organization_owner"}],
             "object":"list"}
            """)
        }
        defer { server.stop() }
        let entry = ConfiguredProvider.lmStudio(baseURL: server.baseURL)
        let models = loaded(try await tester(for: entry, key: nil, transport: URLSessionTransport()).listModels(for: entry))
        #expect(models.map(\.id) == ["qwen3-8b-instruct", "text-embedding-nomic-embed-text-v1.5"])
    }

    // MARK: - QuebraGalho (OpenAI and Anthropic formats)

    @Test func quebraGalhoOpenAIFormatUsesBearerAndLeavesMediaKindsOut() async throws {
        let body = """
        {"object":"list","data":[
          {"id":"muse-ember-1.1","object":"model","owned_by":"muse","context_length":1048576,"vision":true,"tools":true,"type":"text"},
          {"id":"qg-image-1","object":"model","type":"image","supported_endpoints":["/v1/images/generations"]},
          {"id":"claude-opus-5.5","object":"model","context_length":null,"vision":null}
        ]}
        """
        let transport = StubTransport { [self] _ in json(body) }
        let entry = ConfiguredProvider.quebraGalho()
        let models = loaded(try await tester(for: entry, transport: transport).listModels(for: entry))
        #expect(models.map(\.id) == ["claude-opus-5.5", "muse-ember-1.1"])
        #expect(models.last?.contextWindowTokens == 1_048_576)
        let request = try #require(transport.recordedRequests().first)
        #expect(request.url.absoluteString == "https://api.quebragalho.dev/v1/models")
        #expect(request.headers["Authorization"] == "Bearer test-key-1234567890")
    }

    @Test func quebraGalhoAnthropicFormatSendsXAPIKeyAndToleratesMissingPaginationFields() async throws {
        // The QuebraGalho catalog answers the same OpenAI-shaped body without has_more/last_id.
        let body = """
        {"object":"list","data":[{"id":"claude-sonnet-5.5","object":"model","context_length":1000000},{"id":"glm-5.4"}]}
        """
        let transport = StubTransport { [self] _ in json(body) }
        let entry = ConfiguredProvider.quebraGalhoAnthropic()
        let models = loaded(try await tester(for: entry, transport: transport).listModels(for: entry))
        #expect(models.map(\.id) == ["claude-sonnet-5.5", "glm-5.4"])
        #expect(transport.recordedRequests().count == 1)
        let request = try #require(transport.recordedRequests().first)
        #expect(request.url.path == "/v1/models")
        #expect(request.headers["x-api-key"] == "test-key-1234567890")
        #expect(request.headers["anthropic-version"] != nil)
    }

    // MARK: - No silent results

    @Test func emptyListBecomesAnUnavailableMessage() async throws {
        for body in ["{\"data\":[]}", "{\"models\":[]}", "{\"data\":[{\"id\":\"  \"}]}"] {
            let transport = StubTransport { [self] _ in json(body) }
            let entry = ConfiguredProvider.quebraGalho()
            let report = unavailable(try await tester(for: entry, transport: transport).listModels(for: entry))
            #expect(report?.failure == .decoding, "body: \(body)")
            #expect(report?.messagePtBR.contains(appText("nenhum modelo", "no models")) == true, "body: \(body)")
        }
    }

    @Test func geminiListWithOnlyNonTextModelsIsReportedNotEmptyLoaded() async throws {
        let body = """
        {"models":[{"name":"models/text-embedding-5","supportedGenerationMethods":["embedContent"]}]}
        """
        let transport = StubTransport { [self] _ in json(body) }
        let entry = ConfiguredProvider.gemini()
        let report = unavailable(try await tester(for: entry, transport: transport).listModels(for: entry))
        #expect(report?.messagePtBR.contains(appText("nenhum modelo", "no models")) == true)
    }

    @Test func htmlBodyAndErrorBodyGetDistinctMessages() async throws {
        let entry = ConfiguredProvider.quebraGalho()
        let html = StubTransport { _ in HTTPResponse(statusCode: 200, body: Data("<html><body>Welcome</body></html>".utf8)) }
        let htmlReport = unavailable(try await tester(for: entry, transport: html).listModels(for: entry))
        #expect(htmlReport?.failure == .decoding)
        #expect(htmlReport?.messagePtBR.contains(appText("página ou texto", "page or text")) == true)

        let errorBody = StubTransport { _ in HTTPResponse(statusCode: 200, body: Data("{\"error\":{\"message\":\"x\"}}".utf8)) }
        let errorReport = unavailable(try await tester(for: entry, transport: errorBody).listModels(for: entry))
        #expect(errorReport?.messagePtBR.contains("erro") == true)
    }

    @Test func httpFailuresAllBecomeUnavailableWithPortugueseMessages() async throws {
        let cases: [(Int, ProviderConnectionFailure)] = [
            (401, .rejectedKey), (403, .rejectedKey), (402, .insufficientBalance),
            (404, .endpointNotFound), (429, .rateLimited), (500, .serverError), (422, .requestRejected),
        ]
        for (status, failure) in cases {
            let transport = StubTransport { _ in
                HTTPResponse(statusCode: status, body: Data("{\"error\":{\"code\":\"invalid_api_key\"}}".utf8))
            }
            let entry = ConfiguredProvider.quebraGalho()
            let report = unavailable(try await tester(for: entry, transport: transport).listModels(for: entry))
            #expect(report?.failure == failure, "status \(status)")
            #expect(report?.messagePtBR.isEmpty == false, "status \(status)")
            #expect(report?.messagePtBR.contains("test-key") == false, "status \(status)")
        }
    }

    @Test func unreachableHostBecomesUnavailable() async throws {
        let transport = StubTransport { _ in throw URLError(.cannotConnectToHost) }
        let entry = ConfiguredProvider.quebraGalho()
        let report = unavailable(try await tester(for: entry, transport: transport).listModels(for: entry))
        #expect(report?.failure == .unreachable)
        #expect(report?.messagePtBR.isEmpty == false)
    }

    @Test func normalizedSortsCaseInsensitivelyAndKeepsFirstDuplicate() {
        let models = [
            ProviderModelInfo(id: "b-model", displayName: "first"),
            ProviderModelInfo(id: "A-model"),
            ProviderModelInfo(id: "b-model", displayName: "second"),
            ProviderModelInfo(id: "a-model"),
        ]
        let result = ProviderConnectionTester.normalized(models)
        #expect(result.map(\.id) == ["A-model", "a-model", "b-model"])
        #expect(result.last?.displayName == "first")
    }
}
