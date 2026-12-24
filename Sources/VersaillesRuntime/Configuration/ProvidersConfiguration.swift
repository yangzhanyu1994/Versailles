import Foundation
import VersaillesCore
import VersaillesProviders

/// Supported provider connector types persisted in `providers.json`.
public enum ConfiguredProviderType: String, CaseIterable, Hashable, Codable, Sendable {
    case jev
    case geminiDecision
    case openAICompatible
    case gemini
    case anthropic
    case openAISpeech
    case doubaoASR
    case doubaoTTS
    case apple
    /// The person's own ChatGPT plan, through "Sign in with ChatGPT".
    case chatGPTSubscription
    /// The person's own Claude plan, through the Claude Code they installed (opt-in, after a risk notice).
    case claudeCodeSubscription

    /// Default provider kind when capabilities alone do not disambiguate it.
    public var defaultKind: ProviderKind {
        switch self {
        case .jev, .geminiDecision:
            return .decision
        case .openAICompatible, .gemini, .anthropic, .chatGPTSubscription, .claudeCodeSubscription:
            return .generator
        case .doubaoTTS: return .textToSpeech
        case .doubaoASR: return .speechToText
        case .openAISpeech, .apple:
            return .speechToText
        }
    }

    /// Default display name for UI and diagnostics.
    public var defaultDisplayName: String {
        switch self {
        case .jev: return "TypeSafe Jev"
        case .geminiDecision: return "Google Gemini Decisions"
        case .openAICompatible: return "OpenAI Compatible"
        case .gemini: return "Google Gemini"
        case .anthropic: return "Anthropic"
        case .doubaoTTS: return appText("Doubao · síntese de voz", "Doubao · streaming speech", chinese: "豆包 · 流式语音合成")
        case .doubaoASR: return appText("Doubao · reconhecimento de fala", "Doubao · streaming recognition", chinese: "豆包 · 流式语音识别")
        case .openAISpeech: return "OpenAI Speech"
        case .apple: return "Apple Speech"
        case .chatGPTSubscription: return ChatGPTSubscriptionGenerator.Configuration.defaultDisplayName
        case .claudeCodeSubscription: return ClaudeCodeGenerator.Configuration.defaultDisplayName
        }
    }
}

/// Optional operational limits persisted alongside a configured provider.
public struct ProviderLimits: Hashable, Codable, Sendable {
    /// Maximum number of decision questions allowed in one batch call.
    public var maxQuestions: Int?
    /// Approximate context window size in tokens.
    public var contextTokens: Int?
    /// Maximum output tokens for generation requests.
    public var maxOutputTokens: Int?
    /// Request timeout in seconds.
    public var timeoutSeconds: Double?

    public init(
        maxQuestions: Int? = nil,
        contextTokens: Int? = nil,
        maxOutputTokens: Int? = nil,
        timeoutSeconds: Double? = nil
    ) {
        self.maxQuestions = maxQuestions
        self.contextTokens = contextTokens
        self.maxOutputTokens = maxOutputTokens
        self.timeoutSeconds = timeoutSeconds
    }

    public init(from decoder: any Decoder) throws {
        try StrictDecoding.rejectUnknownKeys(in: decoder, allowed: CodingKeys.allCases.map(\.rawValue), path: "limits")
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.maxQuestions = try container.decodeIfPresent(Int.self, forKey: .maxQuestions)
        self.contextTokens = try container.decodeIfPresent(Int.self, forKey: .contextTokens)
        self.maxOutputTokens = try container.decodeIfPresent(Int.self, forKey: .maxOutputTokens)
        self.timeoutSeconds = try container.decodeIfPresent(Double.self, forKey: .timeoutSeconds)
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case maxQuestions
        case contextTokens
        case maxOutputTokens
        case timeoutSeconds
    }

    /// Timeout converted to `Duration` when positive and finite.
    public var timeoutDuration: Duration? {
        guard let timeoutSeconds, timeoutSeconds.isFinite, timeoutSeconds > 0 else {
            return nil
        }
        return .seconds(timeoutSeconds)
    }
}

/// Persisted BYOK entry for one provider. Never holds raw secret values.
public struct ConfiguredProvider: Hashable, Codable, Sendable {
    public var id: ProviderID
    public var type: ConfiguredProviderType
    public var displayName: String?
    public var capabilities: Set<Capability>
    public var priority: Int
    public var enabled: Bool
    public var baseURL: URL?
    public var model: String {
        didSet {
            if isDeepSeekPreset || isModelBestPreset { refreshPresetCapabilities() }
        }
    }

