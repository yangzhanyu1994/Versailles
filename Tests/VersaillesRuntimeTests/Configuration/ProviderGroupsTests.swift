import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport

@Suite("Provider groups and compatible providers")
struct ProviderGroupsTests {
    var fakeKey: String { "qg-sk-TESTSECRET1234567890" }

    @Test func oldProvidersJSONLoadsWithoutLossOrRenumbering() throws {
        // A pre-v2 file exactly as older builds wrote it: priorities carry the order.
        let oldJSON = """
        {
          "version": 1,
          "providers": [
            {
              "id": "jev",
              "type": "jev",
              "displayName": "Jev 1.16",
              "capabilities": ["decisionNoul", "decisionChoice", "decisionScore", "decisionBox", "textInput", "imageInput"],
              "priority": 100,
              "enabled": true,
              "baseURL": "https://api.typesafe.ai/v1",
              "model": "jev-1.16.0",
              "secretRef": "provider.jev.apiKey",
              "limits": {"timeoutSeconds": 10}
            },
            {
              "id": "openai",
              "type": "openAICompatible",
              "displayName": "OpenAI",
              "capabilities": ["textInput", "imageInput", "textGeneration", "streamingOutput"],
              "priority": 90,
              "enabled": true,
              "baseURL": "https://api.openai.com/v1",
              "model": "gpt-6-luna",
              "secretRef": "provider.openai.apiKey",
              "limits": {"timeoutSeconds": 60}
            }
          ]
        }
        """
        let decoded = try ConfigurationStore.decode(Data(oldJSON.utf8))
        #expect(decoded.version == 1)
        #expect(decoded.providers.count == 2)
        #expect(decoded.providers[0].id.rawValue == "jev")
        #expect(decoded.providers[0].priority == 100)
        #expect(decoded.providers[1].id.rawValue == "openai")
        #expect(decoded.providers[1].priority == 90)

        // Round-trip through the encoder keeps every field.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let redecoded = try ConfigurationStore.decode(try encoder.encode(decoded))
        #expect(redecoded == decoded)
    }

    @Test func groupsDefaultsIntoDecisionTextVoiceWithPrimaryFirst() {
        let sections = ProvidersConfiguration.defaults.groupedForUI()
        #expect(sections.map(\.group) == [.decision, .text, .voice])

        let decision = sections[0]
        #expect(decision.title == appText("Decisão", "Decision", chinese: "决策"))
        #expect(decision.isRequired == true)
        #expect(decision.explanation.contains(appText("torna o app funcional", "makes the app work")))
        #expect(decision.entries.map { $0.provider.id.rawValue } == ["jev", "gemini-decision"])
        #expect(decision.entries[0].role == .primary)
        #expect(decision.entries[0].isPrimary == true)
        #expect(decision.entries[1].role == .reserve)

        let text = sections[1]
        #expect(text.title == appText("Texto", "Text", chinese: "文本"))
        #expect(text.isRequired == false)
        #expect(text.entries.map { $0.provider.id.rawValue } == ["anthropic", "openai", "gemini", "openrouter", "ollama", "lmstudio"])
        #expect(text.entries[0].isPrimary == true)

        let voice = sections[2]
        #expect(voice.title == appText("Voz", "Voice", chinese: "语音"))
        #expect(voice.isRequired == false)
        #expect(voice.entries.map { $0.provider.id.rawValue } == ["apple-speech"])
    }

    @Test func moveReordersWithinGroupAndRewritesInternalPriorities() {
        var config = ProvidersConfiguration.defaults
        let textPrioritiesBefore = config.providers.filter { $0.functionGroup == .text }.map(\.priority)

        // Gemini Decision becomes the decision primary.
        config.move(providerID: ProviderID(rawValue: "gemini-decision"), toIndex: 0)
        let decision = config.groupedForUI()[0]
        #expect(decision.entries.map { $0.provider.id.rawValue } == ["gemini-decision", "jev"])
        #expect(decision.entries[0].isPrimary == true)
        #expect(decision.entries[1].role == .reserve)
        #expect(decision.entries[0].provider.priority > decision.entries[1].provider.priority)

        // Other groups untouched by a decision-group move.
        let textPrioritiesAfter = config.providers.filter { $0.functionGroup == .text }.map(\.priority)
        #expect(textPrioritiesAfter == textPrioritiesBefore)

        // Moving inside Texto demotes Anthropic to last reserve.
        config.move(providerID: ProviderID(rawValue: "anthropic"), toIndex: 99)
        let text = config.groupedForUI()[1]
        #expect(text.entries.last?.provider.id.rawValue == "anthropic")
        #expect(text.entries.first?.provider.id.rawValue == "openai")

        // Out-of-range negative index clamps to primary; unknown id is a no-op.
        config.move(providerID: ProviderID(rawValue: "lmstudio"), toIndex: -5)
        #expect(config.groupedForUI()[1].entries.first?.provider.id.rawValue == "lmstudio")
        let snapshot = config
        config.move(providerID: ProviderID(rawValue: "does-not-exist"), toIndex: 0)
        #expect(config == snapshot)
    }

