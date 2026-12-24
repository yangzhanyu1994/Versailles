import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime

extension ShellModel {
    var providerSections: [ProviderGroupSection] { configuration.groupedForUI() }

    func orderedProviders(moving id: ProviderID, to index: Int) -> ProvidersConfiguration {
        var copy = configuration
        copy.move(providerID: id, toIndex: index)
        return copy
    }

    var newProviderChoices: [NewProvider] {
        NewProvider.allCases.filter { kind in
            if kind == .openCode { return !configuration.missingUses(of: .openCode).isEmpty }
            guard kind == .chatGPT || kind == .claudeCode else { return true }
            let type = kind.preset?.type
            return !configuration.providers.contains { $0.type == type }
        }
    }

    func newProvider(_ kind: NewProvider, title: String, address: String, name: String) throws -> ConfiguredProvider {
        var copy = configuration
        switch kind {
        case .claudeCode: return try copy.addClaudeCodeSubscription(model: name)
        case .chatGPT: return try copy.addChatGPTSubscription(model: name)
        case .openCode: return configuration.entry(turningOn: .text, of: .openCode, model: name)
        case .quebraGalho: return try copy.addQuebraGalho(model: name)
        case .quebraGalhoAnthropic: return try copy.addQuebraGalhoAnthropic(model: name)
        case .modelBest: return try copy.addModelBest(model: name)
        case .deepSeek: return try copy.addDeepSeek(model: name)
        case .openAI, .anthropic:
            guard let url = URL(string: address) else { throw VersaillesError.invalidInput("invalid base URL") }
            if kind == .openAI {
                return try copy.addOpenAICompatible(displayName: title, baseURL: url, model: name)
            }
            return try copy.addAnthropicCompatible(displayName: title, baseURL: url, model: name)
        }
    }

    func checkProvider(_ entry: ConfiguredProvider) async {
        if entry.type == .jev, entry.sharedKeyService == nil {
            await test(entry)
            return
        }
        let report = await flow.testProviderConnection(providerID: entry.id, in: configuration)
        if entry.type == .chatGPTSubscription { await chatGPT.load() }
        await presentConnectionReport(report)
    }

    func checkJevWithRealCall(_ entry: ConfiguredProvider) async {
        guard entry.needsPaidTest, entry.enabled else { return }
        let report = await flow.testProviderWithRealCall(providerID: entry.id, in: configuration)
        await presentConnectionReport(report)
    }

    func fetchModelList(_ entry: ConfiguredProvider, key: Secret?) async -> ModelListResult? {
        if entry.type == .chatGPTSubscription {
            let tester = ProviderConnectionTester(secretStore: secrets, transport: modelTransport)
            let result = await tester.listModels(for: entry)
            await chatGPT.load()
            return result
        }
        if entry.sharedKeyService == .openCode {
            return await openCodeTester(for: entry, key: key).listModels(for: entry)
        }
        if key == nil, configuration.providers.contains(where: { $0.id == entry.id && $0.baseURL == entry.baseURL }) {
            return await flow.listProviderModels(providerID: entry.id, in: configuration)
        }
        // A second use of a service reads the key saved for the first, at the same host.
        if key == nil, entry.sharedKeyService != nil, configuration.mayUseSavedKey(entry) {
            return await ProviderConnectionTester(secretStore: secrets, transport: modelTransport).listModels(for: entry)
        }
        // A new endpoint has no right to a previously stored credential.
        let store = DraftSecret(reference: entry.secretRef, value: key)
        return await ProviderConnectionTester(secretStore: store, transport: modelTransport).listModels(for: entry)
    }
}

struct DraftSecret: SecretStore {
    let reference: SecretRef?
    let value: Secret?
    func secret(for ref: SecretRef) async throws -> Secret? { reference == ref ? value : nil }
    func setSecret(_ secret: Secret, for ref: SecretRef) async throws { throw VersaillesError.unsupported("read only") }
    func removeSecret(for ref: SecretRef) async throws { throw VersaillesError.unsupported("read only") }
}