    public var deepSeekEffort: String {
        get { options["deepSeekEffort"] ?? "" }
        set { options["deepSeekEffort"] = ["none", "low", "high", "max"].contains(newValue) ? newValue : nil }
    }

    public var isDeepSeekPreset: Bool {
        type == .openAICompatible && options["preset"] == "deepseek"
    }

    public var isModelBestPreset: Bool {
        type == .openAICompatible && options["preset"] == "modelbest"
    }

    public static func modelBestSupportsImages(_ id: String) -> Bool {
        ["MiniCPM-V-4.7-1B", "MiniCPM-V-4.7-35B-A3B", "MiniCPM-V-4.5-9B",
         "MiniCPM-V-4.6-1B", "MiniCPM-O-4.5-9B"].contains(id)
    }

    mutating func refreshPresetCapabilities() {
        capabilities = [.textInput, .textGeneration, .streamingOutput]
        if isModelBestPreset ? Self.modelBestSupportsImages(model) : DeepSeekModels.supportsImages(model) {
            capabilities.insert(.imageInput)
        }
    }
    public var secretRef: SecretRef?
    public var limits: ProviderLimits?
    public var options: [String: String]

    public init(
        id: ProviderID,
        type: ConfiguredProviderType,
        displayName: String? = nil,
        capabilities: Set<Capability>,
        priority: Int,
        enabled: Bool = true,
        baseURL: URL? = nil,
        model: String,
        secretRef: SecretRef? = nil,
        limits: ProviderLimits? = nil,
        options: [String: String] = [:]
    ) {
        self.id = id
        self.type = type
        self.displayName = displayName
        self.capabilities = capabilities
        self.priority = priority
        self.enabled = enabled
        self.baseURL = baseURL
        self.model = model
        self.secretRef = secretRef
        self.limits = limits
        self.options = options
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case id
        case type
        case displayName
        case capabilities
        case priority
        case enabled
        case baseURL
        case model
        case secretRef
        case limits
        case options
    }

    public init(from decoder: any Decoder) throws {
        try StrictDecoding.rejectUnknownKeys(in: decoder, allowed: CodingKeys.allCases.map(\.rawValue), path: "provider")
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(ProviderID.self, forKey: .id)
        self.type = try container.decode(ConfiguredProviderType.self, forKey: .type)
        self.displayName = try container.decodeIfPresent(String.self, forKey: .displayName)
        self.capabilities = try container.decode(Set<Capability>.self, forKey: .capabilities)
        self.priority = try container.decode(Int.self, forKey: .priority)
        self.enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        self.baseURL = try container.decodeIfPresent(URL.self, forKey: .baseURL)
        self.model = try container.decode(String.self, forKey: .model)
        self.secretRef = try container.decodeIfPresent(SecretRef.self, forKey: .secretRef)
        self.limits = try container.decodeIfPresent(ProviderLimits.self, forKey: .limits)
        self.options = try container.decodeIfPresent([String: String].self, forKey: .options) ?? [:]
    }

    /// Infers the contract `ProviderKind` from `type` and advertised `capabilities`.
    public var effectiveKind: ProviderKind {
        switch type {
        case .jev, .geminiDecision:
            return .decision
        case .openAICompatible, .gemini, .anthropic, .chatGPTSubscription, .claudeCodeSubscription:
            return .generator
        case .doubaoTTS: return .textToSpeech
        case .doubaoASR: return .speechToText
        case .openAISpeech, .apple:
            if capabilities.contains(.textToSpeech),
               !capabilities.contains(.speechToText),
               !capabilities.contains(.streamingSpeechToText) {
                return .textToSpeech
            }
            return .speechToText
        }
    }

    /// Converts this entry into the frozen contract `ProviderConfig`.
    public func toProviderConfig() -> ProviderConfig {
        ProviderConfig(
            id: id,
            kind: effectiveKind,
            vendor: type.rawValue,
            baseURL: baseURL,
            model: model,
            secret: secretRef,
            priority: priority,
            enabled: enabled,
            options: options
        )
    }

    /// True when the configured base URL points to a loopback host allowed for local HTTP servers.
    public var isLoopbackBaseURL: Bool {
        guard let components = baseURL.flatMap({ URLComponents(url: $0, resolvingAgainstBaseURL: false) }),
              let host = components.host?.lowercased() else {
            return false
        }
        return ConfigurationValidator.isLoopbackHost(host)
    }
}

