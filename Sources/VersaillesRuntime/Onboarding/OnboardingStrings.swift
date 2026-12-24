import Foundation
import VersaillesCore
import VersaillesPlatform

/// Supported onboarding UI languages.
public enum OnboardingLocale: String, CaseIterable, Hashable, Codable, Sendable {
    case ptBR = "pt-BR"
    case zhHans = "zh-Hans"
    case en = "en"

    /// The language of this Mac, by the rule of `appText`.
    public static func system(preferredLanguages: [String] = Locale.preferredLanguages) -> OnboardingLocale {
        if usesSimplifiedChinese(preferredLanguages) { return .zhHans }
        return preferredLanguages.first?.lowercased().hasPrefix("pt") == true ? .ptBR : .en
    }
}

/// Short, jargon-free localized strings for the onboarding flow (consumed by the UI layer).
public enum OnboardingStrings: Sendable {
    /// macOS Settings pane name matching the host OS version.
    public static func systemProtectionPanelName(for osVersion: OSVersion, locale: OnboardingLocale) -> String {
        if osVersion.major > 27 || (osVersion.major == 27 && osVersion.minor >= 3) {
            switch locale {
            case .ptBR: return "Ignorar Proteção do Sistema e dos Apps"
            case .zhHans: return "覆盖系统与 App 保护"
            case .en: return "System & App Protection Override"
            }
        }
        if osVersion.major == 27 && osVersion.minor <= 2 {
            switch locale {
            case .ptBR: return "Controle de Dispositivo e Acesso a Dados"
            case .zhHans: return "设备控制与数据访问"
            case .en: return "Device Control and Data Access"
            }
        }
        switch locale {
        case .ptBR: return "Acessibilidade"
        case .zhHans: return "辅助功能"
        case .en: return "Accessibility"
        }
    }

    public static func stepTitle(_ step: OnboardingStep, locale: OnboardingLocale) -> String {
        switch (step, locale) {
        case (.welcome, .ptBR): return "Bem-vindo ao Versailles"
        case (.welcome, .zhHans): return "欢迎使用 Versailles"
        case (.welcome, .en): return "Welcome to Versailles"
        case (.permissions, .ptBR): return "Permissões"
        case (.permissions, .zhHans): return "权限"
        case (.permissions, .en): return "Permissions"
        case (.voice, .ptBR): return "Voz"
        case (.voice, .zhHans): return "语音"
        case (.voice, .en): return "Voice"
        case (.providers, .ptBR): return "Provedores e chaves"
        case (.providers, .zhHans): return "服务商与密钥"
        case (.providers, .en): return "Providers and keys"
        case (.shortcutAndDemo, .ptBR): return "Atalho e teste final"
        case (.shortcutAndDemo, .zhHans): return "快捷键与最终测试"
        case (.shortcutAndDemo, .en): return "Shortcut and final test"
        case (.completed, .ptBR): return "Tudo pronto"
        case (.completed, .zhHans): return "设置完成"
        case (.completed, .en): return "All set"
        }
    }

