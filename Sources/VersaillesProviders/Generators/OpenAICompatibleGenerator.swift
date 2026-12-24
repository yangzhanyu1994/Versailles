import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import VersaillesCore

public enum DeepSeekModels {
    public static let flash = "deepseek-flash"
    public static let pro = "deepseek-v4-pro"

    public static func supportsImages(_ model: String) -> Bool {
        [flash, "deepseek-v4-flash", "deepseek-v4-flash-vision-exp"].contains(model)
    }
}

/// Portable streaming generator for OpenAI-compatible Chat Completions APIs.
///
/// Covers OpenAI, OpenRouter, Ollama, LM Studio, and any compatible endpoint by swapping
/// `baseURL`, `model`, and optional `apiKey` (BYOK).
public struct OpenAICompatibleGenerator: GeneratorProvider, Sendable {
    /// Configuration for an OpenAI-compatible generator endpoint.
    public struct Configuration: Sendable {
        public var id: ProviderID
        public var displayName: String
        public var baseURL: URL
        public var model: String
        public var apiKey: Secret?
        public var extraHeaders: [String: String]
        public var includeStreamUsage: Bool
        public var timeout: Duration?
        public var capabilities: Set<Capability>
        /// Reasoning effort sent when a request sets none (`reasoning_effort`). Nil sends nothing.
        ///
        /// The lowest the API takes: `none` (QuebraGalho's `gpt-6-luna`: 1.3 s to the first word, against 2.6 to
        /// 3.5 s with `minimal` or the default), falling back to `low`, then to no field (see `effortLadder`).
        ///
        /// A reasoning model that thinks at length before its first word makes every planner round slow
        /// (`muse-ember-1.1` took 6.8 s to its first word by default, 1.9 s with `low`). An
        /// endpoint that refuses the field answers 400 before any text; the request is then sent once
        /// more without it, so a provider default can never break a model that does not take it.
        public var reasoningEffort: String?

        public init(
            id: ProviderID = ProviderID(rawValue: "openai-compatible"),
            displayName: String = "OpenAI Compatible",
            baseURL: URL,
            model: String,
            apiKey: Secret? = nil,
            extraHeaders: [String: String] = [:],
            includeStreamUsage: Bool = true,
            timeout: Duration? = nil,
            capabilities: Set<Capability> = [.textInput, .imageInput, .textGeneration, .streamingOutput],
            reasoningEffort: String? = nil
        ) {
            self.id = id
            self.displayName = displayName
            self.baseURL = baseURL
            self.model = model
            self.apiKey = apiKey
            self.extraHeaders = extraHeaders
            self.includeStreamUsage = includeStreamUsage
            self.timeout = timeout
            self.capabilities = capabilities
            self.reasoningEffort = reasoningEffort
        }

        // Invariant: static compile-time URL literals for built-in presets.
        public static let defaultOpenAIBaseURL = URL(string: "https://api.openai.com/v1")!
        public static let defaultOpenRouterBaseURL = URL(string: "https://openrouter.ai/api/v1")!
        public static let defaultOllamaBaseURL = URL(string: "http://localhost:11434/v1")!
        public static let defaultLMStudioBaseURL = URL(string: "http://localhost:1234/v1")!

        /// Preset for OpenAI (`https://api.openai.com/v1`).
        public static func openAI(
            model: String,
            apiKey: Secret,
            baseURL: URL = defaultOpenAIBaseURL,
            timeout: Duration? = nil
        ) -> Configuration {
            Configuration(
                id: ProviderID(rawValue: "openai"),
                displayName: "OpenAI",
                baseURL: baseURL,
                model: model,
                apiKey: apiKey,
                timeout: timeout
            )
        }

        /// Preset for OpenRouter (`https://openrouter.ai/api/v1`).
        public static func openRouter(
            model: String,
            apiKey: Secret,
            baseURL: URL = defaultOpenRouterBaseURL,
            appURL: String? = nil,
            appTitle: String? = nil,
            timeout: Duration? = nil
        ) -> Configuration {
            var headers: [String: String] = [:]
            if let appURL, !appURL.isEmpty { headers["HTTP-Referer"] = appURL }
            if let appTitle, !appTitle.isEmpty { headers["X-Title"] = appTitle }
            return Configuration(
                id: ProviderID(rawValue: "openrouter"),
                displayName: "OpenRouter",
                baseURL: baseURL,
                model: model,
                apiKey: apiKey,
                extraHeaders: headers,
                timeout: timeout
            )
        }

        /// Preset for a local Ollama server (`http://localhost:11434/v1`).
        public static func ollama(
            model: String,
            baseURL: URL = defaultOllamaBaseURL,
            apiKey: Secret? = nil,
            timeout: Duration? = nil
        ) -> Configuration {
            Configuration(
                id: ProviderID(rawValue: "ollama"),
                displayName: "Ollama",
                baseURL: baseURL,
                model: model,
                apiKey: apiKey,
                timeout: timeout
            )
        }

