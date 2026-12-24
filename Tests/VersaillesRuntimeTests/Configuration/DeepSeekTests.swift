import Testing
import VersaillesProviders
import VersaillesRuntime

@Test func deepSeekTextPreset() throws {
    var configuration = ProvidersConfiguration()
    let first = try configuration.addDeepSeek(model: "example-a")
    let second = try configuration.addDeepSeek(model: "example-b")
    #expect(first.baseURL?.host == "api.deepseek.com")
    #expect(first.capabilities == [.textInput, .textGeneration, .streamingOutput])
    #expect(first.id != second.id)
    #expect(first.secretRef != second.secretRef)
    #expect(configuration.providers.count == 2)
}

@Test func deepSeekSwitchingModelsUpdatesImageSupport() throws {
    var configuration = ProvidersConfiguration()
    var entry = try configuration.addDeepSeek(model: DeepSeekModels.flash)
    #expect(entry.capabilities.contains(.imageInput))
    entry.model = DeepSeekModels.pro
    #expect(!entry.capabilities.contains(.imageInput))
    entry.model = DeepSeekModels.flash
    #expect(entry.capabilities.contains(.imageInput))
}