    public static func stepBody(_ step: OnboardingStep, locale: OnboardingLocale) -> String {
        switch (step, locale) {
        case (.welcome, .ptBR):
            return "O Versailles vê a sua tela e age por você. Você interrompe a qualquer hora com Esc×2, voz ou mouse. Antes de apagar algo para sempre, ele pergunta."
        case (.welcome, .zhHans): return "Versailles 会查看屏幕并为你操作。连按两次 Esc、发出语音指令或使用鼠标可随时中断。永久删除前会请你确认。"
        case (.welcome, .en):
            return "Versailles sees your screen and acts for you. Stop anytime with Esc×2, voice, or mouse. It asks before deleting anything permanently."
        case (.permissions, .ptBR):
            return "Ative as permissões nos Ajustes do Sistema. O Versailles nunca aprova nada sozinho e revalida quando você volta ao app."
        case (.permissions, .zhHans): return "请在“系统设置”中开启权限。Versailles 不会自行批准权限，返回应用时会重新检查。"
        case (.permissions, .en):
            return "Enable permissions in System Settings. Versailles never approves anything on its own and rechecks when you return to the app."
        case (.voice, .ptBR):
            return "Escolha como transformar sua fala em texto. Nenhuma opção vem marcada: veja a recomendação para o seu Mac ou pule e use só texto."
        case (.voice, .zhHans): return "选择语音转文字的方式。默认不选中任何选项。你可以查看针对这台 Mac 的建议，也可以跳过并只使用文字。"
        case (.voice, .en):
            return "Choose how to turn your speech into text. Nothing is preselected: check the recommendation for your Mac, or skip and use text only."
        case (.providers, .ptBR):
            return "Para entender pedidos, o Versailles precisa de uma chave de decisão: Jev, Gemini, OpenCode ou QuebraGalho. Sem ela, só comandos simples funcionam. Texto e voz são opcionais."
        case (.providers, .zhHans): return "Versailles 需要 Jev、Gemini、OpenCode 或 QuebraGalho 的决策密钥来理解复杂请求。没有密钥时只能执行简单指令。文本和语音服务均为可选。"
        case (.providers, .en):
            return "To understand requests, Versailles needs a decision key: Jev, Gemini, OpenCode, or QuebraGalho. Without one, only simple commands work. Text and voice are optional."
        case (.shortcutAndDemo, .ptBR):
            return "Defina o atalho global e faça um teste seguro, como \"abre a Calculadora\". Segure o atalho para falar; um toque rápido abre o campo para digitar."
        case (.shortcutAndDemo, .zhHans): return "设置全局快捷键，然后试试“打开计算器”。按住快捷键说话，轻按一下即可输入文字。"
        case (.shortcutAndDemo, .en):
            return "Set your global shortcut and run a safe test, like \"open Calculator\". Hold the shortcut to speak; a quick tap opens the field to type."
        case (.completed, .ptBR):
            return "Configuração concluída. Segure o atalho e fale, ou toque nele para digitar."
        case (.completed, .zhHans): return "设置已完成。按住快捷键说话，或轻按一下输入文字。"
        case (.completed, .en):
            return "Setup complete. Hold your shortcut and speak, or tap it to type."
        }
    }

    public static func primaryActionLabel(_ step: OnboardingStep, locale: OnboardingLocale) -> String {
        switch (step, locale) {
        case (.welcome, .ptBR): return "Começar"
        case (.welcome, .zhHans): return "开始设置"
        case (.welcome, .en): return "Get Started"
        case (.permissions, .ptBR): return "Continuar"
        case (.permissions, .zhHans): return "继续"
        case (.permissions, .en): return "Continue"
        case (.voice, .ptBR): return "Salvar voz"
        case (.voice, .zhHans): return "保存语音设置"
        case (.voice, .en): return "Save Voice"
        case (.providers, .ptBR): return "Continuar"
        case (.providers, .zhHans): return "继续"
        case (.providers, .en): return "Continue"
        case (.shortcutAndDemo, .ptBR): return "Concluir"
        case (.shortcutAndDemo, .zhHans): return "完成"
        case (.shortcutAndDemo, .en): return "Finish"
        case (.completed, .ptBR): return "Abrir Versailles"
        case (.completed, .zhHans): return "打开 Versailles"
        case (.completed, .en): return "Open Versailles"
        }
    }

    public static func skipActionLabel(_ step: OnboardingStep, locale: OnboardingLocale) -> String? {
        switch (step, locale) {
        case (.voice, .ptBR): return "Pular por enquanto"
        case (.voice, .zhHans): return "暂时跳过"
        case (.voice, .en): return "Skip for Now"
        case (.providers, .ptBR): return "Usar só modo local"
        case (.providers, .zhHans): return "仅使用本地模式"
        case (.providers, .en): return "Use Local-Only Mode"
        case (.shortcutAndDemo, .ptBR): return "Pular teste"
        case (.shortcutAndDemo, .zhHans): return "跳过测试"
        case (.shortcutAndDemo, .en): return "Skip Test"
        default: return nil
        }
    }

    /// The name macOS gives the permission, for any sentence that mentions it: written here only.
    public static func permissionName(_ permission: Permission, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        permissionTitle(permission, locale: .system(preferredLanguages: preferredLanguages))
    }

