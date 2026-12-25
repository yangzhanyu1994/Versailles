import Foundation
import VersaillesCore
import VersaillesProviders

/// User-facing function group for a configured provider (plain-language sections in the UI).
public enum ProviderFunctionGroup: String, CaseIterable, Hashable, Codable, Sendable {
    /// Decision providers (Jev, Gemini Decision 2): they make the app work.
    case decision
    /// Text generators used for multi-step requests.
    case text
    /// Spoken input/output (speech-to-text and text-to-speech).
    case voice

    /// Section title, in the system language.
    public var titlePtBR: String {
        switch self {
        case .decision: return appText("Decisão", "Decision", chinese: "决策")
        case .text: return appText("Texto", "Text", chinese: "文本")
        case .voice: return appText("Voz", "Voice", chinese: "语音")
        }
    }

    /// Short plain-language explanation in the person's language.
    public var explanationPtBR: String {
        switch self {
        case .decision:
            return appText("É o que torna o app funcional: entende o pedido, olha a tela e decide o próximo passo.", "It's what makes the app work: it understands the request, looks at the screen, and decides the next step.", chinese: "它让应用真正可用：理解你的请求、查看屏幕并决定下一步。")
        case .text:
            return appText("Gera texto em pedidos de vários passos, como escrever e responder.", "Generates text for requests with several steps, such as writing and replying.", chinese: "为多步骤请求生成文本，例如撰写和回复。")
        case .voice:
            return appText("Transforma fala em texto e texto em fala.", "Turns speech into text and text into speech.", chinese: "把语音转成文字，再把文字转成语音。")
        }
    }

    /// Whether the user must configure at least one provider in this group for the app to work.
    public var isRequired: Bool {
        self == .decision
    }

    /// Display order of the sections (decision, text, voice).
    public static let displayOrder: [ProviderFunctionGroup] = [.decision, .text, .voice]
}

extension ConfiguredProvider {
    /// Function group derived from `effectiveKind`; never persisted separately.
    public var functionGroup: ProviderFunctionGroup {
        switch effectiveKind {
        case .decision:
            return .decision
        case .generator:
            return .text
        case .speechToText, .textToSpeech:
            return .voice
        }
    }

    /// Copy of this entry with a different (editable) model name.
    public func withModel(_ model: String) -> ConfiguredProvider {
        var copy = self
        copy.model = model
        return copy
    }
}

/// Role of a provider inside its group: the first entry is the primary, the others are reserves.
public enum ProviderOrderRole: String, Hashable, Codable, Sendable {
    case primary
    case reserve
}

/// One provider inside a function group, already ordered for display.
public struct ProviderOrderEntry: Hashable, Sendable {
    public var provider: ConfiguredProvider
    /// Zero-based position inside the group (0 is the primary).
    public var indexInGroup: Int

    public init(provider: ConfiguredProvider, indexInGroup: Int) {
        self.provider = provider
        self.indexInGroup = indexInGroup
    }

    /// `.primary` for the first entry of the group, `.reserve` for every later one.
    public var role: ProviderOrderRole {
        indexInGroup == 0 ? .primary : .reserve
    }

    /// True when this is the group's primary provider.
    public var isPrimary: Bool {
        role == .primary
    }
}

/// View-ready section for one function group: texts plus the ordered entries.
public struct ProviderGroupSection: Hashable, Sendable {
    public var group: ProviderFunctionGroup
    public var title: String
    public var explanation: String
    public var isRequired: Bool
    public var entries: [ProviderOrderEntry]

    public init(
        group: ProviderFunctionGroup,
        title: String,
        explanation: String,
        isRequired: Bool,
        entries: [ProviderOrderEntry]
    ) {
        self.group = group
        self.title = title
        self.explanation = explanation
        self.isRequired = isRequired
        self.entries = entries
    }
}

public extension ProvidersConfiguration {
    static var modelBestEndpoint: String { "https://api.modelbest.cn/v1" }
    static var modelBestText: String { "MiniCPM5-15B-A2.5B" }
    static var modelBestVision: String { "MiniCPM-V-4.7-1B" }

    @discardableResult
    mutating func addModelBest(model: String) throws -> ConfiguredProvider {
        guard let url = URL(string: Self.modelBestEndpoint) else {
            throw VersaillesError.invalidInput("invalid ModelBest endpoint")
        }
        var entry = try Self.makeCompatibleEntry(
            type: .openAICompatible, displayName: "ModelBest", baseURL: url,
            model: model, secretRef: nil, in: self
        )
        entry.options["preset"] = "modelbest"
        entry.refreshPresetCapabilities()
        entry.options["includeStreamUsage"] = "false"
        return try add(entry)
    }

    static var deepSeekEndpoint: String { "https://api.deepseek.com" }

