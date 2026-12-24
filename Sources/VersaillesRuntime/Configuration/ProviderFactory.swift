import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders

/// Injectable factories for providers whose concrete implementations live outside this target
/// (for example, macOS Apple Speech adapters from `VersaillesApp` or decision connectors).
public struct PlatformProviderFactories: Sendable {
    public var makeJev: (@Sendable (ConfiguredProvider, Secret, any HTTPTransport) async throws -> any DecisionProvider)?
    public var makeGeminiDecision: (@Sendable (ConfiguredProvider, Secret, any HTTPTransport) async throws -> any DecisionProvider)?
    public var makeAppleSpeech: (@Sendable (ConfiguredProvider) async throws -> any SpeechToTextProvider)?
    public var makeAppleTextToSpeech: (@Sendable (ConfiguredProvider) async throws -> any TextToSpeechProvider)?

    public init(
        makeJev: (@Sendable (ConfiguredProvider, Secret, any HTTPTransport) async throws -> any DecisionProvider)? = nil,
        makeGeminiDecision: (@Sendable (ConfiguredProvider, Secret, any HTTPTransport) async throws -> any DecisionProvider)? = nil,
        makeAppleSpeech: (@Sendable (ConfiguredProvider) async throws -> any SpeechToTextProvider)? = nil,
        makeAppleTextToSpeech: (@Sendable (ConfiguredProvider) async throws -> any TextToSpeechProvider)? = nil
    ) {
        self.makeJev = makeJev
        self.makeGeminiDecision = makeGeminiDecision
        self.makeAppleSpeech = makeAppleSpeech
        self.makeAppleTextToSpeech = makeAppleTextToSpeech
    }
}

/// Non-fatal problem recorded while assembling a `ProviderRegistry`.
public enum ProviderBuildIssueKind: String, Hashable, Codable, Sendable {
    case missingSecret
    case secretStoreError
    case missingFactory
    case invalidConfiguration
    case initializationFailed
}

/// One diagnostic entry in `ProviderBuildReport`. Never contains secret values.
public struct ProviderBuildIssue: Hashable, Codable, Sendable {
    public var providerID: ProviderID
    public var type: ConfiguredProviderType
    public var kind: ProviderBuildIssueKind
    public var secretRef: SecretRef?
    public var message: String
    /// For `.secretStoreError`: the system status of the failed read (keychain `OSStatus`), so the UI
    /// can say why a saved key could not be read. Never secret material.
    public var systemCode: Int32?

    public init(
        providerID: ProviderID,
        type: ConfiguredProviderType,
        kind: ProviderBuildIssueKind,
        secretRef: SecretRef? = nil,
        message: String,
        systemCode: Int32? = nil
    ) {
        self.providerID = providerID
        self.type = type
        self.kind = kind
        self.secretRef = secretRef
        self.message = message
        self.systemCode = systemCode
    }

    /// Why a saved key could not be read, for `.secretStoreError` issues from the keychain.
    public var secretAccessProblem: SecretAccessProblem? {
        guard kind == .secretStoreError, let systemCode else { return nil }
        return SecretAccessProblem(code: systemCode)
    }
}

/// Output of `ProviderFactory.build(configuration:)`.
public struct ProviderBuildResult: Sendable {
    public var registry: ProviderRegistry
    public var registeredIDs: [ProviderID]
    public var skippedDisabledIDs: [ProviderID]
    public var issues: [ProviderBuildIssue]

    public init(
        registry: ProviderRegistry,
        registeredIDs: [ProviderID],
        skippedDisabledIDs: [ProviderID],
        issues: [ProviderBuildIssue]
    ) {
        self.registry = registry
        self.registeredIDs = registeredIDs
        self.skippedDisabledIDs = skippedDisabledIDs
        self.issues = issues
    }
}

/// Builds a populated `ProviderRegistry` from `ProvidersConfiguration`, resolving secrets
/// via `SecretStore` and skipping misconfigured or keyless providers without aborting the rest.
public struct ProviderFactory: Sendable {
    private let secretStore: any SecretStore
    private let transport: any HTTPTransport
    private let chatGPTGate: ChatGPTSessionGate
    private let platformFactories: PlatformProviderFactories
    private let claudeCodeConsent: ClaudeCodeRiskConsent
    private let claudeCodePool: ClaudeCodeProcessPool