    /// The name in the list of Privacy & Security, as macOS writes it in each language.
    public static func permissionTitle(_ permission: Permission, locale: OnboardingLocale) -> String {
        switch (permission, locale) {
        case (.accessibility, .ptBR): return "Acessibilidade"
        case (.accessibility, .zhHans): return "辅助功能"
        case (.accessibility, .en): return "Accessibility"
        case (.screenRecording, .ptBR): return "Gravação do Áudio do Sistema e da Tela"
        case (.screenRecording, .zhHans): return "屏幕与系统音频录制"
        case (.screenRecording, .en): return "Screen & System Audio Recording"
        case (.inputMonitoring, .ptBR): return "Monitoração de Entrada"
        case (.inputMonitoring, .zhHans): return "输入监控"
        case (.inputMonitoring, .en): return "Input Monitoring"
        case (.microphone, .ptBR): return "Microfone"
        case (.microphone, .zhHans): return "麦克风"
        case (.microphone, .en): return "Microphone"
        case (.speechRecognition, .ptBR): return "Reconhecimento de Fala"
        case (.speechRecognition, .zhHans): return "语音识别"
        case (.speechRecognition, .en): return "Speech Recognition"
        }
    }

    public static func permissionReason(_ permission: Permission, locale: OnboardingLocale) -> String {
        switch (permission, locale) {
        case (.accessibility, .ptBR): return "Lê botões e campos da janela atual e executa cliques seguros."
        case (.accessibility, .zhHans): return "读取当前窗口中的按钮和输入框，并执行安全的点击操作。"
        case (.accessibility, .en): return "Reads buttons and fields in the active window and performs safe clicks."
        case (.screenRecording, .ptBR): return "Vê a tela quando um comando precisa de contexto visual e ouve você melhor com música tocando no Mac."
        case (.screenRecording, .zhHans): return "在指令需要时查看屏幕，并在 Mac 播放音乐时更清楚地听到你的声音。"
        case (.screenRecording, .en): return "Sees the screen when a command needs visual context, and hears you better while music plays on your Mac."
        case (.inputMonitoring, .ptBR): return "Detecta Esc×2, mouse e teclado para parar na hora."
        case (.inputMonitoring, .zhHans): return "检测连续两次按下 Esc、鼠标和键盘操作，以便立即中断任务。"
        case (.inputMonitoring, .en): return "Detects Esc×2, mouse, and keyboard so you can stop immediately."
        case (.microphone, .ptBR): return "Ouve seus comandos de voz quando você aciona o app."
        case (.microphone, .zhHans): return "唤起应用后接收你的语音指令。"
        case (.microphone, .en): return "Listens to your voice commands when you invoke the app."
        case (.speechRecognition, .ptBR): return "Transcreve sua fala no próprio Mac, sem enviar áudio."
        case (.speechRecognition, .zhHans): return "在本机转写语音，不上传音频。"
        case (.speechRecognition, .en): return "Transcribes your speech on-device without uploading audio."
        }
    }

    public static func permissionPanelName(
        _ permission: Permission,
        osVersion: OSVersion,
        locale: OnboardingLocale
    ) -> String {
        switch permission {
        case .accessibility:
            return systemProtectionPanelName(for: osVersion, locale: locale)
        case .screenRecording:
            if osVersion.major > 27 || (osVersion.major == 27 && osVersion.minor >= 3) {
                return systemProtectionPanelName(for: osVersion, locale: locale)
            }
            return permissionTitle(.screenRecording, locale: locale)
        case .inputMonitoring:
            if osVersion.major > 27 || (osVersion.major == 27 && osVersion.minor >= 3) {
                return systemProtectionPanelName(for: osVersion, locale: locale)
            }
            return permissionTitle(.inputMonitoring, locale: locale)
        case .microphone, .speechRecognition:
            return permissionTitle(permission, locale: locale)
        }
    }

    public static func openSettingsLabel(locale: OnboardingLocale) -> String {
        switch locale {
        case .ptBR: return "Abrir Ajustes"
        case .zhHans: return "打开系统设置"
        case .en: return "Open Settings"
        }
    }

    /// Label of the explicit paid Jev check (also exposed by `ProviderConnectionTester`).
    public static func testConnectionWithRealCallLabel(locale: OnboardingLocale) -> String {
        switch locale {
        case .ptBR: return "Testar com chamada real (pode custar centavos)"
        case .zhHans: return "实际调用测试（可能产生少量费用）"
        case .en: return "Test with a Real Call (May Cost a Few Cents)"
        }
    }

    public static func testConnectionLabel(locale: OnboardingLocale) -> String {
        switch locale {
        case .ptBR: return "Testar conexão"
        case .zhHans: return "测试连接"
        case .en: return "Test Connection"
        }
    }

    public static func demoCommand(locale: OnboardingLocale) -> String {
        switch locale {
        case .ptBR: return "abre a Calculadora"
        case .zhHans: return "打开计算器"
        case .en: return "open Calculator"
        }
    }

