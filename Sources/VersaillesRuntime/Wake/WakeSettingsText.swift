import Foundation

/// The words of the "Acionar pela voz" section in Ajustes, in Portuguese, English and Chinese,
/// chosen by the system language like the rest of the app.
public enum WakeSettingsText {
    public static func title(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick("Acionar pela voz", "Wake by voice", chinese: "语音唤醒", preferredLanguages)
    }

    public static func toggle(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick("Ouvir quando eu chamar o Versailles", "Listen when I call Versailles", chinese: "叫到 Versailles 时开始听", preferredLanguages)
    }

    /// Under the switch. Says the microphone stays on and that nothing leaves the Mac.
    public static func explanation(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick(
            "Diga uma das frases abaixo, como “Versailles, abre o YouTube”, e o Versailles abre no modo de fala. "
                + "Com isto ligado, o microfone fica ligado enquanto o app está aberto (o macOS mostra o ponto laranja). "
                + "Tudo é ouvido e conferido neste Mac: nenhum áudio sai daqui antes de você chamar.",
            "Say one of the phrases below, like “Versailles, open YouTube”, and Versailles opens in speech mode. "
                + "With this on, the microphone stays on while the app is open (macOS shows the orange dot). "
                + "Everything is heard and checked on this Mac: no audio leaves it before you call.",
            chinese: "说出下面的任一短语，例如“Versailles，打开 YouTube”，Versailles 就会进入语音模式。"
                + "开启后，应用打开期间麦克风会保持开启（macOS 会显示橙色圆点）。"
                + "所有声音都在这台 Mac 上听取和核对：在你呼叫之前，音频不会离开这台电脑。",
            preferredLanguages
        )
    }

    public static func phrasesTitle(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick("Frases de ativação", "Wake phrases", chinese: "唤醒短语", preferredLanguages)
    }

    public static func phrasesHint(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick(
            "Só vale no começo da fala: “o time do Versailles” não chama.",
            "Only at the start of what you say: “the Versailles team” does not call it.",
            chinese: "只在开口时有效：“Versailles 团队”不会唤醒它。",
            preferredLanguages
        )
    }

    public static func addPhrase(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick("Adicionar frase", "Add phrase", chinese: "添加短语", preferredLanguages)
    }

    public static func restoreSuggested(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick("Voltar às sugeridas", "Restore suggested", chinese: "恢复建议短语", preferredLanguages)
    }

    public static func followUpToggle(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick("Continuar ouvindo depois do pedido", "Keep listening after a request", chinese: "请求结束后继续聆听", preferredLanguages)
    }

    public static func followUpExplanation(seconds: Int, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick(
            "Por \(seconds) segundos depois de cada pedido, fale de novo sem dizer o nome. Clique no microfone para encerrar antes.",
            "For \(seconds) seconds after each request, speak again without the name. Click the microphone to end it early.",
            chinese: "每次请求结束后的 \(seconds) 秒内，可以不叫名字直接再说。点按麦克风可提前结束。",
            preferredLanguages
        )
    }

    public static func followUpSeconds(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick("Tempo (segundos)", "Time (seconds)", chinese: "时长（秒）", preferredLanguages)
    }

    public static func sensitivityTitle(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick("Tolerância com o nome", "Name tolerance", chinese: "名称匹配宽松度", preferredLanguages)
    }

    public static func sensitivity(_ value: WakeSensitivity, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        switch value {
        case .strict: return pick("Exata", "Exact", chinese: "精确", preferredLanguages)
        case .balanced: return pick("Normal", "Normal", chinese: "普通", preferredLanguages)
        case .lenient: return pick("Flexível (pode acordar à toa)", "Flexible (may wake by mistake)", chinese: "宽松（可能误唤醒）", preferredLanguages)
        }
    }