    @discardableResult
    mutating func addDeepSeek(model: String) throws -> ConfiguredProvider {
        guard let url = URL(string: Self.deepSeekEndpoint) else {
            throw VersaillesError.invalidInput("invalid DeepSeek endpoint")
        }
        var entry = try Self.makeCompatibleEntry(
            type: .openAICompatible, displayName: "DeepSeek", baseURL: url,
            model: model, secretRef: nil, in: self
        )
        entry.options["preset"] = "deepseek"
        entry.refreshPresetCapabilities()
        entry.options["includeStreamUsage"] = "false"
        return try add(entry)
    }

    /// The three UI sections in display order. Inside each group, entries are ordered by
    /// descending internal `priority` (ties keep the current array order): index 0 is the
    /// primary provider and every later entry is a reserve used when the primary fails.
    func groupedForUI() -> [ProviderGroupSection] {
        ProviderFunctionGroup.displayOrder.map { group in
            let indexed = providers.enumerated()
                .filter { $0.element.functionGroup == group }
                .sorted { left, right in
                    if left.element.priority != right.element.priority {
                        return left.element.priority > right.element.priority
                    }
                    return left.offset < right.offset
                }
            let entries = indexed.enumerated().map { position, pair in
                ProviderOrderEntry(provider: pair.element, indexInGroup: position)
            }
            return ProviderGroupSection(
                group: group,
                title: group.titlePtBR,
                explanation: group.explanationPtBR,
                isRequired: group.isRequired,
                entries: entries
            )
        }
    }

    /// Moves a provider to `toIndex` inside its own function group (0 = primary), then
    /// rewrites the group's internal priorities so the new order is the routing order.
    /// Other groups keep their priorities untouched. Out-of-range indices are clamped;
    /// an unknown provider id is a no-op.
    mutating func move(providerID: ProviderID, toIndex: Int) {
        guard let movingIndex = providers.firstIndex(where: { $0.id == providerID }) else {
            return
        }
        let group = providers[movingIndex].functionGroup
        var groupEntries = providers.enumerated()
            .filter { $0.element.functionGroup == group }
            .sorted { left, right in
                if left.element.priority != right.element.priority {
                    return left.element.priority > right.element.priority
                }
                return left.offset < right.offset
            }
            .map(\.element)
        guard groupEntries.count > 1,
              let fromPosition = groupEntries.firstIndex(where: { $0.id == providerID }) else {
            return
        }
        let clampedTarget = min(max(toIndex, 0), groupEntries.count - 1)
        guard clampedTarget != fromPosition else { return }

        let moving = groupEntries.remove(at: fromPosition)
        groupEntries.insert(moving, at: clampedTarget)

        // Reassign distinct descending priorities anchored at the group's current maximum,
        // so display order, persisted order and registry routing all agree afterwards.
        let anchor = max(groupEntries.map(\.priority).max() ?? 0, groupEntries.count)
        var reassigned: [ProviderID: Int] = [:]
        for (position, entry) in groupEntries.enumerated() {
            reassigned[entry.id] = anchor - position
        }
        for index in providers.indices where providers[index].functionGroup == group {
            if let newPriority = reassigned[providers[index].id] {
                providers[index].priority = newPriority
            }
        }
    }

    /// Removes the first provider with `providerID`. Returns false when none matches.
    /// Secrets in the `SecretStore` are deliberately not touched here.
    @discardableResult
    mutating func remove(providerID: ProviderID) -> Bool {
        guard let index = providers.firstIndex(where: { $0.id == providerID }) else {
            return false
        }
        providers.remove(at: index)
        return true
    }

    /// Appends an already-built provider after validating it. Duplicate `(kind, id)`
    /// pairs are rejected. Error messages never echo field values.
    @discardableResult
    mutating func add(_ provider: ConfiguredProvider) throws -> ConfiguredProvider {
        if let issue = ConfigurationValidator.validate(provider, path: "provider") {
            throw VersaillesError.invalidInput(issue)
        }
        let key = "\(provider.effectiveKind.rawValue):\(provider.id.rawValue)"
        let isDuplicate = providers.contains {
            "\($0.effectiveKind.rawValue):\($0.id.rawValue)" == key
        }
        guard !isDuplicate else {
            throw VersaillesError.invalidInput("Duplicate provider id in the same group")
        }
        providers.append(provider)
        return provider
    }

    /// Adds a user-defined OpenAI-compatible text generator (name, base URL, model) and
    /// returns the stored entry. The raw key is never accepted here: only the returned
    /// `secretRef` (default `provider.<id>.apiKey`) goes to the `SecretStore`.
    @discardableResult
    mutating func addOpenAICompatible(
        displayName: String,
        baseURL: URL,
        model: String,
        secretRef: SecretRef? = nil
    ) throws -> ConfiguredProvider {
        let entry = try Self.makeCompatibleEntry(
            type: .openAICompatible,
            displayName: displayName,
            baseURL: baseURL,
            model: model,
            secretRef: secretRef,
            in: self
        )
        return try add(entry)
    }