    public static func comingSoonBadge(locale: OnboardingLocale) -> String {
        switch locale {
        case .ptBR: return "em breve"
        case .zhHans: return "即将推出"
        case .en: return "coming soon"
        }
    }

    public static func recommendedBadge(locale: OnboardingLocale) -> String {
        switch locale {
        case .ptBR: return "recomendado para o seu Mac"
        case .zhHans: return "适合这台 Mac"
        case .en: return "recommended for your Mac"
        }
    }

    public static func unavailableBadge(locale: OnboardingLocale) -> String {
        switch locale {
        case .ptBR: return "indisponível"
        case .zhHans: return "不可用"
        case .en: return "unavailable"
        }
    }

    public static func speechNoDefaultNotice(locale: OnboardingLocale) -> String {
        switch locale {
        case .ptBR:
            return "Nenhuma voz vem selecionada. A recomendação considera o chip, a memória e a versão do macOS deste Mac."
        case .zhHans: return "默认不选择语音引擎。推荐依据是这台 Mac 的芯片、内存和 macOS 版本。"
        case .en:
            return "No voice is preselected. The recommendation checks your Mac's chip, memory, and macOS version."
        }
    }

    public static func appleSpeechUnavailableNote(locale: OnboardingLocale) -> String {
        switch locale {
        case .ptBR: return "Exige macOS 26 ou mais novo."
        case .zhHans: return "需要 macOS 26 或更高版本。"
        case .en: return "Requires macOS 26 or newer."
        }
    }

    public static func speechRecommendationReason(
        recommended: SpeechEngineOption,
        chip: String,
        osVersion: OSVersion,
        supportsAppleSpeech: Bool,
        isAppleSiliconWithANE: Bool,
        supportsParakeet: Bool,
        roundedGB: Int,
        formattedInstalledSize: String?,
        locale: OnboardingLocale
    ) -> String {
        switch recommended {
        case .parakeetLocal:
            if let formattedInstalledSize {
                if supportsAppleSpeech {
                    return locale == .zhHans ? "这台 Mac 配备 \(chip) 和 \(roundedGB) GB 内存，可流畅运行 Apple + Parakeet。模型已安装（\(formattedInstalledSize)）。" : locale == .ptBR
                        ? "Seu \(chip) com \(roundedGB) GB roda “Apple + Parakeet” com folga, e o modelo já está neste Mac (\(formattedInstalledSize))."
                        : "Your \(chip) with \(roundedGB) GB runs “Apple + Parakeet” with headroom, and the model is already on this Mac (\(formattedInstalledSize))."
                }
                return locale == .zhHans ? "Apple 语音需要 macOS 26 或更高版本。这台 Mac（\(chip)，\(roundedGB) GB）可在本机运行已安装的 Parakeet（\(formattedInstalledSize)）。" : locale == .ptBR
                    ? "A voz da Apple exige macOS 26+. Seu \(chip) (\(roundedGB) GB) roda o Parakeet local, que já está neste Mac (\(formattedInstalledSize))."
                    : "The Apple voice requires macOS 26+. Your \(chip) (\(roundedGB) GB) runs Parakeet locally, already on this Mac (\(formattedInstalledSize))."
            }
            if supportsAppleSpeech {
                return locale == .zhHans ? "这台 Mac 配备 \(chip) 和 \(roundedGB) GB 内存，可流畅运行 Apple + Parakeet。只需下载一次，无需密钥。" : locale == .ptBR
                    ? "Seu \(chip) com \(roundedGB) GB roda “Apple + Parakeet” com folga, sem chave de API (download único)."
                    : "Your \(chip) with \(roundedGB) GB runs “Apple + Parakeet” with headroom, with no API key (one-time download)."
            }
            return locale == .zhHans ? "Apple 语音需要 macOS 26 或更高版本。\(chip) 和 \(roundedGB) GB 内存可在本机神经网络引擎上运行 Parakeet，无需密钥。" : locale == .ptBR
                ? "A voz da Apple exige macOS 26+. Seu \(chip) (\(roundedGB) GB) roda o Parakeet local no Neural Engine, sem chave de API."
                : "The Apple voice requires macOS 26+. Your \(chip) (\(roundedGB) GB) runs Parakeet locally on the Neural Engine, with no API key."
        case .appleSpeech:
            if supportsParakeet {
                return locale == .zhHans ? "这台 Mac 运行 macOS \(osVersion.major).\(osVersion.minor)，内存为 \(roundedGB) GB。内置的 Apple 语音占用内存较少。" : locale == .ptBR
                    ? "Seu Mac tem macOS \(osVersion.major).\(osVersion.minor) e \(roundedGB) GB de memória: a voz da Apple já vem no sistema e pesa pouco na memória."
                    : "Your Mac runs macOS \(osVersion.major).\(osVersion.minor) with \(roundedGB) GB of memory: the Apple voice is built in and light on memory."
            }
            if !isAppleSiliconWithANE {
                return locale == .zhHans ? "macOS \(osVersion.major).\(osVersion.minor) 内置 Apple 语音，无需密钥。Parakeet 需要配备神经网络引擎的 Apple 芯片。" : locale == .ptBR
                    ? "Seu macOS \(osVersion.major).\(osVersion.minor) já traz a voz da Apple, sem chave. O Parakeet exige Apple Silicon com Neural Engine."
                    : "macOS \(osVersion.major).\(osVersion.minor) includes the Apple voice, with no key. Parakeet requires Apple Silicon with Neural Engine."
            }
            return locale == .zhHans ? "macOS \(osVersion.major).\(osVersion.minor) 内置 Apple 语音，无需密钥。Parakeet 至少需要 8 GB 内存。" : locale == .ptBR
                ? "Seu macOS \(osVersion.major).\(osVersion.minor) já traz a voz da Apple, sem chave. O Parakeet exige pelo menos 8 GB de memória."
                : "macOS \(osVersion.major).\(osVersion.minor) includes the Apple voice, with no key. Parakeet requires at least 8 GB of memory."
        case .cloudBYOK:
            if !isAppleSiliconWithANE {
                return locale == .zhHans ? "Apple 语音需要 macOS 26 或更高版本，Parakeet 需要配备神经网络引擎的 Apple 芯片。建议使用自备密钥的云端服务。" : locale == .ptBR
                    ? "A voz da Apple exige macOS 26+ e o Parakeet exige Apple Silicon com Neural Engine. Por enquanto, recomendamos nuvem com sua própria chave."
                    : "The Apple voice requires macOS 26+ and Parakeet requires Apple Silicon with Neural Engine. For now, cloud with your own key is recommended."
            }
            return locale == .zhHans ? "Apple 语音需要 macOS 26 或更高版本，Parakeet 至少需要 8 GB 内存。建议使用自备密钥的云端服务。" : locale == .ptBR
                ? "A voz da Apple exige macOS 26+ e o Parakeet exige pelo menos 8 GB de memória. Por enquanto, recomendamos nuvem com sua própria chave."
                : "The Apple voice requires macOS 26+ and Parakeet requires at least 8 GB of memory. For now, cloud with your own key is recommended."
        }
    }