    public init(
        secretStore: any SecretStore,
        transport: any HTTPTransport,
        platformFactories: PlatformProviderFactories = PlatformProviderFactories(),
        chatGPTGate: ChatGPTSessionGate = .shared,
        claudeCodeConsent: ClaudeCodeRiskConsent = ClaudeCodeRiskConsent(),
        claudeCodePool: ClaudeCodeProcessPool = .shared
    ) {
        self.secretStore = secretStore
        self.transport = transport
        self.chatGPTGate = chatGPTGate
        self.platformFactories = platformFactories
        self.claudeCodeConsent = claudeCodeConsent
        self.claudeCodePool = claudeCodePool
    }

    /// Validates configuration version upfront, then iterates entries resolving secrets.
    /// Duplicate detection considers only enabled, valid entries: the first valid occurrence
    /// wins, and invalid or disabled entries never block a later valid occurrence.
    public func build(configuration: ProvidersConfiguration) async -> ProviderBuildResult {
        let registry = ProviderRegistry()
        var registeredIDs: [ProviderID] = []
        var skippedDisabledIDs: [ProviderID] = []
        var issues: [ProviderBuildIssue] = []

        // Reject unsupported schema version before registering anything.
        guard configuration.version == ProvidersConfiguration.currentVersion else {
            issues.append(ProviderBuildIssue(
                providerID: ProviderID(rawValue: "configuration"),
                type: configuration.providers.first?.type ?? .openAICompatible,
                kind: .invalidConfiguration,
                secretRef: nil,
                message: "Unsupported configuration version; expected \(ProvidersConfiguration.currentVersion)"
            ))
            return ProviderBuildResult(
                registry: registry,
                registeredIDs: [],
                skippedDisabledIDs: [],
                issues: issues
            )
        }

        var seenKeys: Set<String> = []
        for (index, entry) in configuration.providers.enumerated() {
            let path = "providers[\(index)]"
            let reportID = safeProviderID(entry.id, index: index)
            let reportRef = safeSecretRef(entry.secretRef)

            guard entry.enabled else {
                skippedDisabledIDs.append(reportID)
                continue
            }

            if let validationError = ConfigurationValidator.validate(entry, path: path) {
                issues.append(ProviderBuildIssue(
                    providerID: reportID,
                    type: entry.type,
                    kind: .invalidConfiguration,
                    secretRef: reportRef,
                    message: validationError
                ))
                continue
            }

            // Duplicate detection considers only enabled, valid entries so invalid or disabled
            // entries never poison a later valid occurrence. The first valid occurrence wins.
            let key = "\(entry.effectiveKind.rawValue):\(entry.id.rawValue)"
            if !seenKeys.insert(key).inserted {
                issues.append(ProviderBuildIssue(
                    providerID: reportID,
                    type: entry.type,
                    kind: .invalidConfiguration,
                    secretRef: reportRef,
                    message: "Duplicate provider at \(path)"
                ))
                continue
            }

            let resolvedSecret: Secret?
            do {
                resolvedSecret = try await resolveSecret(for: entry)
            } catch {
                issues.append(ProviderBuildIssue(
                    providerID: reportID,
                    type: entry.type,
                    kind: .secretStoreError,
                    secretRef: reportRef,
                    message: "SecretStore failed at \(path).secretRef: \(StrictDecoding.errorCategory(error)) (<redacted>)",
                    systemCode: SecretAccessProblem(error: error)?.code
                ))
                continue
            }

            if requiresSecret(entry), (resolvedSecret == nil || resolvedSecret?.reveal().isEmpty == true) {
                issues.append(ProviderBuildIssue(
                    providerID: reportID,
                    type: entry.type,
                    kind: .missingSecret,
                    secretRef: reportRef,
                    message: "Missing secret for \(path).secretRef"
                ))
                continue
            }

            do {
                var normalizedEntry = entry
                if let url = entry.baseURL, let normalizedURL = ConfigurationValidator.normalizeBaseURL(url) {
                    normalizedEntry.baseURL = normalizedURL
                }
                let provider = try await instantiate(entry: normalizedEntry, secret: resolvedSecret, path: path, reportID: reportID, reportRef: reportRef)
                await registry.register(provider, priority: normalizedEntry.priority, enabled: true)
                registeredIDs.append(normalizedEntry.id)
            } catch let issue as ProviderBuildIssue {
                issues.append(issue)
            } catch {
                issues.append(ProviderBuildIssue(
                    providerID: reportID,
                    type: entry.type,
                    kind: .initializationFailed,
                    secretRef: reportRef,
                    message: "Failed to initialize provider at \(path): \(StrictDecoding.errorCategory(error)) (<redacted>)"
                ))
            }
        }

        return ProviderBuildResult(
            registry: registry,
            registeredIDs: registeredIDs,
            skippedDisabledIDs: skippedDisabledIDs,
            issues: issues
        )
    }