/// Versioned root configuration stored in `providers.json`.
public struct ProvidersConfiguration: Hashable, Codable, Sendable {
    /// Current schema version supported by this build.
    public static let currentVersion = 1

    public var version: Int
    public var providers: [ConfiguredProvider]

    public init(version: Int = Self.currentVersion, providers: [ConfiguredProvider] = []) {
        self.version = version
        self.providers = providers
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case version
        case providers
    }

    public init(from decoder: any Decoder) throws {
        try StrictDecoding.rejectUnknownKeys(in: decoder, allowed: CodingKeys.allCases.map(\.rawValue), path: "$")
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedVersion = try container.decode(Int.self, forKey: .version)
        guard decodedVersion == Self.currentVersion else {
            throw VersaillesError.unsupported(
                "Unsupported providers configuration version \(decodedVersion); expected version \(Self.currentVersion)"
            )
        }
        self.version = decodedVersion
        self.providers = try container.decode([ConfiguredProvider].self, forKey: .providers)
    }
}

// MARK: - Presets

public extension ConfiguredProvider {
    // Invariant: static compile-time URL literals for built-in provider presets.
    private static let jevBaseURL = URL(string: "https://api.typesafe.ai/v1")!
    private static let geminiBaseURL = GeminiGenerator.Configuration.defaultBaseURL
    private static let openAIBaseURL = OpenAICompatibleGenerator.Configuration.defaultOpenAIBaseURL
    private static let openAISpeechBaseURL = URL(string: "https://api.openai.com")!
    private static let openRouterBaseURL = OpenAICompatibleGenerator.Configuration.defaultOpenRouterBaseURL
    private static let anthropicBaseURL = AnthropicGenerator.Configuration.defaultBaseURL

    /// Jev 1.16 decision provider preset (default decision provider).
    static func jev(
        model: String = "jev-1.16.0",
        priority: Int = 100,
        enabled: Bool = true
    ) -> ConfiguredProvider {
        ConfiguredProvider(
            id: ProviderID(rawValue: "jev"),
            type: .jev,
            displayName: "Jev 1.16",
            capabilities: [.decisionNoul, .decisionChoice, .decisionScore, .decisionBox, .textInput, .imageInput],
            priority: priority,
            enabled: enabled,
            baseURL: jevBaseURL,
            model: model,
            secretRef: SecretRef(name: "provider.jev.apiKey"),
            limits: ProviderLimits(timeoutSeconds: 10)
        )
    }

    /// Google Gemini Decision 2 preset.
    static func geminiDecision(
        model: String = "gemini-decision-2",
        priority: Int = 80,
        enabled: Bool = true
    ) -> ConfiguredProvider {
        ConfiguredProvider(
            id: ProviderID(rawValue: "gemini-decision"),
            type: .geminiDecision,
            displayName: "Gemini Decision 2",
            capabilities: [.decisionNoul, .decisionChoice, .decisionScore, .textInput, .imageInput, .audioInput, .videoInput],
            priority: priority,
            enabled: enabled,
            baseURL: geminiBaseURL,
            model: model,
            secretRef: SecretRef(name: "provider.gemini.apiKey"),
            limits: ProviderLimits(maxQuestions: 1000, contextTokens: 262_144, timeoutSeconds: 10)
        )
    }

    /// OpenAI Chat Completions preset via `OpenAICompatibleGenerator`.
    static func openAI(
        model: String = "gpt-6-luna",
        priority: Int = 90,
        enabled: Bool = true
    ) -> ConfiguredProvider {
        ConfiguredProvider(
            id: ProviderID(rawValue: "openai"),
            type: .openAICompatible,
            displayName: "OpenAI",
            capabilities: [.textInput, .imageInput, .textGeneration, .streamingOutput],
            priority: priority,
            enabled: enabled,
            baseURL: openAIBaseURL,
            model: model,
            secretRef: SecretRef(name: "provider.openai.apiKey"),
            limits: ProviderLimits(timeoutSeconds: 60)
        )
    }

