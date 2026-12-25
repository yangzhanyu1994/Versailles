import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore

@Suite("Provider row presentation")
struct ProviderRowPresentationTests {
    @Test func inUseSkipsAnEnabledProviderMissingItsKey() throws {
        let config = ProvidersConfiguration.defaults
        let text = try #require(config.groupedForUI().first { $0.group == .text })
        let anthropic = try #require(text.entries.first { $0.provider.id.rawValue == "anthropic" }?.provider)
        let nextReady = try #require(text.entries.dropFirst().first { $0.provider.enabled }?.provider)
        #expect(anthropic.enabled)
        #expect(anthropic.id != nextReady.id)

        let issues = [
            ProviderBuildIssue(
                providerID: anthropic.id,
                type: anthropic.type,
                kind: .missingSecret,
                secretRef: anthropic.secretRef,
                message: "Missing secret"
            ),
        ]
        let unavailable = ProviderRowPresentation.unavailableIDs(
            issues: issues,
            chatGPTConnected: true,
            chatGPTPending: false,
            claudeCodeReady: true,
            providers: text.entries.map(\.provider)
        )

        #expect(!ProviderRowPresentation.isActive(
            anthropic, in: text, minicpmVoiceActive: false, unavailableIDs: unavailable))
        #expect(ProviderRowPresentation.isActive(
            nextReady, in: text, minicpmVoiceActive: false, unavailableIDs: unavailable))
    }
}