    public static func problem(_ problem: WakePhraseProblem, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        switch problem {
        case .empty:
            return pick("Escreva uma frase.", "Type a phrase.", chinese: "请输入短语。", preferredLanguages)
        case .tooLong:
            return pick(
                "Use até \(WakeSettings.maximumPhraseLength) caracteres.",
                "Use up to \(WakeSettings.maximumPhraseLength) characters.",
                chinese: "最多 \(WakeSettings.maximumPhraseLength) 个字符。",
                preferredLanguages
            )
        case .tooManyWords:
            return pick(
                "Use até \(WakeSettings.maximumPhraseWords) palavras.",
                "Use up to \(WakeSettings.maximumPhraseWords) words.",
                chinese: "最多 \(WakeSettings.maximumPhraseWords) 个词。",
                preferredLanguages
            )
        case .noNameWord:
            return pick(
                "Inclua um nome com pelo menos \(WakeSettings.minimumNameLetters) letras; só “oi” ou “ok” acordaria à toa.",
                "Include a name of at least \(WakeSettings.minimumNameLetters) letters; just “hey” or “ok” would wake by mistake.",
                chinese: "请包含至少 \(WakeSettings.minimumNameLetters) 个字母的名称；只说“嘿”或“ok”容易误唤醒。",
                preferredLanguages
            )
        case .duplicate:
            return pick("Essa frase já está na lista.", "That phrase is already on the list.", chinese: "该短语已在列表中。", preferredLanguages)
        }
    }

    /// One sentence under the switch when the listening is on and cannot run.
    public static func unavailable(
        _ reason: WakeUnavailability, preferredLanguages: [String] = Locale.preferredLanguages,
        locale: String = WakeSettings.recognizerLocale()
    ) -> String {
        let hearsPortuguese = locale.hasPrefix("pt")
        let hearsChinese = locale.lowercased().hasPrefix("zh")
        switch reason {
        case .microphonePermission:
            return pick(
                "Ainda não posso ouvir: libere o microfone para o Versailles em Ajustes do Sistema, Privacidade e Segurança.",
                "I can’t listen yet: allow the microphone for Versailles in System Settings, Privacy & Security.",
                chinese: "还不能听：请在系统设置的隐私与安全性中允许 Versailles 使用麦克风。",
                preferredLanguages
            )
        case .speechModelNotInstalled:
            return pick(
                "Ainda não posso ouvir: falta o modelo de voz da Apple em \(hearsPortuguese ? "português" : "inglês").",
                "I can’t listen yet: Apple’s \(hearsPortuguese ? "Portuguese" : "English") speech model is missing.",
                chinese: "还不能听：缺少 Apple 的\(hearsChinese ? "中文" : (hearsPortuguese ? "葡萄牙语" : "英语"))语音模型。",
                preferredLanguages
            )
        case .languageNotSupported:
            return pick(
                "Não posso ouvir: a voz da Apple não oferece \(hearsPortuguese ? "português" : "inglês") neste Mac.",
                "I can’t listen: Apple’s speech recognition does not offer \(hearsPortuguese ? "Portuguese" : "English") on this Mac.",
                chinese: "不能听：这台 Mac 上的 Apple 语音识别不提供\(hearsChinese ? "中文" : (hearsPortuguese ? "葡萄牙语" : "英语"))。",
                preferredLanguages
            )
        case .requiresNewerSystem:
            return pick(
                "Não posso ouvir: acionar pela voz precisa do macOS 26 ou mais novo.",
                "I can’t listen: wake by voice needs macOS 26 or later.",
                chinese: "不能听：语音唤醒需要 macOS 26 或更高版本。",
                preferredLanguages
            )
        case .microphoneUnavailable:
            return pick(
                "Não estou ouvindo: o microfone não abriu, e vou tentar de novo em instantes.",
                "I’m not listening: the microphone did not open, and I will try again shortly.",
                chinese: "没有在听：麦克风没有打开，稍后会再试。",
                preferredLanguages
            )
        case .recognizerFailed:
            return pick(
                "Não estou ouvindo: a voz da Apple falhou neste Mac, e vou tentar de novo em instantes.",
                "I’m not listening: Apple’s speech recognition failed on this Mac, and I will try again shortly.",
                chinese: "没有在听：这台 Mac 上的 Apple 语音识别失败，稍后会再试。",
                preferredLanguages
            )
        }
    }