        /// Preset for a local LM Studio server (`http://localhost:1234/v1`).
        public static func lmStudio(
            model: String,
            baseURL: URL = defaultLMStudioBaseURL,
            apiKey: Secret? = nil,
            timeout: Duration? = nil
        ) -> Configuration {
            Configuration(
                id: ProviderID(rawValue: "lmstudio"),
                displayName: "LM Studio",
                baseURL: baseURL,
                model: model,
                apiKey: apiKey,
                timeout: timeout
            )
        }
    }

    public var id: ProviderID { configuration.id }
    public let kind = ProviderKind.generator
    public var displayName: String { configuration.displayName }
    public var capabilities: Set<Capability> { configuration.capabilities }

    public let configuration: Configuration
    private let transport: any HTTPTransport
    private let effortMemory = GeneratorSupport.EffortMemory()

    public init(configuration: Configuration, transport: any HTTPTransport = URLSessionTransport()) {
        self.configuration = configuration
        self.transport = transport
    }

    public func warmUp() async {
        guard let host = configuration.baseURL.host, !host.isEmpty else { return }
        await transport.warmUp(host: host, port: configuration.baseURL.port ?? 443)
    }

    public func generate(_ request: GenerationRequest) -> AsyncThrowingStream<GenerationEvent, Error> {
        let richRequest = RichGenerationRequest(base: request)
        let transport = transport
        return withEffortFallback(request: richRequest) { config in
            GeneratorSupport.runStream(
                providerName: "OpenAI-compatible",
                apiKey: config.apiKey,
                requiredTerminator: "[DONE]",
                buildRequest: { try Self.makeHTTPRequest(for: richRequest, configuration: config) },
                transport: transport,
                initialModel: request.modelOverride ?? config.model,
                reasoningEffort: request.reasoningEffort ?? config.reasoningEffort,
                processEvent: { sseEvent, state in
                    try Self.processSSEEvent(sseEvent, state: &state, includeToolCalls: false)
                        .mapToGenerationEvents()
                },
                finalize: { state in
                    [.finished(state.makeUsage())]
                }
            )
        }
    }

    /// Streams text, tool-call deltas, completed tool calls, and usage accounting.
    public func generateRich(_ request: RichGenerationRequest) -> AsyncThrowingStream<RichGenerationEvent, Error> {
        let transport = transport
        return withEffortFallback(request: request) { config in
            GeneratorSupport.runStream(
                providerName: "OpenAI-compatible",
                apiKey: config.apiKey,
                requiredTerminator: "[DONE]",
                buildRequest: { try Self.makeHTTPRequest(for: request, configuration: config) },
                transport: transport,
                initialModel: request.base.modelOverride ?? config.model,
                reasoningEffort: request.base.reasoningEffort ?? config.reasoningEffort,
                processEvent: { sseEvent, state in
                    try Self.processSSEEvent(sseEvent, state: &state, includeToolCalls: true)
                },
                finalize: { state in
                    var events = state.toolCalls.finalizeAll().map { RichGenerationEvent.toolCallCompleted($0) }
                    events.append(.finished(state.makeUsage()))
                    return events
                }
            )
        }
    }

    /// The efforts to try, lowest first, when a request sets none: the configured default, then `low` (every
    /// reasoning model takes it) when that default was `none` or `minimal` (which depend on the model), then nothing.
    static func effortLadder(for request: RichGenerationRequest, configuration: Configuration) -> [String?] {
        if let own = request.base.reasoningEffort, !own.isEmpty { return [own] }
        guard let effort = configuration.reasoningEffort, !effort.isEmpty else { return [nil] }
        if configuration.baseURL.host == "api.deepseek.com" { return [effort] }
        var ladder: [String?] = [effort]
        if effort != "low" { ladder.append("low") }
        ladder.append(nil)
        return ladder
    }

    /// Runs `stream` with the configured default reasoning effort; when the endpoint refuses the request
    /// (HTTP 400) before sending anything, runs it again with the next effort of the ladder, ending with none.
    ///
    /// Only the provider default is dropped: an effort the request itself asked for is never removed, and
    /// without a default this is `stream(configuration)` unchanged. A refusal is remembered per model.
    func withEffortFallback<Event: Sendable>(
        request: RichGenerationRequest,
        stream: @escaping @Sendable (Configuration) -> AsyncThrowingStream<Event, Error>
    ) -> AsyncThrowingStream<Event, Error> {
        let configuration = configuration
        return GeneratorSupport.withEffortFallback(
            ladder: Self.effortLadder(for: request, configuration: configuration),
            model: request.base.modelOverride ?? configuration.model,
            memory: effortMemory
        ) { effort in
            var attempt = configuration
            if request.base.reasoningEffort == nil { attempt.reasoningEffort = effort }
            return stream(attempt)
        }
    }