    private func safeProviderID(_ id: ProviderID, index: Int) -> ProviderID {
        ConfigurationValidator.isValidIdentifier(id.rawValue)
            ? id
            : ProviderID(rawValue: "providers-\(index)")
    }

    private func safeSecretRef(_ ref: SecretRef?) -> SecretRef? {
        guard let ref, ConfigurationValidator.isValidSecretRef(ref) else { return nil }
        return ref
    }

    private func resolveSecret(for entry: ConfiguredProvider) async throws -> Secret? {
        guard let ref = entry.secretRef else { return nil }
        return try await secretStore.secret(for: ref)
    }

    private func requiresSecret(_ entry: ConfiguredProvider) -> Bool {
        switch entry.type {
        case .apple, .claudeCodeSubscription:
            return false
        case .openAICompatible, .openAISpeech:
            if entry.secretRef != nil {
                return true
            }
            return !entry.isLoopbackBaseURL
        case .doubaoTTS, .doubaoASR, .jev, .geminiDecision, .gemini, .anthropic, .chatGPTSubscription:
            return true
        }
    }

    private func instantiate(
        entry: ConfiguredProvider,
        secret: Secret?,
        path: String,
        reportID: ProviderID,
        reportRef: SecretRef?
    ) async throws -> any Provider {
        let displayName = entry.displayName ?? entry.type.defaultDisplayName
        let timeout = entry.limits?.timeoutDuration

        switch entry.type {
        case .jev:
            guard let factory = platformFactories.makeJev else {
                throw ProviderBuildIssue(
                    providerID: reportID,
                    type: entry.type,
                    kind: .missingFactory,
                    secretRef: reportRef,
                    message: "No Jev decision factory was supplied for \(path)"
                )
            }
            guard let secret else {
                throw missingSecretIssue(type: entry.type, path: path, reportID: reportID, reportRef: reportRef)
            }
            return try await factory(entry, secret, transport)

        case .geminiDecision:
            guard let factory = platformFactories.makeGeminiDecision else {
                throw ProviderBuildIssue(
                    providerID: reportID,
                    type: entry.type,
                    kind: .missingFactory,
                    secretRef: reportRef,
                    message: "No Gemini Decision factory was supplied for \(path)"
                )
            }
            guard let secret else {
                throw missingSecretIssue(type: entry.type, path: path, reportID: reportID, reportRef: reportRef)
            }
            return try await factory(entry, secret, transport)

        case .openAICompatible:
            guard let baseURL = entry.baseURL else {
                throw ProviderBuildIssue(
                    providerID: reportID,
                    type: entry.type,
                    kind: .invalidConfiguration,
                    secretRef: reportRef,
                    message: "\(path).baseURL is required for openAICompatible providers"
                )
            }
            var extraHeaders: [String: String] = [:]
            if let referer = entry.options["httpReferer"], !referer.isEmpty {
                extraHeaders["HTTP-Referer"] = referer
            }
            if let title = entry.options["xTitle"], !title.isEmpty {
                extraHeaders["X-Title"] = title
            }
            let includeUsage = entry.options["includeStreamUsage"].map { $0.lowercased() != "false" } ?? true
            let config = OpenAICompatibleGenerator.Configuration(
                id: entry.id,
                displayName: displayName,
                baseURL: baseURL,
                model: entry.model,
                apiKey: secret,
                extraHeaders: extraHeaders,
                includeStreamUsage: includeUsage,
                timeout: timeout,
                capabilities: entry.capabilities,
                reasoningEffort: entry.defaultReasoningEffort
            )
            return OpenAICompatibleGenerator(configuration: config, transport: transport)

        case .gemini:
            let baseURL = entry.baseURL ?? GeminiGenerator.Configuration.defaultBaseURL
            let config = GeminiGenerator.Configuration(
                id: entry.id,
                displayName: displayName,
                baseURL: baseURL,
                model: entry.model,
                apiKey: secret,
                timeout: timeout,
                capabilities: entry.capabilities
            )
            return GeminiGenerator(configuration: config, transport: transport)

        case .anthropic:
            let baseURL = entry.baseURL ?? AnthropicGenerator.Configuration.defaultBaseURL
            let apiVersion = entry.options["apiVersion"] ?? AnthropicGenerator.defaultAPIVersion
            let defaultMaxOutput = entry.limits?.maxOutputTokens ?? AnthropicGenerator.defaultMaxOutputTokens
            let config = AnthropicGenerator.Configuration(
                id: entry.id,
                displayName: displayName,
                baseURL: baseURL,
                model: entry.model,
                apiKey: secret,
                apiVersion: apiVersion,
                defaultMaxOutputTokens: defaultMaxOutput,
                timeout: timeout,
                capabilities: entry.capabilities
            )
            return AnthropicGenerator(configuration: config, transport: transport)

        case .chatGPTSubscription:
            // `secret` only proves that a session exists. The session hands out the access token on
            // each request, renewed when needed. The endpoint is fixed, never taken from the file.
            let config = ChatGPTSubscriptionGenerator.Configuration(
                id: entry.id,
                displayName: displayName,
                model: entry.model,
                timeout: timeout,
                capabilities: entry.capabilities
            )
            return ChatGPTSubscriptionGenerator(
                configuration: config,
                tokens: ChatGPTSession(secretStore: secretStore, transport: transport, gate: chatGPTGate),
                transport: transport
            )

        case .claudeCodeSubscription:
            // No key and no address: the login stays inside the person's Claude Code. The acceptance of the risk
            // notice is read on every request, so accepting or withdrawing it applies without a rebuild.
            let consent = claudeCodeConsent
            return ClaudeCodeGenerator(
                configuration: ClaudeCodeGenerator.Configuration(
                    id: entry.id,
                    displayName: displayName,
                    model: entry.model,
                    timeout: timeout,
                    capabilities: entry.capabilities
                ),
                isRiskAccepted: { consent.isAccepted },
                pool: claudeCodePool
            )

        case .doubaoTTS:
            guard let secret, let speaker = entry.options["voice"] else {
                throw VersaillesError.invalidInput("Missing Doubao TTS configuration")
            }
            return DoubaoTTS(id: entry.id, displayName: displayName, speaker: speaker, key: secret)

        case .doubaoASR:
            guard let secret else { throw VersaillesError.invalidInput("Missing Doubao API key") }
            return DoubaoASR(id: entry.id, displayName: displayName, resource: entry.model, key: secret)

        case .openAISpeech:
            let providerConfig = entry.toProviderConfig()
            if entry.effectiveKind == .textToSpeech {
                return OpenAISpeechTextToSpeechProvider(
                    id: entry.id,
                    displayName: displayName,
                    configuration: OpenAISpeechConfiguration(config: providerConfig, apiKey: secret),
                    transport: transport
                )
            }
            return OpenAISpeechToTextProvider(
                id: entry.id,
                displayName: displayName,
                configuration: OpenAISpeechConfiguration(config: providerConfig, apiKey: secret),
                transport: transport
            )

        case .apple:
            if entry.effectiveKind == .textToSpeech {
                guard let factory = platformFactories.makeAppleTextToSpeech else {
                    throw ProviderBuildIssue(
                        providerID: reportID,
                        type: entry.type,
                        kind: .missingFactory,
                        secretRef: reportRef,
                        message: "No Apple Text-to-Speech factory was supplied for \(path)"
                    )
                }
                return try await factory(entry)
            }
            guard let factory = platformFactories.makeAppleSpeech else {
                throw ProviderBuildIssue(
                    providerID: reportID,
                    type: entry.type,
                    kind: .missingFactory,
                    secretRef: reportRef,
                    message: "No Apple Speech factory was supplied for \(path)"
                )
            }
            return try await factory(entry)
        }
    }

    private func missingSecretIssue(
        type: ConfiguredProviderType,
        path: String,
        reportID: ProviderID,
        reportRef: SecretRef?
    ) -> ProviderBuildIssue {
        ProviderBuildIssue(
            providerID: reportID,
            type: type,
            kind: .missingSecret,
            secretRef: reportRef,
            message: "Missing secret for \(path).secretRef"
        )
    }
}

extension ProviderBuildIssue: Error {}