    /// The same in a few words, for the menu: it opens Ajustes › Voz, where the sentence says what to do.
    public static func notListening(
        _ reason: WakeUnavailability, downloading progress: Double? = nil, preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String {
        if let progress {
            return pick("Ainda não estou ouvindo: baixando a voz (\(percent(progress)))",
                        "Not listening yet: downloading the voice (\(percent(progress)))",
                        chinese: "还没有在听：正在下载语音（\(percent(progress))）", preferredLanguages)
        }
        return notListeningTitle(preferredLanguages: preferredLanguages) + ": " + missing(reason, preferredLanguages)
    }

    public static func notListeningTitle(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick("Não estou ouvindo", "I’m not listening", chinese: "没有在听", preferredLanguages)
    }

    /// Under ``notListeningTitle(preferredLanguages:)``, on the pill.
    public static func notListeningDetail(_ reason: WakeUnavailability, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        let missing = missing(reason, preferredLanguages)
        return missing.prefix(1).uppercased() + missing.dropFirst()
            + pick(". Veja em Ajustes › Voz.", ". See Settings › Voice.", chinese: "。请查看设置 › 语音。", preferredLanguages)
    }

    private static func missing(_ reason: WakeUnavailability, _ preferredLanguages: [String]) -> String {
        switch reason {
        case .microphonePermission: pick("falta permitir o microfone", "the microphone is not allowed", chinese: "尚未允许使用麦克风", preferredLanguages)
        case .speechModelNotInstalled: pick("falta o modelo de voz", "the speech model is missing", chinese: "缺少语音模型", preferredLanguages)
        case .languageNotSupported: pick("este Mac não tem voz no seu idioma", "this Mac has no speech for your language", chinese: "这台 Mac 没有你所用语言的语音", preferredLanguages)
        case .requiresNewerSystem: pick("precisa do macOS 26", "it needs macOS 26", chinese: "需要 macOS 26", preferredLanguages)
        case .microphoneUnavailable: pick("o microfone não abriu", "the microphone did not open", chinese: "麦克风没有打开", preferredLanguages)
        case .recognizerFailed: pick("a voz da Apple falhou", "Apple’s speech recognition failed", chinese: "Apple 语音识别失败", preferredLanguages)
        }
    }

    // MARK: The speech model on its way

    public static func downloading(_ progress: Double, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick("Baixando o modelo de voz da Apple · \(percent(progress))", "Downloading Apple’s speech model · \(percent(progress))",
             chinese: "正在下载 Apple 语音模型 · \(percent(progress))",
             preferredLanguages)
    }

    public static func downloadProblem(_ problem: WakeDownloadProblem, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        switch problem {
        case .offline:
            pick("Ainda não posso ouvir: sem internet para baixar o modelo de voz da Apple.",
                 "I can’t listen yet: there is no internet to download Apple’s speech model.",
                 chinese: "还不能听：没有网络，无法下载 Apple 语音模型。", preferredLanguages)
        case .noSpace:
            pick("Ainda não posso ouvir: falta espaço neste Mac para o modelo de voz da Apple.",
                 "I can’t listen yet: this Mac has no space for Apple’s speech model.",
                 chinese: "还不能听：这台 Mac 没有足够空间存放 Apple 语音模型。", preferredLanguages)
        case .failed:
            pick("Ainda não posso ouvir: o modelo de voz da Apple não terminou de baixar.",
                 "I can’t listen yet: Apple’s speech model did not finish downloading.",
                 chinese: "还不能听：Apple 语音模型没有下载完成。", preferredLanguages)
        }
    }

    public static func tryAgain(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick("Tentar de novo", "Try Again", chinese: "重试", preferredLanguages)
    }

    private static func percent(_ progress: Double) -> String {
        "\(progress.isFinite ? Int(min(1, max(0, progress)) * 100) : 0)%"
    }

    // MARK: The test

    public static func testTitle(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick("Testar a voz", "Test your voice", chinese: "测试语音", preferredLanguages)
    }

    public static func testButton(isTesting: Bool, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isTesting ? pick("Encerrar", "Stop", chinese: "停止", preferredLanguages) : pick("Testar", "Test", chinese: "测试", preferredLanguages)
    }

    /// `name`: the first phrase of the list.
    public static func testHint(isTesting: Bool, name: String, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isTesting
            ? pick("Diga “\(name), que horas são?”. Nada é executado durante o teste.",
                   "Say “\(name), what time is it?”. Nothing is carried out during the test.",
                   chinese: "请说“\(name)，现在几点？”。测试期间不会执行任何操作。", preferredLanguages)
            : pick("Veja se o microfone, as palavras e o nome chegam bem.",
                   "See whether the microphone, the words and the name come through.",
                   chinese: "看看麦克风、词语和名称是否都能正确识别。", preferredLanguages)
    }

    public static func testMicrophone(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick("Microfone", "Microphone", chinese: "麦克风", preferredLanguages)
    }

    public static func testMicrophoneState(isHeard: Bool, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isHeard ? pick("Ouvindo a sua voz", "Hearing your voice", chinese: "正在听你的声音", preferredLanguages)
            : pick("Esperando a sua voz", "Waiting for your voice", chinese: "正在等待你的声音", preferredLanguages)
    }

    public static func testWords(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick("Palavras", "Words", chinese: "词语", preferredLanguages)
    }

    public static func testNoWords(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick("O que você disser aparece aqui", "What you say appears here", chinese: "你说的话会显示在这里", preferredLanguages)
    }

    public static func testName(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick("Nome", "Name", chinese: "名称", preferredLanguages)
    }

    public static func testNameState(_ state: WakeVoiceTest.Name, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        switch state {
        case .waiting: pick("Esperando você chamar", "Waiting for you to call", chinese: "正在等待你呼叫", preferredLanguages)
        case .recognized: pick("Reconheci a chamada", "I recognized the call", chinese: "已识别到呼叫", preferredLanguages)
        case .missed(let form?): pick("Escrevi “\(form)”", "I wrote “\(form)”", chinese: "我写成了“\(form)”", preferredLanguages)
        case .missed(nil): pick("Não reconheci o nome", "I did not recognize the name", chinese: "没有识别出名称", preferredLanguages)
        }
    }

    public static func countAs(_ name: String, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick("Contar como \(name)", "Count as \(name)", chinese: "计为 \(name)", preferredLanguages)
    }

    public static func voiceTooLow(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick("Sua voz chega baixa. Aumente a entrada em Ajustes do Sistema › Som.",
             "Your voice comes in low. Raise the input in System Settings › Sound.",
             chinese: "你的声音太小。请在系统设置 › 声音中提高输入音量。", preferredLanguages)
    }

    public static func noVoiceYet(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick("Ainda não ouvi sua voz.", "I haven't heard your voice yet.", chinese: "还没有听到你的声音。", preferredLanguages)
    }

    public static func noShortcutInTheTest(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick("Aqui não precisa segurar o atalho.", "No need to hold the shortcut here.", chinese: "这里不用按住快捷键。", preferredLanguages)
    }

    public static func openSound(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick("Abrir Som", "Open Sound", chinese: "打开声音设置", preferredLanguages)
    }

    // MARK: The open window

    /// Why words heard in the open window were left alone; nil when there is nothing useful to say.
    public static func setAside(_ reason: WakeSetAsideReason, name: String?, preferredLanguages: [String] = Locale.preferredLanguages) -> String? {
        switch reason {
        case .notARequest: pick("Não entendi como um pedido", "That didn’t sound like a request", chinese: "这听起来不像请求", preferredLanguages)
        case .soundPlaying: name.map { pick("Com som tocando, diga \($0) antes", "While sound is playing, say \($0) first", chinese: "正在播放声音时，请先说\($0)", preferredLanguages) }
        case .nameNotRecognized, .noWords: nil
        }
    }

    /// The open-window indicator: what to do, and that the microphone is open.
    public static func followUpTitle(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick("Pode falar", "Go ahead", chinese: "请讲", preferredLanguages)
    }

    public static func followUpDetail(seconds: Int, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick("Microfone aberto · \(seconds) s", "Microphone open · \(seconds) s", chinese: "麦克风已开启 · \(seconds) 秒", preferredLanguages)
    }

    /// Spoken/accessibility label of the open-window indicator.
    public static func followUpIndicator(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        pick("Microfone aberto. Clique para encerrar.", "Microphone open. Click to end.", chinese: "麦克风已开启。点按即可结束。", preferredLanguages)
    }

    private static func pick(_ portuguese: String, _ english: String, chinese: String, _ preferredLanguages: [String]) -> String {
        appText(portuguese, english, chinese: chinese, preferredLanguages: preferredLanguages)
    }
}