    /// Adds a user-defined Anthropic-compatible text generator (name, base URL, model),
    /// served by the existing `AnthropicGenerator`. Same secret rule as the OpenAI variant.
    @discardableResult
    mutating func addAnthropicCompatible(
        displayName: String,
        baseURL: URL,
        model: String,
        secretRef: SecretRef? = nil
    ) throws -> ConfiguredProvider {
        let entry = try Self.makeCompatibleEntry(
            type: .anthropic,
            displayName: displayName,
            baseURL: baseURL,
            model: model,
            secretRef: secretRef,
            in: self
        )
        return try add(entry)
    }

    /// Adds the ready-made "QuebraGalho" option (OpenAI-compatible chat completions at
    /// `https://api.quebragalho.dev/v1`, Texto group). The model defaults to a public
    /// catalog id and stays editable / replaceable from `GET /models`.
    @discardableResult
    mutating func addQuebraGalho(model: String = "muse-ember-1.1") throws -> ConfiguredProvider {
        let preset = ConfiguredProvider.quebraGalho(
            model: model,
            priority: Self.nextReservePriority(in: .text, configuration: self)
        )
        var entry = preset
        entry.id = Self.uniqueID(base: preset.id.rawValue, in: self)
        if entry.id != preset.id, entry.secretRef != nil {
            entry.secretRef = SecretRef(name: "provider.\(entry.id.rawValue).apiKey")
        }
        return try add(entry)
    }

    /// Adds the ready-made "QuebraGalho" option in Anthropic format
    /// (`https://api.quebragalho.dev`, `/v1/messages`), also in the Texto group.
    @discardableResult
    mutating func addQuebraGalhoAnthropic(model: String = "muse-ember-1.1") throws -> ConfiguredProvider {
        let preset = ConfiguredProvider.quebraGalhoAnthropic(
            model: model,
            priority: Self.nextReservePriority(in: .text, configuration: self)
        )
        var entry = preset
        entry.id = Self.uniqueID(base: preset.id.rawValue, in: self)
        if entry.id != preset.id, entry.secretRef != nil {
            entry.secretRef = SecretRef(name: "provider.\(entry.id.rawValue).apiKey")
        }
        return try add(entry)
    }

    /// Adds the person's own ChatGPT plan (Texto group) as the last reserve. There is one ChatGPT
    /// account per app, so a second entry is refused.
    @discardableResult
    mutating func addChatGPTSubscription(
        model: String = ConfiguredProvider.defaultChatGPTModel
    ) throws -> ConfiguredProvider {
        try add(.chatGPTSubscription(
            model: model,
            priority: Self.nextReservePriority(in: .text, configuration: self)
        ))
    }

    /// Adds the person's own Claude plan, through their Claude Code (Texto group), as the last reserve. There is
    /// one Claude Code per Mac, so a second entry is refused. It only runs after the risk notice is accepted
    /// (`ClaudeCodeRiskConsent`).
    @discardableResult
    mutating func addClaudeCodeSubscription(
        model: String = ConfiguredProvider.defaultClaudeCodeModel
    ) throws -> ConfiguredProvider {
        try add(.claudeCodeSubscription(
            model: model,
            priority: Self.nextReservePriority(in: .text, configuration: self)
        ))
    }

    /// Lowest priority of a group minus ten (the new entry becomes the last reserve),
    /// or a sane default when the group is empty.
    static func nextReservePriority(in group: ProviderFunctionGroup, configuration: ProvidersConfiguration) -> Int {
        let priorities = configuration.providers
            .filter { $0.functionGroup == group }
            .map(\.priority)
        guard let lowest = priorities.min() else {
            return group == .text ? 90 : 10
        }
        return lowest - 10
    }