    /// Builds the portable `HTTPRequest` for Chat Completions streaming.
    static func makeHTTPRequest(
        for request: RichGenerationRequest,
        configuration: Configuration
    ) throws -> HTTPRequest {
        let base = request.base
        let model = base.modelOverride ?? configuration.model
        guard !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw VersaillesError.invalidInput("OpenAI-compatible generator model cannot be empty")
        }

        let endpoint = try GeneratorSupport.makeURL(
            baseURL: configuration.baseURL,
            suffix: ["chat", "completions"]
        )

        var headers = configuration.extraHeaders
        headers["Content-Type"] = "application/json"
        headers["Accept"] = "text/event-stream"
        headers.merge(OpenCodeSession.headers(for: configuration.baseURL)) { _, new in new }
        if let apiKey = configuration.apiKey {
            let revealed = apiKey.reveal()
            if !revealed.isEmpty {
                headers["Authorization"] = "Bearer \(revealed)"
            }
        }

        if configuration.baseURL.host?.lowercased() == "api.deepseek.com",
           !DeepSeekModels.supportsImages(model),
           base.messages.contains(where: { message in
               message.content.contains { part in
                   if case .image = part { return true }
                   return false
               }
           }) {
            throw VersaillesError.invalidInput("DeepSeek image input requires Flash")
        }
        let encodedMessages = base.messages.map(encodeMessage)
        var payload: [String: Any] = [
            "model": model,
            "messages": encodedMessages,
            "stream": true,
        ]
        if configuration.includeStreamUsage {
            payload["stream_options"] = ["include_usage": true]
        }
        if let maxOutputTokens = base.maxOutputTokens {
            payload["max_tokens"] = maxOutputTokens
        }
        if let temperature = base.temperature {
            payload["temperature"] = temperature
        }
        if let reasoningEffort = base.reasoningEffort ?? configuration.reasoningEffort, !reasoningEffort.isEmpty {
            if configuration.baseURL.host == "api.deepseek.com" {
                payload["thinking"] = ["type": reasoningEffort == "none" ? "disabled" : "enabled"]
                if reasoningEffort != "none" { payload["reasoning_effort"] = reasoningEffort }
            } else {
                payload["reasoning_effort"] = reasoningEffort
            }
        }
        if !base.stopSequences.isEmpty {
            payload["stop"] = base.stopSequences
        }
        if !request.tools.isEmpty {
            payload["tools"] = try request.tools.map { tool -> [String: Any] in
                let schema = try GeneratorSupport.parseJSONObject(
                    from: tool.parametersJSON,
                    field: "tool '\(tool.name)' parametersJSON"
                )
                return [
                    "type": "function",
                    "function": [
                        "name": tool.name,
                        "description": tool.description,
                        "parameters": schema,
                    ],
                ]
            }
            if let toolChoice = request.toolChoice {
                payload["tool_choice"] = encodeToolChoice(toolChoice)
            }
        }