    public static func parakeetHardwareNote(
        isAppleSiliconWithANE: Bool,
        hasSufficientMemory: Bool,
        hasComfortableMemory: Bool,
        chip: String,
        roundedGB: Int,
        formattedInstalledSize: String?,
        locale: OnboardingLocale
    ) -> String {
        guard isAppleSiliconWithANE else {
            return locale == .zhHans ? "需要配备神经网络引擎的 Apple 芯片和至少 8 GB 内存。" : locale == .ptBR
                ? "Exige Apple Silicon com Neural Engine e pelo menos 8 GB de memória."
                : "Requires Apple Silicon with Neural Engine and at least 8 GB of memory."
        }
        guard hasSufficientMemory else {
            return locale == .zhHans ? "至少需要 8 GB 内存，这台 Mac 只有 \(roundedGB) GB。" : locale == .ptBR
                ? "Exige pelo menos 8 GB de memória (este Mac tem \(roundedGB) GB)."
                : "Requires at least 8 GB of memory (this Mac has \(roundedGB) GB)."
        }
        let sizeSuffix: String
        if let formattedInstalledSize {
            sizeSuffix = locale == .zhHans ? "模型已安装（\(formattedInstalledSize)）。" : locale == .ptBR
                ? " Já está neste Mac (\(formattedInstalledSize))."
                : " Already on this Mac (\(formattedInstalledSize))."
        } else {
            sizeSuffix = locale == .zhHans ? "首次使用需下载模型。" : locale == .ptBR
                ? " Requer download único do modelo."
                : " Requires a one-time model download."
        }
        if hasComfortableMemory {
            return (locale == .zhHans ? "适合这台 Mac（\(chip)，\(roundedGB) GB）。" : locale == .ptBR
                ? "Ótimo para este \(chip) (\(roundedGB) GB)."
                : "Great fit for this \(chip) (\(roundedGB) GB).") + sizeSuffix
        }
        return (locale == .zhHans ? "可在 \(roundedGB) GB 内存上运行，模型最多占用约 1.3 GB。" : locale == .ptBR
            ? "Funciona com \(roundedGB) GB, mas o modelo usa até cerca de 1,3 GB de memória."
            : "Works on \(roundedGB) GB, though the model uses up to about 1.3 GB of memory.") + sizeSuffix
    }

