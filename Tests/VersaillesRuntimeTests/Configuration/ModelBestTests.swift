import Foundation
import Testing
import VersaillesProviders
import VersaillesRuntime

struct ModelBestTests {
    @Test func modelBestPresetRoundTrip() throws {
        var configuration = ProvidersConfiguration()
        var entry = try configuration.addModelBest(model: ProvidersConfiguration.modelBestText)
        #expect(entry.baseURL?.absoluteString == "https://api.modelbest.cn/v1")
        #expect(entry.isModelBestPreset)
        #expect(!entry.capabilities.contains(.imageInput))
        let second = try configuration.addModelBest(model: ProvidersConfiguration.modelBestVision)
        #expect(second.secretRef != entry.secretRef)
        entry.model = second.model
        #expect(entry.capabilities.contains(.imageInput))
        #expect(ConfigurationValidator.validate(entry) == nil)
        let data = try JSONEncoder().encode(entry)
        let saved = try JSONDecoder().decode(ConfiguredProvider.self, from: data)
        #expect(saved == entry)
        entry.model = "unknown"
        #expect(!entry.capabilities.contains(.imageInput))
        entry.capabilities.insert(.imageInput)
        #expect(ConfigurationValidator.validate(entry) != nil)
        entry.model = ProvidersConfiguration.modelBestText
        entry.baseURL = URL(string: "https://example.org/v1")
        #expect(ConfigurationValidator.validate(entry) != nil)
    }
}

@Test func doubaoConfigurationUsesOnlySpeechCredentials() {
    var preset = ConfiguredProvider.doubaoASR()
    #expect(!preset.enabled)
    #expect(preset.functionGroup == .voice)
    #expect(ConfigurationValidator.validate(preset) == nil)
    preset.model = "unrecognized"
    #expect(ConfigurationValidator.validate(preset) != nil)
    preset = .doubaoASR()
    preset.baseURL = URL(string: "https://example.org")
    #expect(ConfigurationValidator.validate(preset) != nil)
}
