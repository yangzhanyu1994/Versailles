import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

@Suite struct MiniCPMRealtimeSettingsTests {
    @Test func defaultsAndRoundTrip() throws {
        let suite = "Versailles.minicpm.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let loaded = MiniCPMRealtimeSettings.load(from: defaults)
        #expect(loaded.enabled == false)
        #expect(loaded.mode == .omni)
        #expect(loaded.endpoint == MiniCPMRealtimeProtocol.officialEndpoint)
        #expect(loaded.maxSliceNums == 2)
        #expect(loaded.generateAudio == true)

        var settings = loaded
        settings.enabled = true
        settings.mode = .audio
        settings.endpoint = "wss://minicpm.example.test/v1/realtime"
        settings.maxSliceNums = 4
        settings.generateAudio = false
        settings.save(to: defaults)

        let again = MiniCPMRealtimeSettings.load(from: defaults)
        #expect(again.enabled == true)
        #expect(again.mode == .audio)
        #expect(again.endpoint == "wss://minicpm.example.test/v1/realtime")
        #expect(again.maxSliceNums == 4)
        #expect(again.generateAudio == false)
        #expect(MiniCPMRealtimeSettings.secretRef.name == "provider.minicpm-realtime.apiKey")
    }

    @Test func diagnosticDoesNotNeedASecret() throws {
        let suite = "Versailles.minicpm.diag.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        MiniCPMRealtimeSettings.saveDiagnostic("connected sess_fixture", to: defaults)
        #expect(MiniCPMRealtimeSettings.loadDiagnostic(from: defaults) == "connected sess_fixture")
        #expect(!MiniCPMRealtimeSettings.loadDiagnostic(from: defaults).contains("Bearer"))
    }

    @Test func generateAudioDisablesLocalTTS() {
        #expect(MiniCPMSpeechPolicy.localTTSAllowed(generateAudio: true) == false)
        #expect(MiniCPMSpeechPolicy.localTTSAllowed(generateAudio: false) == true)
        #expect(MiniCPMSpeechPolicy.sessionSilentMode(existingSilent: false, generateAudio: true) == true)
        #expect(MiniCPMSpeechPolicy.sessionSilentMode(existingSilent: true, generateAudio: false) == true)
        #expect(MiniCPMSpeechPolicy.sessionSilentMode(existingSilent: false, generateAudio: false) == false)
    }

    @Test func desktopToolReadsTheRequest() {
        #expect(MiniCPMDesktopTools.requestText(from: #"{"request":"open Calculator"}"#) == "open Calculator")
        #expect(MiniCPMDesktopTools.requestText(from: #"{"request":"  "}"#) == nil)
        #expect(MiniCPMDesktopTools.declarations.first?.name == "perform_desktop_request")
    }

    @Test func apiKeyIsStoredBySecretRefNeverInDefaults() async throws {
        let suite = "Versailles.minicpm.key.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var settings = MiniCPMRealtimeSettings()
        settings.enabled = true
        settings.save(to: defaults)
        let store = InMemorySecretStore()
        try await store.setSecret(Secret("fixture-minicpm-key"), for: MiniCPMRealtimeSettings.secretRef)
        #expect(try await store.secret(for: MiniCPMRealtimeSettings.secretRef)?.reveal() == "fixture-minicpm-key")
        let dumped = defaults.dictionaryRepresentation().values.compactMap { $0 as? String }.joined()
        #expect(!dumped.contains("fixture-minicpm-key"))
    }
}
