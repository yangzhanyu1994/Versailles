import Foundation
import Testing
import VersaillesProviders
import VersaillesRuntime

@Test func doubaoTTSPreset() throws {
    var entry = ConfiguredProvider.doubaoTTS()
    #expect(!entry.enabled)
    #expect(entry.effectiveKind == .textToSpeech)
    #expect(entry.secretRef != ConfiguredProvider.doubaoASR().secretRef)
    #expect(ConfigurationValidator.validate(entry) == nil)
    let saved = try JSONDecoder().decode(ConfiguredProvider.self, from: JSONEncoder().encode(entry))
    #expect(saved == entry)
    entry.baseURL = URL(string: "https://example.com")
    #expect(ConfigurationValidator.validate(entry) != nil)
    entry.baseURL = nil
    entry.options["voice"] = ""
    #expect(ConfigurationValidator.validate(entry) != nil)
}
