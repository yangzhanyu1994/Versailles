import Foundation
import SwiftUI
import VersaillesRuntime

/// User-facing strings for "Reduzir ruído", following the system language.
struct ReduceNoiseCopy: Equatable, Sendable {
    let title: String
    let detail: String

    init(preferredLanguages: [String] = Locale.preferredLanguages) {
        title = appText("Reduzir ruído", "Reduce noise", chinese: "降噪", preferredLanguages: preferredLanguages)
        detail = appText("Ajuda em lugar barulhento. Enquanto estiver ligado, outros apps podem receber o som do microfone bem mais baixo.",
                         "Helps in noisy places. While it's on, other apps may get a much quieter microphone.",
                         chinese: "在嘈杂环境中有帮助。开启期间，其他应用收到的麦克风声音可能会明显变小。",
                         preferredLanguages: preferredLanguages)
    }
}

/// User-facing strings for "Abaixar o som enquanto você fala", following the system language.
struct LowerSoundCopy: Equatable, Sendable {
    let title: String
    let detail: String

    init(separatesVoice: Bool, preferredLanguages: [String] = Locale.preferredLanguages) {
        title = appText("Abaixar o som enquanto você fala", "Lower the sound while you speak", chinese: "说话时降低音量", preferredLanguages: preferredLanguages)
        detail = separatesVoice
            ? appText("Não precisa: o Versailles já separa a sua voz da música.",
                      "No need: Versailles already separates your voice from the music.",
                      chinese: "不必开启：Versailles 已经能把你的声音和音乐分开。",
                      preferredLanguages: preferredLanguages)
            : appText("Ajuda o Versailles a ouvir você com música. Liberando o som do Mac em Permissões, não precisa.",
                      "Helps Versailles hear you over music. Allow Mac sound in Permissions and you won't need it.",
                      chinese: "帮助 Versailles 在播放音乐时听清你。若已在“权限”中允许 Mac 声音，则不必开启。",
                      preferredLanguages: preferredLanguages)
    }
}

/// Settings row for `ListeningVolume`. Never in the onboarding.
struct LowerSoundRow: View {
    let isOn: Bool
    let separatesVoice: Bool
    var disabled = false
    var preferredLanguages = Locale.preferredLanguages
    let onChange: @MainActor (Bool) -> Void

    var body: some View {
        let copy = LowerSoundCopy(separatesVoice: separatesVoice, preferredLanguages: preferredLanguages)
        SettingSwitchRow(title: copy.title, detail: copy.detail, isOn: isOn, disabled: disabled, onChange: onChange)
    }
}

/// Settings row for the system voice processing of the microphone (`VoiceInputSettings`). Never in the onboarding.
struct ReduceNoiseRow: View {
    let isOn: Bool
    var disabled = false
    var preferredLanguages = Locale.preferredLanguages
    let onChange: @MainActor (Bool) -> Void

    var body: some View {
        let copy = ReduceNoiseCopy(preferredLanguages: preferredLanguages)
        SettingSwitchRow(title: copy.title, detail: copy.detail, isOn: isOn, disabled: disabled, onChange: onChange)
    }
}