    /// OpenRouter preset via `OpenAICompatibleGenerator`.
    static func openRouter(
        model: String = "anthropic/claude-haiku-5.5",
        priority: Int = 80,
        enabled: Bool = true,
        appURL: String? = nil,
        appTitle: String? = "Versailles"
    ) -> ConfiguredProvider {
        var options: [String: String] = [:]
        if let appURL, !appURL.isEmpty { options["httpReferer"] = appURL }
        if let appTitle, !appTitle.isEmpty { options["xTitle"] = appTitle }
        return ConfiguredProvider(
            id: ProviderID(rawValue: "openrouter"),
            type: .openAICompatible,
            displayName: "OpenRouter",
            capabilities: [.textInput, .imageInput, .textGeneration, .streamingOutput],
            priority: priority,
            enabled: enabled,
            baseURL: openRouterBaseURL,
            model: model,
            secretRef: SecretRef(name: "provider.openrouter.apiKey"),
            limits: ProviderLimits(timeoutSeconds: 60),
            options: options
        )
    }

    /// Local Ollama preset via `OpenAICompatibleGenerator` (no API key required).
    static func ollama(
        model: String = "qwen2.5:7b",
        baseURL: URL = OpenAICompatibleGenerator.Configuration.defaultOllamaBaseURL,
        priority: Int = 40,
        enabled: Bool = false
    ) -> ConfiguredProvider {
        ConfiguredProvider(
            id: ProviderID(rawValue: "ollama"),
            type: .openAICompatible,
            displayName: "Ollama",
            capabilities: [.textInput, .textGeneration, .streamingOutput],
            priority: priority,
            enabled: enabled,
            baseURL: baseURL,
            model: model,
            secretRef: nil,
            limits: ProviderLimits(timeoutSeconds: 120),
            options: ["localServer": "ollama"]
        )
    }

    /// Local LM Studio preset via `OpenAICompatibleGenerator` (no API key required).
    static func lmStudio(
        model: String = "local-model",
        baseURL: URL = OpenAICompatibleGenerator.Configuration.defaultLMStudioBaseURL,
        priority: Int = 30,
        enabled: Bool = false
    ) -> ConfiguredProvider {
        ConfiguredProvider(
            id: ProviderID(rawValue: "lmstudio"),
            type: .openAICompatible,
            displayName: "LM Studio",
            capabilities: [.textInput, .textGeneration, .streamingOutput],
            priority: priority,
            enabled: enabled,
            baseURL: baseURL,
            model: model,
            secretRef: nil,
            limits: ProviderLimits(timeoutSeconds: 120),
            options: ["localServer": "lmstudio"]
        )
    }

    /// Google Gemini generator preset.
    ///
    /// Default verified against `GET /v1beta/models` on 19/12/2026: `gemini-2.5-flash` is
    /// still listed but `streamGenerateContent` returns 404 `NOT_FOUND` ("no longer
    /// available to new users"), and Google's own 404 message recommends
    /// `gemini-3.5-flash-lite` for this API version.
    static func gemini(
        model: String = "gemini-3.5-flash-lite",
        priority: Int = 85,
        enabled: Bool = true
    ) -> ConfiguredProvider {
        ConfiguredProvider(
            id: ProviderID(rawValue: "gemini"),
            type: .gemini,
            displayName: "Google Gemini",
            capabilities: [.textInput, .imageInput, .textGeneration, .streamingOutput],
            priority: priority,
            enabled: enabled,
            baseURL: geminiBaseURL,
            model: model,
            secretRef: SecretRef(name: "provider.gemini.apiKey"),
            limits: ProviderLimits(timeoutSeconds: 60)
        )
    }

    /// Anthropic Messages API generator preset.
    static func anthropic(
        model: String = "claude-haiku-5-5",
        priority: Int = 95,
        enabled: Bool = true,
        apiVersion: String = AnthropicGenerator.defaultAPIVersion
    ) -> ConfiguredProvider {
        ConfiguredProvider(
            id: ProviderID(rawValue: "anthropic"),
            type: .anthropic,
            displayName: "Anthropic",
            capabilities: [.textInput, .imageInput, .textGeneration, .streamingOutput],
            priority: priority,
            enabled: enabled,
            baseURL: anthropicBaseURL,
            model: model,
            secretRef: SecretRef(name: "provider.anthropic.apiKey"),
            limits: ProviderLimits(maxOutputTokens: AnthropicGenerator.defaultMaxOutputTokens, timeoutSeconds: 60),
            options: ["apiVersion": apiVersion]
        )
    }