    /// `appleVoice`: this macOS has the Apple voice. Then `parakeetLocal` listens with both, and its name says so.
    public static func speechOptionTitle(_ option: SpeechEngineOption, appleVoice: Bool, locale: OnboardingLocale) -> String {
        switch (option, locale) {
        case (.appleSpeech, _): return "Apple"
        case (.parakeetLocal, _): return appleVoice ? "Apple + Parakeet" : "Parakeet"
        case (.cloudBYOK, .ptBR): return "Nuvem (sua chave)"
        case (.cloudBYOK, .zhHans): return "云端（自备密钥）"
        case (.cloudBYOK, .en): return "Cloud (your key)"
        }
    }

    /// What the two voices do together.
    public static func bothVoicesBenefit(locale: OnboardingLocale) -> String {
        switch locale {
        case .ptBR: return "As duas conferem uma à outra e entendem mais pedidos, principalmente pelo nome."
        case .zhHans: return "两种引擎相互核对识别结果，尤其有助于识别名称。"
        case .en: return "The two check each other and understand more requests, especially by name."
        }
    }

    /// What the second voice takes from this Mac.
    public static func bothVoicesMemory(locale: OnboardingLocale) -> String {
        switch locale {
        case .ptBR: return "Usa até 1,3 GB de memória ao falar; solta em ~1 minuto."
        case .zhHans: return "说话时最多占用 1.3 GB 内存，约一分钟后释放。"
        case .en: return "Uses up to 1.3 GB of memory as you speak, freed in ~1 minute."
        }
    }

    public static func bothVoicesCost(locale: OnboardingLocale) -> String {
        (locale == .zhHans ? "Parakeet 只需下载一次。" : locale == .ptBR ? "Baixa o Parakeet uma vez. " : "Downloads Parakeet once. ") + bothVoicesMemory(locale: locale)
    }

    public static func speechOptionSummary(_ option: SpeechEngineOption, appleVoice: Bool, locale: OnboardingLocale) -> String {
        switch (option, locale) {
        case (.appleSpeech, .ptBR) where appleVoice:
            return "Já vem no Mac: leve e sem chave. Pode baixar o idioma uma vez."
        case (.appleSpeech, .zhHans) where appleVoice: return "Mac 内置，占用内存少，无需密钥。首次使用可能需要下载语言包。"
        case (.appleSpeech, .en) where appleVoice:
            return "Built into your Mac: light, no key. May download the language once."
        case (.parakeetLocal, _) where appleVoice:
            return bothVoicesBenefit(locale: locale) + " " + bothVoicesCost(locale: locale)
        case (.appleSpeech, .ptBR):
            return "Já vem no macOS 26+, sem chave e sem servidor. O macOS pode baixar o idioma uma vez."
        case (.appleSpeech, .zhHans): return "macOS 26 及以上版本内置，无需密钥或服务器。首次使用可能需要下载语言包。"
        case (.appleSpeech, .en):
            return "Built into macOS 26+: no API key and no server. macOS may download the language once."
        case (.parakeetLocal, .ptBR):
            return "Transcrição local no Neural Engine, sem chave e sem nuvem. O modelo é baixado uma vez e fica neste Mac."
        case (.parakeetLocal, .zhHans): return "在本机神经网络引擎上转写，无需密钥或云服务。模型只需下载一次，会保存在这台 Mac 上。"
        case (.parakeetLocal, .en):
            return "Local transcription on the Neural Engine, no key and no cloud. The model is downloaded once and stays on this Mac."
        case (.cloudBYOK, .ptBR):
            return "Usa sua própria chave de API em um serviço compatível com OpenAI."
        case (.cloudBYOK, .zhHans): return "使用你自己的 API 密钥连接兼容 OpenAI 的服务。"
        case (.cloudBYOK, .en):
            return "Uses your own API key with an OpenAI-compatible service."
        }
    }
}