    @Test func addsOpenAICompatibleProvidersThatCoexistAsReserves() throws {
        var config = ProvidersConfiguration.defaults
        let first = try config.addOpenAICompatible(
            displayName: "QuebraGalho",
            baseURL: URL(string: "https://api.quebragalho.dev/v1")!,
            model: "muse-ember-1.1"
        )
        #expect(first.id.rawValue == "quebragalho")
        #expect(first.type == .openAICompatible)
        #expect(first.functionGroup == .text)
        #expect(first.secretRef == SecretRef(name: "provider.quebragalho.apiKey"))

        let second = try config.addOpenAICompatible(
            displayName: "QuebraGalho",
            baseURL: URL(string: "https://api.quebragalho.dev/v1")!,
            model: "kimi-k3.1-pro"
        )
        #expect(second.id.rawValue == "quebragalho-b")
        #expect(second.secretRef == SecretRef(name: "provider.quebragalho-b.apiKey"))

        // New entries land as the last reserves of the Texto group, in add order.
        let textIDs = config.groupedForUI()[1].entries.map { $0.provider.id.rawValue }
        #expect(Array(textIDs.suffix(2)) == ["quebragalho", "quebragalho-b"])

        // The whole configuration still validates and every entry keeps its own key ref.
        try ConfigurationValidator.validate(config)
    }

    @Test func addsAnthropicCompatibleProvider() throws {
        var config = ProvidersConfiguration(providers: [])
        let entry = try config.addAnthropicCompatible(
            displayName: "Meu Gateway",
            baseURL: URL(string: "https://gateway.example.com")!,
            model: "claude-haiku-5-5"
        )
        #expect(entry.id.rawValue == "meu-gateway")
        #expect(entry.type == .anthropic)
        #expect(entry.functionGroup == .text)
        #expect(entry.secretRef == SecretRef(name: "provider.meu-gateway.apiKey"))
        try ConfigurationValidator.validate(config)
    }

    @Test func quebraGalhoPresetsAreReadyMadeAndValid() throws {
        let openAI = ConfiguredProvider.quebraGalho()
        #expect(openAI.baseURL == URL(string: "https://api.quebragalho.dev/v1"))
        #expect(openAI.functionGroup == .text)
        #expect(openAI.model == "muse-ember-1.1")
        #expect(openAI.secretRef == SecretRef(name: "provider.quebragalho.apiKey"))
        #expect(ConfigurationValidator.validate(openAI) == nil)

        let anthropic = ConfiguredProvider.quebraGalhoAnthropic()
        #expect(anthropic.baseURL == URL(string: "https://api.quebragalho.dev"))
        #expect(anthropic.type == .anthropic)
        #expect(anthropic.functionGroup == .text)
        #expect(ConfigurationValidator.validate(anthropic) == nil)

        var config = ProvidersConfiguration.defaults
        let added = try config.addQuebraGalho()
        #expect(added.id.rawValue == "quebragalho")
        #expect(added.baseURL == URL(string: "https://api.quebragalho.dev/v1"))
        let addedAnthropic = try config.addQuebraGalhoAnthropic(model: "claude-haiku-5.5")
        #expect(addedAnthropic.model == "claude-haiku-5.5")
        #expect(addedAnthropic.baseURL == URL(string: "https://api.quebragalho.dev"))
        try ConfigurationValidator.validate(config)
    }

    @Test func longProviderNamesGetStableCollisionFreeIDsThatFitSecretRef() throws {
        // M2: a display name whose slug has 49+ characters used to generate a
        // `secretRef` past the validator regex, so adding always failed.
        var config = ProvidersConfiguration(providers: [])
        let nameASuffixNovo = "provedor-internacional-de-pagamentos-alfabeta-brasil"
        let nameASuffixGama = "provedor-internacional-de-pagamentos-gamadelta-brasil"
        #expect(nameASuffixNovo.count > 47)
        #expect(nameASuffixGama.count > 47)

        let first = try config.addOpenAICompatible(
            displayName: nameASuffixNovo,
            baseURL: URL(string: "https://api.quebragalho.dev/v1")!,
            model: "muse-ember-1.1"
        )
        #expect(first.id.rawValue.count <= 47)
        #expect(first.secretRef == SecretRef(name: "provider.\(first.id.rawValue).apiKey"))
        #expect(ConfigurationValidator.isValidSecretRef(first.secretRef!) == true)
        #expect(ConfigurationValidator.validate(first) == nil)

        // Same long prefix, different tail: the hash suffix keeps ids distinct
        // and stable (adding either name again in a fresh config reproduces it).
        let other = try config.addOpenAICompatible(
            displayName: nameASuffixGama,
            baseURL: URL(string: "https://api.quebragalho.dev/v1")!,
            model: "kimi-k3.1-pro"
        )
        #expect(other.id.rawValue.count <= 47)
        #expect(other.id != first.id)
        #expect(other.secretRef != first.secretRef)

        var fresh = ProvidersConfiguration(providers: [])
        let reproduced = try fresh.addOpenAICompatible(
            displayName: nameASuffixNovo,
            baseURL: URL(string: "https://api.quebragalho.dev/v1")!,
            model: "muse-ember-1.1"
        )
        #expect(reproduced.id == first.id)

        // Re-adding the very same long name still fits the ref limit...
        let duplicate = try config.addOpenAICompatible(
            displayName: nameASuffixNovo,
            baseURL: URL(string: "https://api.quebragalho.dev/v1")!,
            model: "muse-ember-1.1"
        )
        #expect(duplicate.id.rawValue.count <= 47)
        #expect(duplicate.id != first.id)
        #expect(ConfigurationValidator.validate(duplicate) == nil)

        // ...and names at the 49-60 char display range from the review add fine.
        let spaced = try config.addOpenAICompatible(
            displayName: "Gateway Internacional de Pagamentos Pix",
            baseURL: URL(string: "https://api.quebragalho.dev/v1")!,
            model: "muse-ember-1.1"
        )
        #expect(spaced.id.rawValue.count <= 47)
        try ConfigurationValidator.validate(config)
    }

