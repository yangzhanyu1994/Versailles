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
        #expect(MiniCPMDesktopTools.requestText(from: #"{"action":"open Calculator"}"#) == "open Calculator")
        #expect(MiniCPMDesktopTools.requestText(from: #"{"query":"打开计算器"}"#) == "打开计算器")
        #expect(MiniCPMDesktopTools.requestText(from: #"{"arguments":"{\"request\":\"open Calculator\"}"}"#) == "open Calculator")
        #expect(MiniCPMDesktopTools.declarations.first?.name == "perform_desktop_request")
        #expect(MiniCPMDesktopTools.isDesktopTool("run_desktop_action"))
    }

    @Test func desktopToolCallIsAddressedAndNotSetAside() {
        let words = "the weather today"
        let overheard = Transcript(
            id: UUID(), text: words, isFinal: true, locale: "en-US",
            startedAt: Date(timeIntervalSince1970: 0), updatedAt: Date(timeIntervalSince1970: 0),
            providerID: MiniCPMDesktopTools.providerID
        )
        #expect(overheard.origin == .openMicrophone)
        let ignored = FastPathEngine().evaluate(
            transcript: overheard, sessionOpen: true, snapshot: nil, lastActionLine: nil)
        #expect(ignored.reason == .notAddressed)

        let addressed = MiniCPMDesktopTools.addressedTranscript(
            request: words, locale: "en-US", now: Date(timeIntervalSince1970: 0))
        #expect(addressed.origin == .shortcut)
        #expect(addressed.origin != .openMicrophone)
        #expect(addressed.isDeliberate)
        let taken = FastPathEngine().evaluate(
            transcript: addressed, sessionOpen: true, snapshot: nil, lastActionLine: nil)
        #expect(taken.reason != .notAddressed)
        #expect(taken.addressed)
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