    /// Builds a compatible entry with a unique slug id derived from the display name.
    private static func makeCompatibleEntry(
        type: ConfiguredProviderType,
        displayName: String,
        baseURL: URL,
        model: String,
        secretRef: SecretRef?,
        in configuration: ProvidersConfiguration
    ) throws -> ConfiguredProvider {
        let trimmedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw VersaillesError.invalidInput("provider.displayName must not be empty")
        }
        let base = slug(from: trimmedName)
        // A new address never starts on a key saved for another one.
        let id = uniqueID(base: base, in: configuration, avoidingSavedKeys: secretRef == nil)
        let priority = nextReservePriority(in: .text, configuration: configuration)
        let resolvedRef = secretRef ?? SecretRef(name: "provider.\(id.rawValue).apiKey")
        switch type {
        case .openAICompatible:
            return ConfiguredProvider.openAICompatible(
                id: id,
                displayName: trimmedName,
                baseURL: baseURL,
                model: model,
                secretRef: resolvedRef,
                priority: priority,
                enabled: true
            )
        case .anthropic:
            return ConfiguredProvider.anthropicCompatible(
                id: id,
                displayName: trimmedName,
                baseURL: baseURL,
                model: model,
                secretRef: resolvedRef,
                priority: priority,
                enabled: true
            )
        default:
            throw VersaillesError.invalidInput("provider.type must be a compatible generator type")
        }
    }

    /// Lowercase `[a-z-]` slug for a display name; falls back to "provider".
    /// Digits are dropped on purpose: generated ids feed the default key reference
    /// (`provider.<id>.apiKey`), and a digit anywhere in that mixed-case token trips
    /// the existing high-entropy secret heuristic on save. Letters-only segments
    /// (lowercase id + the fixed ".apiKey" suffix) never do.
    static func slug(from name: String) -> String {
        var slug = ""
        var lastWasSeparator = true // also trims leading separators
        for scalar in name.lowercased().unicodeScalars {
            let isLetter = (0x61...0x7A).contains(scalar.value)
            if isLetter {
                slug.unicodeScalars.append(scalar)
                lastWasSeparator = false
            } else if !slug.isEmpty, !lastWasSeparator {
                slug.append("-")
                lastWasSeparator = true
            }
        }
        while slug.hasSuffix("-") { slug.removeLast() }
        let candidate = slug.isEmpty ? "provider" : slug
        // Generated ids feed the default key reference `provider.<id>.apiKey`,
        // whose `<id>` segment accepts at most 47 characters. Longer names are
        // shortened stably to prefix + short letters-only hash of the full slug,
        // so distinct long names sharing that prefix still get distinct ids
        // (letters only: digits would trip the secret heuristics on the ref).
        guard candidate.count > Self.maxGeneratedIDLength else { return candidate }
        var prefix = String(candidate.prefix(Self.maxGeneratedIDLength - 8))
        while prefix.hasSuffix("-") { prefix.removeLast() }
        if prefix.isEmpty { prefix = "provider" }
        return "\(prefix)-\(Self.lettersOnlyHash(of: candidate))"
    }

    /// Maximum length of a generated provider id: the generated-secret-ref
    /// pattern (`provider.<id>.apiKey`) allows a 47-character id segment.
    static let maxGeneratedIDLength = 47

    /// Stable FNV-1a 32-bit hash of `text`, encoded as 7 base-26 letters.
    static func lettersOnlyHash(of text: String) -> String {
        var hash: UInt32 = 0x811C9DC5
        for byte in text.utf8 {
            hash ^= UInt32(byte)
            hash &*= 0x01000193
        }
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz")
        var value = hash
        var encoded = ""
        for _ in 0..<7 {
            encoded = String(alphabet[Int(value % 26)]) + encoded
            value /= 26
        }
        return encoded
    }

    /// Letter suffix for the n-th duplicate: 1 -> "b", 2 -> "c", ..., 25 -> "z", 26 -> "ba".
    static func letterSuffix(_ n: Int) -> String {
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz")
        var value = n + 1 // 1-based duplicate index -> second entry gets "b"
        var suffix = ""
        repeat {
            suffix = String(alphabet[(value - 1) % 26]) + suffix
            value = (value - 1) / 26
        } while value > 0
        return suffix
    }

    /// First unused id for `base` inside this configuration kind-agnostically:
    /// `base`, `base-b`, `base-c`, … (letter suffixes only; see `slug(from:)`).
    /// `avoidingSavedKeys`: an id whose `provider.<id>.apiKey` some entry already reads is taken too.
    static func uniqueID(
        base: String, in configuration: ProvidersConfiguration, avoidingSavedKeys: Bool = false
    ) -> ProviderID {
        let baseID = ConfigurationValidator.isValidIdentifier(base) ? base : "provider"
        var existing = Set(configuration.providers.map { $0.id.rawValue })
        if avoidingSavedKeys {
            existing.formUnion(configuration.providers.compactMap(\.secretRef?.name).filter {
                $0.hasPrefix("provider.") && $0.hasSuffix(".apiKey")
            }.map { String($0.dropFirst("provider.".count).dropLast(".apiKey".count)) })
        }
        guard existing.contains(baseID) else {
            return ProviderID(rawValue: baseID)
        }
        var counter = 1
        while true {
            let suffix = "-\(letterSuffix(counter))"
            var stem = String(baseID.prefix(max(1, Self.maxGeneratedIDLength - suffix.count)))
            while stem.hasSuffix("-") { stem.removeLast() }
            if stem.isEmpty { stem = "provider" }
            let candidate = "\(stem)\(suffix)"
            if !existing.contains(candidate) {
                return ProviderID(rawValue: candidate)
            }
            counter += 1
        }
    }
}
