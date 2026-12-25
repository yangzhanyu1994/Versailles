import Foundation
import VersaillesCore
import VersaillesProviders

/// Presentation-only readiness for a provider row. Does not change which provider runs.
public enum ProviderRowPresentation: Sendable {
    /// Providers the badge already treats as blocked: a build issue, a signed-out ChatGPT
    /// session, or a Claude Code plan that is not ready.
    public static func unavailableIDs(
        issues: [ProviderBuildIssue],
        chatGPTConnected: Bool,
        chatGPTPending: Bool,
        claudeCodeReady: Bool,
        providers: [ConfiguredProvider]
    ) -> Set<ProviderID> {
        var ids = Set(issues.map(\.providerID))
        for entry in providers {
            if entry.type == .chatGPTSubscription, chatGPTPending || !chatGPTConnected {
                ids.insert(entry.id)
            }
            if entry.type == .claudeCodeSubscription, !claudeCodeReady {
                ids.insert(entry.id)
            }
        }
        return ids
    }

    /// The first enabled, ready provider of the same kind, unless MiniCPM-o 5.5 owns the voice path.
    public static func isActive(
        _ entry: ConfiguredProvider,
        in section: ProviderGroupSection,
        minicpmVoiceActive: Bool,
        unavailableIDs: Set<ProviderID>
    ) -> Bool {
        guard entry.enabled, !unavailableIDs.contains(entry.id) else { return false }
        if section.group == .voice && minicpmVoiceActive { return false }
        return section.entries
            .map(\.provider)
            .first {
                $0.enabled
                    && $0.effectiveKind == entry.effectiveKind
                    && !unavailableIDs.contains($0.id)
            }?
            .id == entry.id
    }
}