    static func doubaoTTS() -> ConfiguredProvider {
        ConfiguredProvider(
            id: ProviderID(rawValue: "doubao-tts"), type: .doubaoTTS,
            capabilities: [.textToSpeech, .streamingOutput], priority: 50,
            enabled: false, model: DoubaoTTS.resource,
            secretRef: SecretRef(name: "provider.doubao-tts.apiKey"),
            options: ["voice": DoubaoTTS.defaultVoice]
        )
    }

    static func doubaoASR() -> ConfiguredProvider {
        ConfiguredProvider(
            id: ProviderID(rawValue: "doubao-asr"), type: .doubaoASR,
            capabilities: [.speechToText, .streamingSpeechToText, .audioInput],
            priority: 50, enabled: false, model: "volc.seedasr.sauc.duration",
            secretRef: SecretRef(name: "provider.doubao-asr.apiKey")
        )
    }

    /// OpenAI-compatible speech-to-text preset (`/v1/audio/transcriptions`).
    static func openAISpeechToText(
        model: String = "whisper-1",
        priority: Int = 50,
        enabled: Bool = false
    ) -> ConfiguredProvider {
        ConfiguredProvider(
            id: ProviderID(rawValue: "openai-stt"),
            type: .openAISpeech,
            displayName: "OpenAI Speech-to-Text",
            capabilities: [.speechToText, .audioInput],
            priority: priority,
            enabled: enabled,
            baseURL: openAISpeechBaseURL,
            model: model,
            secretRef: SecretRef(name: "provider.openai.apiKey"),
            limits: ProviderLimits(timeoutSeconds: 60)
        )
    }

    /// OpenAI-compatible text-to-speech preset (`/v1/audio/speech`).
    static func openAITextToSpeech(
        model: String = "tts-1",
        priority: Int = 50,
        enabled: Bool = false,
        voice: String = "alloy"
    ) -> ConfiguredProvider {
        ConfiguredProvider(
            id: ProviderID(rawValue: "openai-tts"),
            type: .openAISpeech,
            displayName: "OpenAI Text-to-Speech",
            capabilities: [.textToSpeech, .streamingOutput],
            priority: priority,
            enabled: enabled,
            baseURL: openAISpeechBaseURL,
            model: model,
            secretRef: SecretRef(name: "provider.openai.apiKey"),
            limits: ProviderLimits(timeoutSeconds: 60),
            options: ["voice": voice]
        )
    }

    /// On-device Apple Speech preset (no API key required). The model name is editable
    /// like every other preset, even though the on-device engine ignores it today.
    static func appleSpeech(
        model: String = "apple-speech",
        priority: Int = 100,
        enabled: Bool = true
    ) -> ConfiguredProvider {
        ConfiguredProvider(
            id: ProviderID(rawValue: "apple-speech"),
            type: .apple,
            displayName: "Apple Speech",
            capabilities: [.speechToText, .streamingSpeechToText, .audioInput],
            priority: priority,
            enabled: enabled,
            baseURL: nil,
            model: model,
            secretRef: nil
        )
    }

    // Invariant: static compile-time URL literals for the QuebraGalho presets.
    private static let quebraGalhoBaseURL = URL(string: "https://api.quebragalho.dev/v1")!
    private static let quebraGalhoAnthropicBaseURL = URL(string: "https://api.quebragalho.dev")!

    /// User-defined OpenAI-compatible generator built from the onboarding form fields
    /// (name, base URL, model, key reference). Validated by `ConfigurationValidator`.
    static func openAICompatible(
        id: ProviderID,
        displayName: String,
        baseURL: URL,
        model: String,
        secretRef: SecretRef?,
        priority: Int,
        enabled: Bool = true
    ) -> ConfiguredProvider {
        ConfiguredProvider(
            id: id,
            type: .openAICompatible,
            displayName: displayName,
            capabilities: [.textInput, .textGeneration, .streamingOutput],
            priority: priority,
            enabled: enabled,
            baseURL: baseURL,
            model: model,
            secretRef: secretRef,
            limits: ProviderLimits(timeoutSeconds: 60)
        )
    }

