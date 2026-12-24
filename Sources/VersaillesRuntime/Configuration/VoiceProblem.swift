import Foundation
import VersaillesCore

/// Why the voice the person chose cannot be used right now.
///
/// Each case names the one thing to fix, so the pill can say it in a short sentence instead of listing
/// every suspect. `message(preferredLanguages:)` is the sentence (Portuguese when the system language is
/// Portuguese, English otherwise); `logReason` is the fixed token written to the log. Neither carries a key,
/// a path or anything the person said.
public enum VoiceProblem: Error, Hashable, Sendable {
    /// No voice was picked in the onboarding or in Ajustes, or the voice step was skipped.
    case noVoiceChosen
    /// A macOS permission is off. The one to turn on is named.
    case permissionMissing(Permission)
    /// Apple Speech (SpeechAnalyzer) needs macOS 26.
    case appleRequiresNewerMacOS
    /// The system recognizer does not offer this language (BCP-47, for example `pt-BR`).
    case appleLanguageUnsupported(String)
    /// The Apple model for this language is not installed yet.
    case appleModelNotDownloaded(String)
    /// The system refused or failed the download of the model for this language.
    case appleModelDownloadFailed(String)
    /// The local Parakeet model is not downloaded or not ready.
    case parakeetNotReady
    /// The chosen cloud provider has no key (or it could not be read). The provider's display name.
    case providerKeyMissing(String)
    /// The chosen cloud provider is switched off in Provedores. The provider's display name.
    case providerDisabled(String)
    /// Nothing more specific is known. The log line carries what the app does know.
    case preparationFailed

    /// A problem this error already is, or the neutral one for any other failure.
    public static func describing(_ error: any Error) -> VoiceProblem {
        (error as? VoiceProblem) ?? .preparationFailed
    }

    /// Short, fixed token for the log line `voice provider selected=… available=… reason=…`.
    public var logReason: String {
        switch self {
        case .noVoiceChosen: "no-voice-chosen"
        case let .permissionMissing(permission): "permission-missing:\(permission.rawValue)"
        case .appleRequiresNewerMacOS: "apple-needs-macos-26"
        case let .appleLanguageUnsupported(locale): "apple-language-unsupported:\(locale)"
        case let .appleModelNotDownloaded(locale): "apple-model-not-downloaded:\(locale)"
        case let .appleModelDownloadFailed(locale): "apple-model-download-failed:\(locale)"
        case .parakeetNotReady: "parakeet-not-ready"
        case .providerKeyMissing: "provider-key-missing"
        case .providerDisabled: "provider-disabled"
        case .preparationFailed: "preparation-failed"
        }
    }

    /// What the person reads: the problem and what to do, in one or two short sentences.
    /// `appleVoice`: this macOS has the Apple voice, and the choice that needs the model is called "Apple + Parakeet".
    public func message(preferredLanguages: [String] = Locale.preferredLanguages,
                        appleVoice: Bool = SpeechRecommendation.appleVoiceIsHere) -> String {
        let portuguese = SpokenMessages.isPortuguese(preferredLanguages)
        let locale = OnboardingLocale.system(preferredLanguages: preferredLanguages)
        switch self {
        case .noVoiceChosen:
            if locale == .zhHans { return "尚未选择语音引擎，请在设置中选择。" }
            return portuguese
                ? "Nenhuma voz escolhida. Escolha uma em Ajustes."
                : "No voice chosen. Pick one in Settings."
        case let .permissionMissing(permission):
            let name = OnboardingStrings.permissionTitle(permission, locale: locale)
            if locale == .zhHans { return "请在“系统设置”中的“隐私与安全性”里开启“\(name)”权限。" }
            return portuguese
                ? "Falta a permissão de \(name). Ative em Ajustes do Sistema › Privacidade e Segurança."
                : "\(name) permission is off. Turn it on in System Settings › Privacy & Security."
        case .appleRequiresNewerMacOS:
            if locale == .zhHans { return "Apple 语音需要 macOS 26 或更高版本，请在设置中选择其他语音引擎。" }
            return portuguese
                ? "A voz da Apple precisa do macOS 26 ou mais novo. Escolha outra voz em Ajustes."
                : "Apple voice needs macOS 26 or later. Pick another voice in Settings."
        case let .appleLanguageUnsupported(language):
            if locale == .zhHans { return "这台 Mac 的 Apple 语音不支持 \(language)，请在设置中选择其他语音引擎。" }
            return portuguese
                ? "A voz da Apple não oferece \(language) neste Mac. Escolha outra voz em Ajustes."
                : "Apple voice does not offer \(language) on this Mac. Pick another voice in Settings."
        case let .appleModelNotDownloaded(language):
            if locale == .zhHans { return "尚未下载 \(language) 的 Apple 语音模型。请在设置中重新选择 Apple 语音以下载模型。" }
            return portuguese
                ? "O modelo da Apple para \(language) ainda não foi baixado. Escolha a voz da Apple de novo em Ajustes para baixar."
                : "The Apple model for \(language) is not downloaded yet. Pick the Apple voice again in Settings to download it."
        case let .appleModelDownloadFailed(language):
            if locale == .zhHans { return "无法下载 \(language) 的 Apple 语音模型。请检查网络连接，然后在设置中重新选择语音引擎。" }
            return portuguese
                ? "Não consegui baixar o modelo da Apple para \(language). Confira a internet e escolha a voz de novo em Ajustes."
                : "Could not download the Apple model for \(language). Check your connection and pick the voice again in Settings."
        case .parakeetNotReady where appleVoice:
            if locale == .zhHans { return "Apple + Parakeet 需要 Parakeet 模型。请在设置中下载，或选择其他语音引擎。" }
            return portuguese
                ? "“Apple + Parakeet” precisa do modelo Parakeet. Baixe-o em Ajustes ou escolha outra voz."
                : "“Apple + Parakeet” needs the Parakeet model. Download it in Settings or pick another voice."
        case .parakeetNotReady:
            if locale == .zhHans { return "这台 Mac 上的 Parakeet 模型尚未就绪。请在设置中下载，或选择其他语音引擎。" }
            return portuguese
                ? "O modelo Parakeet não está pronto neste Mac. Baixe-o em Ajustes ou escolha outra voz."
                : "The Parakeet model is not ready on this Mac. Download it in Settings or pick another voice."
        case let .providerKeyMissing(provider):
            if locale == .zhHans { return "缺少 \(provider) 的密钥，请在“设置”中的“服务商”里添加。" }
            return portuguese
                ? "Falta a chave do provedor \(provider). Adicione em Ajustes › Provedores."
                : "The \(provider) key is missing. Add it in Settings › Providers."
        case let .providerDisabled(provider):
            if locale == .zhHans { return "\(provider) 已停用，请在“设置”中的“服务商”里启用。" }
            return portuguese
                ? "O provedor \(provider) está desligado. Ative em Ajustes › Provedores."
                : "The \(provider) provider is switched off. Turn it on in Settings › Providers."
        case .preparationFailed:
            if locale == .zhHans { return "无法开始聆听，请重试。" }
            return portuguese
                ? "Não foi possível preparar a escuta. Tente de novo."
                : "Could not get listening ready. Try again."
        }
    }
}
