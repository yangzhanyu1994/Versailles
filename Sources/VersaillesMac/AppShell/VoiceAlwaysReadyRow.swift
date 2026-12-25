import Foundation
import SwiftUI
import VersaillesRuntime

/// User-facing strings for the Parakeet residency toggle, following the system language.
struct VoiceAlwaysReadyCopy: Equatable, Sendable {
    let title: String
    let detail: String

    init(preferredLanguages: [String] = Locale.preferredLanguages) {
        title = appText("Manter a voz sempre pronta", "Keep voice always ready", chinese: "始终保持语音就绪", preferredLanguages: preferredLanguages)
        detail = appText("Responde mais rápido ao apertar o atalho, mas pode ocupar até 1,3 GB de memória o tempo todo.",
                         "Responds faster when you press the shortcut, but can take up to 1.3 GB of memory all the time.",
                         chinese: "按下快捷键后响应更快，但可能会一直占用最多约 1.3 GB 内存。",
                         preferredLanguages: preferredLanguages)
    }
}

/// Settings row shown right below the Parakeet card when Parakeet is the selected voice.
struct VoiceAlwaysReadyRow: View {
    let keepLoaded: Bool
    let disabled: Bool
    let preferredLanguages: [String]
    let onChange: @MainActor (Bool) -> Void

    init(
        keepLoaded: Bool,
        disabled: Bool = false,
        preferredLanguages: [String] = Locale.preferredLanguages,
        onChange: @escaping @MainActor (Bool) -> Void
    ) {
        self.keepLoaded = keepLoaded
        self.disabled = disabled
        self.preferredLanguages = preferredLanguages
        self.onChange = onChange
    }

    static func isVisible(
        onboarding: Bool,
        selectedEngine: SpeechEngineOption?,
        skippedSteps: Set<OnboardingStep>
    ) -> Bool {
        !onboarding && selectedEngine == .parakeetLocal && !skippedSteps.contains(.voice)
    }

    var body: some View {
        let copy = VoiceAlwaysReadyCopy(preferredLanguages: preferredLanguages)
        SettingSwitchRow(title: copy.title, detail: copy.detail, isOn: keepLoaded, disabled: disabled, onChange: onChange)
    }
}

/// A switch in Settings with its explanation below the title.
struct SettingSwitchRow: View {
    let title: String
    let detail: String
    let isOn: Bool
    let disabled: Bool
    let onChange: @MainActor (Bool) -> Void

    var body: some View {
        HStack(spacing: 12) {
            Toggle(isOn: Binding(get: { isOn }, set: onChange)) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline)
                    Text(detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(SetupSwitch())
            .accessibilityLabel(title)
            .accessibilityHint(Text(detail))
            .disabled(disabled)
            .opacity(disabled ? 0.5 : 1)
            Spacer(minLength: 0)
        }
        .dobraSurface()
    }
}