    /// User-defined Anthropic-compatible generator built from the onboarding form fields
    /// (name, base URL, model, key reference); served by `AnthropicGenerator`.
    static func anthropicCompatible(
        id: ProviderID,
        displayName: String,
        baseURL: URL,
        model: String,
        secretRef: SecretRef?,
        priority: Int,
        enabled: Bool = true,
        apiVersion: String = AnthropicGenerator.defaultAPIVersion
    ) -> ConfiguredProvider {
        ConfiguredProvider(
            id: id,
            type: .anthropic,
            displayName: displayName,
            capabilities: [.textInput, .textGeneration, .streamingOutput],
            priority: priority,
            enabled: enabled,
            baseURL: baseURL,
            model: model,
            secretRef: secretRef,
            limits: ProviderLimits(maxOutputTokens: AnthropicGenerator.defaultMaxOutputTokens, timeoutSeconds: 60),
            options: ["apiVersion": apiVersion]
        )
    }

    /// Ready-made "QuebraGalho" option (Texto group): OpenAI-compatible chat completions
    /// at `https://api.quebragalho.dev/v1`. The key (`qg-sk-…`) lives only in the
    /// `SecretStore`. Default model is a public-catalog id and stays editable;
    /// `GET /models` returns the exact ids available to the user's key.
    static func quebraGalho(
        model: String = "muse-ember-1.1",
        priority: Int = 85,
        enabled: Bool = true
    ) -> ConfiguredProvider {
        ConfiguredProvider(
            id: ProviderID(rawValue: "quebragalho"),
            type: .openAICompatible,
            displayName: "QuebraGalho",
            capabilities: [.textInput, .textGeneration, .streamingOutput],
            priority: priority,
            enabled: enabled,
            baseURL: quebraGalhoBaseURL,
            model: model,
            secretRef: SecretRef(name: "provider.quebragalho.apiKey"),
            limits: ProviderLimits(timeoutSeconds: 60)
        )
    }

    /// Reasoning effort sent to this text model when a request sets none.
    ///
    /// The one that measured fastest, not simply the lowest word: on QuebraGalho (20/12/2026) `gpt-6-luna` wrote
    /// its first word in 1.3 s with `none` and 2.6 to 3.5 s with `minimal` or the default, but `muse-ember-1.1`
    /// took 6.3 to 9.7 s with `none` against 1.9 to 2.4 s with `low`. So: `none` for QuebraGalho's `gpt-*` models and
    /// for OpenAI itself, `low` for every other QuebraGalho model. A model that refuses the value costs one quick
    /// retry with `low`, then one without the field, remembered per model (`OpenAICompatibleGenerator`).
    /// Other endpoints (Ollama, LM Studio, OpenRouter) are sent nothing.
    var defaultReasoningEffort: String? {
        guard type == .openAICompatible, let host = baseURL?.host?.lowercased() else { return nil }
        if isDeepSeekPreset { return deepSeekEffort.isEmpty ? nil : deepSeekEffort }
        if host == "api.openai.com" { return "none" }
        guard host == Self.quebraGalhoBaseURL.host else { return nil }
        return model.lowercased().hasPrefix("gpt-") ? "none" : "low"
    }

    /// Ready-made "QuebraGalho" option in Anthropic format (Texto group):
    /// `https://api.quebragalho.dev` serving `/v1/messages` via `AnthropicGenerator`.
    static func quebraGalhoAnthropic(
        model: String = "muse-ember-1.1",
        priority: Int = 84,
        enabled: Bool = true
    ) -> ConfiguredProvider {
        ConfiguredProvider(
            id: ProviderID(rawValue: "quebragalho-anthropic"),
            type: .anthropic,
            displayName: "QuebraGalho (Anthropic)",
            capabilities: [.textInput, .textGeneration, .streamingOutput],
            priority: priority,
            enabled: enabled,
            baseURL: quebraGalhoAnthropicBaseURL,
            model: model,
            secretRef: SecretRef(name: "provider.quebragalho-anthropic.apiKey"),
            limits: ProviderLimits(maxOutputTokens: AnthropicGenerator.defaultMaxOutputTokens, timeoutSeconds: 60),
            options: ["apiVersion": AnthropicGenerator.defaultAPIVersion]
        )
    }
}

public extension ProvidersConfiguration {
    /// Default v1 configuration listing all built-in presets with Jev 1.16 as primary decision provider.
    static var defaults: ProvidersConfiguration {
        ProvidersConfiguration(
            version: currentVersion,
            providers: [
                .jev(),
                .geminiDecision(),
                .anthropic(),
                .openAI(),
                .gemini(),
                .openRouter(),
                .ollama(),
                .lmStudio(),
                .appleSpeech(),
            ]
        )
    }
}