        let body = try GeneratorSupport.encodeJSON(payload)
        return HTTPRequest(
            url: endpoint,
            method: "POST",
            headers: headers,
            body: body,
            timeout: configuration.timeout
        )
    }

    private static func encodeMessage(_ message: ChatMessage) -> [String: Any] {
        let hasImages = message.content.contains { part in
            if case .image = part { return true }
            return false
        }

        if !hasImages {
            let text = message.content.compactMap { part -> String? in
                if case let .text(value) = part { return value }
                return nil
            }.joined()
            return [
                "role": message.role.rawValue,
                "content": text,
            ]
        }

        let parts: [[String: Any]] = message.content.map { part in
            switch part {
            case let .text(text):
                return ["type": "text", "text": text]
            case let .image(image):
                return [
                    "type": "image_url",
                    "image_url": ["url": GeneratorSupport.dataURL(for: image)],
                ]
            }
        }
        return [
            "role": message.role.rawValue,
            "content": parts,
        ]
    }

    private static func encodeToolChoice(_ choice: ToolChoice) -> Any {
        switch choice {
        case .auto: return "auto"
        case .none: return "none"
        case .required: return "required"
        case let .named(name):
            return [
                "type": "function",
                "function": ["name": name],
            ]
        }
    }

    private static func processSSEEvent(
        _ sseEvent: SSEEvent,
        state: inout GeneratorSupport.StreamState,
        includeToolCalls: Bool
    ) throws -> GeneratorSupport.StreamStep<RichGenerationEvent> {
        let trimmed = sseEvent.data.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return .init()
        }

        if sseEvent.event == "error" {
            throw parseError(from: trimmed, apiKey: state.apiKey)
        }

        if trimmed == "[DONE]" {
            var events: [RichGenerationEvent] = []
            if includeToolCalls {
                events.append(contentsOf: state.toolCalls.finalizeAll().map { .toolCallCompleted($0) })
            }
            events.append(.finished(state.makeUsage()))
            return .init(events: events, isDone: true)
        }

        let json = try GeneratorSupport.parseSSEJSON(
            trimmed,
            provider: "OpenAI-compatible",
            apiKey: state.apiKey
        )

        if let errorObject = json["error"] as? [String: Any] {
            throw mapErrorObject(errorObject, raw: trimmed, apiKey: state.apiKey)
        }
        if let errorMessage = json["error"] as? String {
            throw GeneratorSupport.mapErrorPayload(
                status: nil,
                message: errorMessage,
                fallbackProvider: "OpenAI-compatible stream error",
                apiKey: state.apiKey
            )
        }

        if let model = json["model"] as? String, !model.isEmpty {
            state.model = model
        }

        if let usage = json["usage"] as? [String: Any] {
            if let promptTokens = GeneratorSupport.intValue(usage["prompt_tokens"]) {
                state.inputTokens = promptTokens
            }
            if let completionTokens = GeneratorSupport.intValue(usage["completion_tokens"]) {
                state.outputTokens = completionTokens
            }
            // OpenAI and gateways that pass it on: `prompt_tokens_details.cached_tokens` (prompt caching guide,
            // developers.openai.com/api/docs/guides/prompt-caching). Absent means the answer did not say.
            if let details = usage["prompt_tokens_details"] as? [String: Any],
               let cached = GeneratorSupport.intValue(details["cached_tokens"]) {
                state.cachedInputTokens = cached
            }
        }

        var events: [RichGenerationEvent] = []

        if let choices = json["choices"] as? [[String: Any]] {
            for choice in choices {
                if let delta = choice["delta"] as? [String: Any] {
                    if let content = delta["content"] as? String, !content.isEmpty {
                        state.recordFirstTokenIfNeeded()
                        events.append(.textDelta(content))
                    }

                    if let toolCalls = delta["tool_calls"] as? [[String: Any]] {
                        for toolCall in toolCalls {
                            let index = GeneratorSupport.intValue(toolCall["index"]) ?? 0
                            let id = toolCall["id"] as? String
                            let function = toolCall["function"] as? [String: Any]
                            let name = function?["name"] as? String
                            let argumentsDelta = (function?["arguments"] as? String) ?? ""

                            let toolDelta = ToolCallDelta(
                                index: index,
                                id: id,
                                name: name,
                                argumentsDelta: argumentsDelta
                            )
                            state.toolCalls.append(toolDelta)

                            if includeToolCalls {
                                state.recordFirstTokenIfNeeded()
                                events.append(.toolCallDelta(toolDelta))
                            }
                        }
                    }
                }

                if includeToolCalls,
                   let finishReason = choice["finish_reason"] as? String,
                   finishReason == "tool_calls" || finishReason == "stop" {
                    events.append(contentsOf: state.toolCalls.finalizeAll().map { .toolCallCompleted($0) })
                }
            }
        }

        return .init(events: events, isDone: false)
    }

    private static func parseError(from data: String, apiKey: Secret?) -> VersaillesError {
        if let jsonData = data.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] {
            if let errorObject = object["error"] as? [String: Any] {
                return mapErrorObject(errorObject, raw: data, apiKey: apiKey)
            }
            return mapErrorObject(object, raw: data, apiKey: apiKey)
        }
        return GeneratorSupport.mapErrorPayload(
            status: nil,
            message: data,
            fallbackProvider: "OpenAI-compatible stream error",
            apiKey: apiKey
        )
    }

    private static func mapErrorObject(
        _ errorObject: [String: Any],
        raw: String,
        apiKey: Secret?
    ) -> VersaillesError {
        let status = GeneratorSupport.httpStatusValue(errorObject["status"])
            ?? GeneratorSupport.httpStatusValue(errorObject["code"])

        let message = (errorObject["message"] as? String) ?? raw
        return GeneratorSupport.mapErrorPayload(
            status: status,
            message: message,
            fallbackProvider: "OpenAI-compatible stream error",
            apiKey: apiKey
        )
    }
}

private extension GeneratorSupport.StreamStep where Event == RichGenerationEvent {
    func mapToGenerationEvents() -> GeneratorSupport.StreamStep<GenerationEvent> {
        let mapped = events.compactMap { event -> GenerationEvent? in
            switch event {
            case let .textDelta(text):
                return .textDelta(text)
            case let .finished(usage):
                return .finished(usage)
            case .toolCallDelta, .toolCallCompleted:
                return nil
            }
        }
        return .init(events: mapped, isDone: isDone)
    }
}