    @Test func removeDeletesOnlyTheNamedProvider() throws {
        var config = ProvidersConfiguration.defaults
        _ = try config.addQuebraGalho()
        #expect(config.remove(providerID: ProviderID(rawValue: "quebragalho")) == true)
        #expect(!config.providers.contains { $0.id.rawValue == "quebragalho" })
        #expect(config.remove(providerID: ProviderID(rawValue: "quebragalho")) == false)
        #expect(config.providers.count == ProvidersConfiguration.defaults.providers.count)
    }

    @Test func removedBuiltInProviderStaysRemovedAfterReloadAndCanBeAddedBack() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("versailles-remove-provider-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigurationStore(fileURL: directory.appendingPathComponent("providers.json"))

        var config = ProvidersConfiguration.defaults
        let removed = config.remove(providerID: ProviderID(rawValue: "ollama"))
        #expect(removed)
        try store.save(config)

        var loaded = try #require(try store.loadIfPresent())
        #expect(!loaded.providers.contains { $0.id.rawValue == "ollama" })
        #expect(loaded.providers.contains { $0.id.rawValue == "jev" })
        #expect(loaded.providers.contains { $0.id.rawValue == "anthropic" })

        try loaded.add(.ollama())
        #expect(loaded.providers.contains { $0.id.rawValue == "ollama" })
    }

    @Test func invalidCompatibleAdditionsAreRejectedWithoutEchoingValues() {
        var config = ProvidersConfiguration(providers: [])
        // Plain HTTP off-loopback must be refused by the same validator as presets.
        #expect(throws: VersaillesError.self) {
            _ = try config.addOpenAICompatible(
                displayName: "Inseguro",
                baseURL: URL(string: "http://api.example.com/v1")!,
                model: "algum-modelo"
            )
        }
        // Empty model must be refused.
        #expect(throws: VersaillesError.self) {
            _ = try config.addOpenAICompatible(
                displayName: "Sem Modelo",
                baseURL: URL(string: "https://api.example.com/v1")!,
                model: ""
            )
        }
        #expect(config.providers.isEmpty)
    }

    @Test func modelIsEditableOnEveryPresetIncludingApple() {
        #expect(ConfiguredProvider.jev(model: "jev-9").model == "jev-9")
        #expect(ConfiguredProvider.geminiDecision(model: "gd-x").model == "gd-x")
        #expect(ConfiguredProvider.appleSpeech(model: "apple-ondevice").model == "apple-ondevice")
        #expect(ConfiguredProvider.appleSpeech().model == "apple-speech")
        #expect(ConfiguredProvider.openAI().withModel("gpt-outro").model == "gpt-outro")
        #expect(ConfigurationValidator.validate(ConfiguredProvider.jev(model: "jev-9")) == nil)
    }

    @Test func savedJSONNeverContainsTheSecretStoreKey() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("versailles-groups-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        var config = ProvidersConfiguration.defaults
        let quebra = try config.addQuebraGalho()
        let secrets = InMemorySecretStore()
        try await secrets.setSecret(Secret(fakeKey), for: quebra.secretRef!)

        let store = ConfigurationStore(fileURL: dir.appendingPathComponent("providers.json"))
        try store.save(config)

        let written = try String(contentsOf: store.fileURL, encoding: .utf8)
        #expect(!written.contains(fakeKey))
        #expect(!written.contains("qg-sk-"))
        #expect(written.contains("provider.quebragalho.apiKey"))

        // And the in-memory encoding used by diagnostics is clean too.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let encoded = String(decoding: try encoder.encode(config), as: UTF8.self)
        #expect(!encoded.contains(fakeKey))
    }
}
