import Foundation
import VersaillesCore
import VersaillesProviders

/// Short sentences the person reads on the pill or hears, in the language of the system.
///
/// Pass the language list explicitly in tests to avoid depending on the host locale.
public enum SpokenMessages: Sendable {
    public static func isPortuguese(_ preferredLanguages: [String] = Locale.preferredLanguages) -> Bool {
        preferredLanguages.first?.lowercased().hasPrefix("pt") ?? false
    }

    /// The approved element changed, or something else came over it, before the click: nothing was done.
    public static func targetChanged(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        appText("A janela mudou enquanto eu ia clicar. Tente de novo.", "The window changed while I was about to click. Try again.",
                chinese: "点击前窗口发生了变化，请重试。", preferredLanguages: preferredLanguages)
    }

    /// The first Esc while a request runs: stopping takes a second Esc within the window (Esc is not taken from
    /// other apps on one press), and the pill says so while that window is open (test 5.1, 21/12/2026).
    public static func pressEscapeAgainToStop(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        appText("Aperte Esc de novo para parar", "Press Esc again to stop",
                chinese: "再按一次 Esc 即可停止", preferredLanguages: preferredLanguages)
    }

    /// A drag was interrupted halfway and given up (Esc, pointer back to where it began, then released).
    public static func dragStopped(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        appText("Parei o arraste no meio.", "I stopped the drag halfway.",
                chinese: "已中断拖动。", preferredLanguages: preferredLanguages)
    }

    /// The result pressed for something asked by name. The title comes from the page: it is only shown.
    public static func playing(title: String, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        let shown = shortened(title, maxCharacters: 60)
        return appText("Tocando: \(shown)", "Playing: \(shown)",
                chinese: "正在播放：\(shown)", preferredLanguages: preferredLanguages)
    }

    /// Several installed apps answer to the name equally well: nothing opens until the person says which.
    public static func chooseApplication(
        options: [FastPathApplication],
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String {
        let names = options.map(\.displayName)
        if usesSimplifiedChinese(preferredLanguages) { return "请选择：\(names.joined(separator: "、"))？" }
        if isPortuguese(preferredLanguages) { return "Qual: \(joined(names, last: "ou"))?" }
        return "Which one: \(joined(names, last: "or"))?"
    }

    /// The name asked for matches no installed app: nothing is clicked and no model is asked.
    public static func applicationNotFound(
        name: String,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String {
        let shown = shortened(name, maxCharacters: 60)
        return appText("Não achei o app “\(shown)”.", "I could not find the app “\(shown)”.",
                chinese: "找不到应用“\(shown)”。", preferredLanguages: preferredLanguages)
    }

    /// Asked to close an app that is not running: said, and the app stays closed.
    public static func applicationNotRunning(
        name: String,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String {
        let shown = shortened(name, maxCharacters: 60)
        return appText("O app “\(shown)” não está aberto.", "The app “\(shown)” is not open.",
                chinese: "应用“\(shown)”尚未打开。", preferredLanguages: preferredLanguages)
    }

    /// An address with a scheme other than http and https is never opened.
    public static func unsupportedAddress(
        scheme: String,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String {
        _ = scheme
        return appText("Só abro endereços de site (http e https).", "I only open web addresses (http and https).",
                chinese: "只能打开 HTTP 或 HTTPS 网页地址。", preferredLanguages: preferredLanguages)
    }

    /// The sentence that answers an open request the FastPath settled without an action.
    public static func clarification(
        _ clarification: FastPathClarification,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String {
        switch clarification {
        case let .chooseApplication(_, options):
            return chooseApplication(options: options, preferredLanguages: preferredLanguages)
        case let .applicationNotFound(name):
            return applicationNotFound(name: name, preferredLanguages: preferredLanguages)
        case let .applicationNotRunning(name):
            return applicationNotRunning(name: name, preferredLanguages: preferredLanguages)
        case let .unsupportedAddress(scheme):
            return unsupportedAddress(scheme: scheme, preferredLanguages: preferredLanguages)
        case let .confirmApplication(_, application):
            return chooseApplication(options: [application], preferredLanguages: preferredLanguages)
        }
    }

    /// Why the decision model gave no answer for a request only it or a text model could route.
    public enum DecisionProblem: Equatable, Sendable {
        /// No readable key for a decision model.
        case notConfigured
        /// There is a key, and the person chose local mode.
        case localMode
        case timedOut
        case rateLimited
        case refusedKey
        case openCode(OpenCodeRefusal)
        case failed

        /// What a failed decision call means for the person: a limit and a refused key have their own sentence.
        init(failure error: Error) {
            if let refusal = OpenCodeRefusal(error) {
                self = .openCode(refusal)
                return
            }
            switch error as? VersaillesError {
            case .http(429, _): self = .rateLimited
            case .http(401, _), .http(403, _): self = .refusedKey
            default: self = .failed
            }
        }
    }

    /// A request with several steps, or text to write, and no text model to plan it.
    public static func needsTextModel(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        appText("Para esse pedido eu preciso de um modelo de texto (ChatGPT, Claude ou Gemini). Conecte um em Ajustes › Provedores.",
                "For this request I need a text model (ChatGPT, Claude or Gemini). Connect one in Settings › Providers.",
                chinese: "这个请求需要文本模型。请在“设置”的“服务商”中连接 DeepSeek、面壁智能或其他文本模型。",
                preferredLanguages: preferredLanguages)
    }

    /// "Me conta uma piada", with no text model connected.
    public static func talkNeedsTextModel(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        appText("Para conversar eu preciso de um modelo de texto: conecte um em Ajustes › Provedores.",
                "To chat I need a text model: connect one in Settings › Providers.",
                chinese: "请先在“设置”的“服务商”中连接文本模型，才能开始对话。",
                preferredLanguages: preferredLanguages)
    }

    /// A search or a page was opened locally, and finishing needs a text model that is not connected.
    public static func openedButNeedsTextModel(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        appText("Abri a busca, mas para terminar preciso de um modelo de texto (ChatGPT, Claude ou Gemini). Clique no que quiser ou conecte um em Ajustes › Provedores.",
                "I opened the search, but to finish I need a text model (ChatGPT, Claude or Gemini). Click the one you want, or connect one in Settings › Providers.",
                chinese: "已打开搜索页。你可以自行选择结果，或在服务商设置中连接文本模型以继续。",
                preferredLanguages: preferredLanguages)
    }

    /// Nothing is assembled without a decision model, so this is what is missing whatever text model is connected.
    public static func needsDecisionKey(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        appText("Falta a chave de decisão. Adicione uma do Jev, Gemini, OpenCode ou QuebraGalho em Ajustes › Provedores.",
                "The decision key is missing. Add one from Jev, Gemini, OpenCode, or QuebraGalho in Settings › Providers.",
                chinese: "缺少决策密钥。请在服务商设置中添加 Jev、Gemini、OpenCode 或 QuebraGalho 的密钥。",
                preferredLanguages: preferredLanguages)
    }

    public static func localModeOnly(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        appText("O modo local só faz comandos simples. Desligue-o em Ajustes › Provedores › Decisão.",
                "Local mode only runs simple commands. Turn it off in Settings › Providers › Decision.",
                chinese: "本地模式只支持简单指令。可在“设置”→“服务商”→“决策”中关闭。",
                preferredLanguages: preferredLanguages)
    }

    /// The first step of a compound request ran; the rest needs a text model that is not connected.
    /// `missingDecision`: no decision model either, which comes first.
    public static func restNeedsTextModel(
        firstStep: Action,
        remainder: String?,
        missingDecision: DecisionProblem? = nil,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String {
        let done: String
        if case let .openApplication(name) = firstStep {
            done = appText("Abri o \(name).", "I opened \(name).",
                    chinese: "已打开\(name)。", preferredLanguages: preferredLanguages)
        } else {
            done = appText("Fiz o primeiro passo.", "I did the first step.",
                    chinese: "已完成第一步。", preferredLanguages: preferredLanguages)
        }
        if let missingDecision {
            return "\(done) " + decisionUnavailable(missingDecision, preferredLanguages: preferredLanguages)
        }
        let rest = remainder.map { " (“\(shortened($0, maxCharacters: 80))”)" } ?? ""
        return appText("\(done) Para fazer o resto\(rest), conecte um modelo de texto (ChatGPT, Claude ou Gemini) em Ajustes › Provedores.", "\(done) To do the rest\(rest), connect a text model (ChatGPT, Claude or Gemini) in Settings › Providers.",
                chinese: "\(done)要完成剩余步骤\(rest)，请在“设置”的“服务商”中连接文本模型。", preferredLanguages: preferredLanguages)
    }

    /// The decision model gave no answer and no text model can take over.
    public static func decisionUnavailable(
        _ problem: DecisionProblem,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String {
        switch problem {
        case .notConfigured:
            return needsDecisionKey(preferredLanguages: preferredLanguages)
        case .localMode:
            return localModeOnly(preferredLanguages: preferredLanguages)
        case .timedOut:
            return appText("O modelo de decisão demorou demais para responder. Tente de novo; com um modelo de texto conectado, eu teria outro caminho.", "The decision model took too long to answer. Try again; with a text model connected I would have another way.",
                    chinese: "决策模型响应超时，请重试。连接文本模型后还能尝试其他方式。", preferredLanguages: preferredLanguages)
        case .rateLimited:
            return appText("O modelo de decisão atingiu o limite de uso. Espere um minuto e tente de novo; se continuar, o limite do dia pode ter acabado.", "The decision model hit its usage limit. Wait a minute and try again; if it keeps happening, today's limit may be used up.",
                    chinese: "决策模型已达到使用上限，请稍后重试。如果问题持续，今天的额度可能已经用完。", preferredLanguages: preferredLanguages)
        case .refusedKey:
            return appText("O modelo de decisão recusou a chave. Confira a chave em Ajustes › Provedores.", "The decision model refused the key. Check the key in Settings › Providers.",
                    chinese: "决策模型拒绝了密钥，请在“设置”的“服务商”中检查密钥。", preferredLanguages: preferredLanguages)
        case let .openCode(refusal):
            return openCodeRefusal(refusal, preferredLanguages: preferredLanguages)
        case .failed:
            return appText("O modelo de decisão não respondeu. Confira a conexão e a chave em Ajustes › Provedores.", "The decision model did not answer. Check the connection and the key in Settings › Providers.",
                    chinese: "决策模型没有响应，请检查网络连接和服务商密钥。", preferredLanguages: preferredLanguages)
        }
    }

    /// A spoken yes that does not count. Return does not answer: it would go to the app in front.
    /// `shortcut` and `saying` are nil when no words approve the question, or no shortcut can be held.
    public static func howToConfirm(
        shortcut: String?, saying words: String?, preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String {
        guard let shortcut, let words else {
            return appText("Para confirmar, clique no botão", "To confirm, click the button",
                    chinese: "请点击按钮确认", preferredLanguages: preferredLanguages)
        }
        return appText("Clique no botão ou segure \(shortcut) e diga “\(words)”", "Click the button, or hold \(shortcut) and say “\(words)”",
                chinese: "请点击按钮，或按住 \(shortcut) 说“\(words)”", preferredLanguages: preferredLanguages)
    }

    /// A yes that would count after the name.
    public static func howToConfirm(calling name: String, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        appText("Clique no botão ou diga “\(name), confirmar”", "Click the button, or say “\(name), confirm”",
                chinese: "请点击按钮，或说“\(name)，确认”", preferredLanguages: preferredLanguages)
    }

    /// Under a question that a voice can answer: the two buttons, in the words they show, after the name when it takes one.
    public static func answerByVoice(after name: String? = nil, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        let call = name.map { "\($0), " } ?? ""
        return appText("Diga “\(call)confirmar” ou “cancelar”", "Say “\(call)confirm” or “cancel”",
                chinese: "请说“\(call)确认”或“取消”", preferredLanguages: preferredLanguages)
    }

    /// Under a question that a voice answers only with the shortcut held.
    public static func answerWithTheShortcut(
        _ shortcut: String, saying words: String, preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String {
        appText("Segure \(shortcut) e diga “\(words)”", "Hold \(shortcut) and say “\(words)”",
                chinese: "按住 \(shortcut) 说“\(words)”", preferredLanguages: preferredLanguages)
    }

    /// The answer came after the question's time was over.
    public static func questionExpired(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        appText("O tempo da pergunta acabou; nada foi feito. Peça de novo.", "The question timed out and nothing was done. Ask again.",
                chinese: "确认已超时，未执行任何操作。请重新发出请求。", preferredLanguages: preferredLanguages)
    }

    /// The shortcut was held to answer and the microphone did not open.
    public static func answerUnheard(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        appText("O microfone não abriu; clique no botão", "The microphone did not open; click the button",
                chinese: "无法启用麦克风，请点击按钮", preferredLanguages: preferredLanguages)
    }

    /// The text model answered, but with nothing that is an action (prose, a refusal): nothing was done.
    /// A question about the person's own things (a spreadsheet, a message) that the screen does not answer.
    public static func notFoundOnTheScreen(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        appText("Não achei isso na tela.", "I couldn't find that on the screen.",
                chinese: "屏幕上没有找到目标。", preferredLanguages: preferredLanguages)
    }

    public static func plannerGaveNoAction(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        appText("O modelo de texto respondeu sem nenhuma ação que eu possa fazer. Tente de novo ou escolha um modelo maior em Ajustes › Provedores.", "The text model answered without any action I can take. Try again or pick a larger model in Settings › Providers.",
                chinese: "文本模型的回复中没有可执行的操作。请重试，或在“设置”的“服务商”中选择更大的模型。", preferredLanguages: preferredLanguages)
    }

    /// The first answer was `done` and nothing was done: the request was not understood, with the words that were heard, so
    /// a mishearing shows itself.
    public static func requestNotUnderstood(heard: String, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        let shown = shortened(heard.trimmingCharacters(in: .whitespacesAndNewlines), maxCharacters: 60)
        guard !shown.isEmpty else { return notARequest(.nothingHeard, preferredLanguages: preferredLanguages) }
        return appText("Não entendi o pedido “\(shown)”. Não fiz nada.", "I didn't understand the request “\(shown)”. I did nothing.",
                chinese: "没听懂“\(shown)”，未执行任何操作。", preferredLanguages: preferredLanguages)
    }

    /// OpenCode answered, and what is missing is in the person's account.
    public static func openCodeRefusal(
        _ refusal: OpenCodeRefusal, preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String {
        switch refusal {
        case .noBalance:
            appText("O OpenCode está sem saldo da API. Adicione crédito em opencode.ai/console ou, se você assina o Go, escolha “Plano Go” em Ajustes › Provedores.",
                    "OpenCode has no API balance. Add credit at opencode.ai/console or, if you subscribe to Go, choose “Go Plan” in Settings › Providers.",
                chinese: "OpenCode API 余额不足。请前往 opencode.ai/console 充值，或在服务商设置中选择已订阅的 Go 套餐。",
                    preferredLanguages: preferredLanguages)
        case .goLimit:
            appText("O plano Go do OpenCode chegou ao limite de uso. Espere ele renovar ou escolha “Saldo da API” em Ajustes › Provedores.",
                    "The OpenCode Go plan reached its usage limit. Wait for it to renew or choose “API Balance” in Settings › Providers.",
                chinese: "OpenCode Go 套餐已达使用上限。请等待额度重置，或在服务商设置中改用 API 余额。",
                    preferredLanguages: preferredLanguages)
        case .modelOff:
            appText("Este modelo está desligado na sua conta do OpenCode. Ligue-o em opencode.ai/console, na página do Go, ou escolha outro em Ajustes › Provedores.",
                    "This model is turned off in your OpenCode account. Turn it on at opencode.ai/console, on the Go page, or choose another in Settings › Providers.",
                chinese: "你的 OpenCode 账户已停用此模型。请前往 opencode.ai/console 的 Go 页面启用，或更换模型。",
                    preferredLanguages: preferredLanguages)
        }
    }

    /// Why the text model gave no plan, for the pill. Nil for an error that is not the model's
    /// (the caller keeps its own wording). Never quotes the server's message: it can echo anything.
    public static func textModelFailure(
        _ error: Error,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String? {
        if let timedOut = error as? TextModelTimedOut {
            let seconds = max(1, Int(timedOut.limit.components.seconds))
            switch timedOut.phase {
            case .firstText:
                return appText("O modelo de texto demorou demais para responder (\(timedOut.providerName), mais de \(seconds) s). Tente de novo ou escolha um modelo mais rápido em Ajustes › Provedores.", "The text model took too long to answer (\(timedOut.providerName), over \(seconds) s). Try again or pick a faster model in Settings › Providers.",
                        chinese: "\(timedOut.providerName) 超过 \(seconds) 秒未响应。请重试，或在服务商设置中选择更快的模型。", preferredLanguages: preferredLanguages)
            case .stalled:
                return appText("O modelo de texto parou de responder no meio do plano (\(timedOut.providerName)). Tente de novo ou escolha outro modelo em Ajustes › Provedores.", "The text model stopped answering halfway through the plan (\(timedOut.providerName)). Try again or pick another model in Settings › Providers.",
                        chinese: "\(timedOut.providerName) 在规划过程中停止响应，请重试或切换模型。", preferredLanguages: preferredLanguages)
            }
        }
        if let error = error as? ClaudeCodeError {
            return error.message(preferredLanguages: preferredLanguages)
        }
        if let refusal = OpenCodeRefusal(error) {
            return openCodeRefusal(refusal, preferredLanguages: preferredLanguages)
        }
        guard let error = error as? VersaillesError else { return nil }
        switch error {
        case .timeout:
            return appText("O modelo de texto demorou demais para responder. Tente de novo ou escolha um modelo mais rápido em Ajustes › Provedores.", "The text model took too long to answer. Try again or pick a faster model in Settings › Providers.",
                    chinese: "文本模型响应超时，请重试或切换到更快的模型。", preferredLanguages: preferredLanguages)
        case .http(401, _), .http(403, _):
            return appText("O modelo de texto recusou a chave. Confira a chave em Ajustes › Provedores.", "The text model refused the key. Check the key in Settings › Providers.",
                    chinese: "文本模型拒绝了密钥，请在服务商设置中检查密钥。", preferredLanguages: preferredLanguages)
        case .http(402, _):
            return appText("O modelo de texto recusou o pedido por falta de créditos ou de plano. Confira a sua conta do provedor.", "The text model refused the request for lack of credits or plan. Check your provider account.",
                    chinese: "余额不足或套餐不可用，请检查服务商账户。", preferredLanguages: preferredLanguages)
        case .http(404, _):
            return appText("O modelo de texto escolhido não existe para essa chave. Confira o nome do modelo em Ajustes › Provedores.", "The chosen text model does not exist for this key. Check the model name in Settings › Providers.",
                    chinese: "此密钥无法使用所选文本模型，请在服务商设置中检查模型名称。", preferredLanguages: preferredLanguages)
        case .http(429, _):
            return appText("O modelo de texto atingiu o limite. Espere um minuto; se continuar, tente amanhã ou use outro modelo.", "The text model hit its limit. Wait a minute; if it keeps happening, try tomorrow or use another model.",
                    chinese: "文本模型已达使用上限。请稍后重试，若问题持续，请明天再试或更换模型。", preferredLanguages: preferredLanguages)
        case let .http(status, _) where (500...599).contains(status):
            return modelDown(preferredLanguages)
        case .providerUnavailable:
            return modelDown(preferredLanguages)
        case .network:
            return appText("Não consegui falar com o modelo de texto. Confira sua conexão com a internet.", "I could not reach the text model. Check your internet connection.",
                    chinese: "无法连接文本模型，请检查网络连接。", preferredLanguages: preferredLanguages)
        case .decoding:
            return appText("O modelo de texto mandou uma resposta que não consegui ler. Tente de novo ou escolha outro modelo em Ajustes › Provedores.", "The text model sent an answer I could not read. Try again or pick another model in Settings › Providers.",
                    chinese: "无法读取文本模型的回复，请重试或更换模型。", preferredLanguages: preferredLanguages)
        case .invalidInput:
            // The plan parser gives up on an answer made of lines that are not actions.
            return appText("O modelo de texto respondeu num formato que não sei seguir. Tente de novo ou escolha outro modelo em Ajustes › Provedores.", "The text model answered in a format I cannot follow. Try again or pick another model in Settings › Providers.",
                    chinese: "文本模型返回的格式无法执行，请重试或更换模型。", preferredLanguages: preferredLanguages)
        case .http, .cancelled, .unsupported, .missingCapability, .permissionDenied, .system, .elementNotFound:
            return nil
        }
    }

    private static func modelDown(_ preferredLanguages: [String]) -> String {
        appText("O modelo de texto está fora do ar agora (o serviço respondeu com erro). Tente de novo ou escolha outro modelo em Ajustes › Provedores.", "The text model is down right now (the service answered with an error). Try again or pick another model in Settings › Providers.",
                chinese: "文本模型服务暂时出错，请重试或更换模型。", preferredLanguages: preferredLanguages)
    }

    /// Why a spoken or typed request ended with nothing done, for a turn the person started on purpose.
    public enum NotARequestReason: Sendable {
        /// Nothing usable was heard (a sound, one short word).
        case nothingHeard
        /// It began a command and stopped ("abre o").
        case incomplete
        /// It did not read as a request to the assistant.
        case notACommand
    }

    /// The pill's answer when the request was set aside without any action: never silence.
    public static func notARequest(
        _ reason: NotARequestReason,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String {
        switch reason {
        case .nothingHeard:
            return appText("Não ouvi um pedido. Segure o atalho e diga o que fazer, por exemplo: “abre o Notas”.", "I did not hear a request. Hold the shortcut and say what to do, for example: “open Notes”.",
                    chinese: "没有听到请求。请按住快捷键说出指令，例如“打开计算器”。", preferredLanguages: preferredLanguages)
        case .incomplete:
            return appText("O pedido ficou pela metade. Diga de novo, inteiro, por exemplo: “abre o Notas”.", "The request was cut short. Say it again in full, for example: “open Notes”.",
                    chinese: "请求不完整，请再说一遍，例如“打开计算器”。", preferredLanguages: preferredLanguages)
        case .notACommand:
            return appText("Não entendi isso como um pedido. Comece pelo que fazer, por exemplo: “abre o Notas e escreve…”.", "I did not take that as a request. Start with what to do, for example: “open Notes and write…”.",
                    chinese: "没有识别出指令。请先说要做什么，例如“打开备忘录”。", preferredLanguages: preferredLanguages)
        }
    }

    /// A volume request: the action contract has no volume keys yet, so nothing can be done.
    /// The app the request opened did not come to the front in time, so its shortcut was not sent anywhere.
    public static func openedApplicationNotInFront(
        _ name: String,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String {
        appText("O app \(name) não ficou na frente a tempo, então não usei o atalho. Tente de novo.", "\(name) did not come to the front in time, so I did not use the shortcut. Try again.",
                chinese: "\(name) 未能及时切到前台，所以没有使用快捷键。请重试。", preferredLanguages: preferredLanguages)
    }

    /// The text model stopped while its text was being typed: part of it is on the screen.
    /// What the pill says while text is written straight into the item the request created: short, in the
    /// system's language.
    public static func writing(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        appText("Escrevendo", "Writing",
                chinese: "正在写入", preferredLanguages: preferredLanguages)
    }

    public static func directWriteStopped(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        appText("Comecei a escrever, mas o modelo de texto parou de responder. Confira o que ficou escrito.", "I started writing, but the text model stopped answering. Check what was written.",
                chinese: "写入过程中模型停止了响应，请检查已经写入的内容。", preferredLanguages: preferredLanguages)
    }

    /// What the pill says after a web search opened in the browser because the screen could not be read.
    /// What the pill says to "dá play" when nothing on the screen offers to play: it plays already.
    public static func alreadyPlaying(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        appText("Já está tocando", "It is already playing",
                chinese: "已经在播放", preferredLanguages: preferredLanguages)
    }

    /// The screen already shows what was asked for (full screen, a paused video).
    public static func alreadySo(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        appText("Já está assim.", "It is already like that.",
                chinese: "当前已经是这个状态。", preferredLanguages: preferredLanguages)
    }

    public static func noCaptions(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        appText("Este vídeo não tem legenda.", "This video has no captions.",
                chinese: "这个视频没有字幕。", preferredLanguages: preferredLanguages)
    }

    public static func captionsButtonNotFound(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        appText("Não achei o botão de legenda.", "I could not find the captions button.",
                chinese: "找不到字幕按钮。", preferredLanguages: preferredLanguages)
    }

    public static func searchedInBrowser(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        appText("Pesquisei no navegador", "Searched in the browser",
                chinese: "已在浏览器中搜索", preferredLanguages: preferredLanguages)
    }

    /// The app in front could not be read (it may be Versailles itself), so there is nothing to plan from.
    public static func noScreenToPlan(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        appText("Não consegui ler a janela em frente. Clique no app que você quer usar e peça de novo.", "I could not read the window in front. Click the app you want to use and ask again.",
                chinese: "无法读取前台窗口，请点一下要使用的应用后重试。", preferredLanguages: preferredLanguages)
    }

    /// The request asked to fill in data Versailles never types (M16): said before the question or at the end,
    /// so whoever confirms knows the rest of the form stays empty. "Não preencho senha nem cartão."
    public static func withheldData(
        _ kinds: [WithheldRequestData.Kind],
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String? {
        guard !kinds.isEmpty else { return nil }
        let names = kinds.map { kind -> String in
            switch kind {
            case .password: appText("senha", "passwords",
                    chinese: "密码", preferredLanguages: preferredLanguages)
            case .card: appText("cartão", "cards",
                    chinese: "银行卡信息", preferredLanguages: preferredLanguages)
            case .cpf: "CPF"
            case .payment: appText("dados de pagamento", "payment details",
                    chinese: "付款信息", preferredLanguages: preferredLanguages)
            }
        }
        return appText("Não preencho \(joined(names, last: "nem")).", "I don't fill in \(joined(names, last: "or")).",
                chinese: "我不会填写\(names.joined(separator: "、"))。", preferredLanguages: preferredLanguages)
    }

    /// A step failed and nothing after it worked, yet the plan ended with `done` (M13): never "Pronto" over
    /// that. `reason` is the failed step's own words for the person, when there are any.
    public static func requestNotFinished(
        reason: String?,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String {
        let portuguese = isPortuguese(preferredLanguages)
        let lead = appText("Não consegui terminar o pedido.", "I couldn't finish the request.",
                chinese: "未能完成请求。", preferredLanguages: preferredLanguages)
        guard let reason = reason?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty else { return lead }
        // The step's message already says it did not work ("Não consegui concluir essa ação."): one sentence.
        if usesSimplifiedChinese(preferredLanguages) { return reason.hasPrefix("未能") ? reason : lead + reason }
        let alreadyFailure = portuguese
            ? reason.hasPrefix("Não ")
            : ["I couldn", "I could not", "I can't", "I didn't", "I won't"].contains { reason.hasPrefix($0) }
        return alreadyFailure ? reason : lead + " " + reason
    }

    /// The plan wrote into an item that was already open when the request asked for a new one (M8), and the
    /// one new round did not make the item first: nothing was written.
    public static func newItemNotCreated(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        appText("Não consegui criar o item novo, então não escrevi no que já estava aberto.", "I couldn't create the new item, so I didn't write into the one already open.",
                chinese: "无法新建项目，未向原来打开的项目写入内容。", preferredLanguages: preferredLanguages)
    }

    /// The tab asked to close by name was pressed, and the screen does not show it in front: nothing was closed.
    public static func tabNotConfirmed(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        appText("Não consegui confirmar que essa aba ficou na frente, então não fechei nada.", "I couldn't confirm that tab came to the front, so I didn't close anything.",
                chinese: "无法确认目标标签页是否已切到前台，未关闭任何标签页。", preferredLanguages: preferredLanguages)
    }

    /// The tab chosen in the app's tab search did not show in the window's title.
    public static func tabSwitchNotConfirmed(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        appText("Não consegui confirmar que essa aba ficou na frente.", "I couldn't confirm that tab came to the front.",
                chinese: "无法确认目标标签页是否已切到前台。", preferredLanguages: preferredLanguages)
    }

    /// The app's list of open tabs was read and none answers to the name.
    public static func tabNotFound(
        name: String, said: String, preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String {
        appText("Não achei a aba \(asSaid(name, in: said)).", "I couldn't find the \(shortened(name, maxCharacters: 60)) tab.",
                chinese: "找不到名为“\(shortened(name, maxCharacters: 60))”的标签页。", preferredLanguages: preferredLanguages)
    }

    /// A close by name that tabs with different titles answer to: none is closed.
    public static func tabAmbiguous(
        name: String, said: String, preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String {
        appText("Há mais de uma aba \(asSaid(name, in: said)); não fechei nenhuma.", "More than one tab matches \(shortened(name, maxCharacters: 60)); I closed none.",
                chinese: "多个标签页匹配“\(shortened(name, maxCharacters: 60))”，未关闭任何标签页。", preferredLanguages: preferredLanguages)
    }

    /// Asked to close something by a name that neither the page in front, nor another tab of its window, nor an open app has.
    public static func nothingOpenByThatName(
        _ name: String, said: String, preferredLanguages: [String] = Locale.preferredLanguages
    ) -> String {
        let shown = asSaid(name, in: said, quotesOnly: true)
        return appText("Não achei nenhuma aba desta janela nem app aberto com o nome \(shown). Não fechei nada.", "I found no tab in this window and no open app called \(shown). I closed nothing.",
                chinese: "当前窗口没有匹配的标签页，也没有名为“\(shown)”的已打开应用。未关闭任何内容。", preferredLanguages: preferredLanguages)
    }

    /// The name with the article and the spelling the person's request had ("do Brasil"), or quoted.
    private static func asSaid(_ name: String, in said: String, quotesOnly: Bool = false) -> String {
        let words = said.split(whereSeparator: \.isWhitespace).map { String($0).trimmingCharacters(in: .punctuationCharacters) }
        let plain = words.map { TextNormalizer.normalize($0) }
        let wanted = TextNormalizer.words(TextNormalizer.normalize(name))
        if !wanted.isEmpty, plain.count >= wanted.count {
            for start in 0...(plain.count - wanted.count) where Array(plain[start..<start + wanted.count]) == wanted {
                let spelled = shortened(words[start..<start + wanted.count].joined(separator: " "), maxCharacters: 60)
                if !quotesOnly, start > 0, ["de", "da", "do", "das", "dos"].contains(plain[start - 1]) {
                    return "\(words[start - 1].lowercased()) \(spelled)"
                }
                return "“\(spelled)”"
            }
        }
        return "“\(shortened(name, maxCharacters: 60))”"
    }

    /// The model asked for a step more times than the request: it ran as many as were asked, and the person can ask for more.
    public static func repeatedOnce(times: Int = 1, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        guard times == 1 else {
            return appText("Fiz isso \(times) vezes, como você pediu. Se era para repetir mais, peça de novo.", "I did that \(times) times, as you asked. If you wanted more, ask again.",
                    chinese: "已按要求执行 \(times) 次。如需继续，请再次发出请求。", preferredLanguages: preferredLanguages)
        }
        return appText("Fiz isso uma vez só. Se era para repetir, peça de novo.", "I did that only once. If you wanted it repeated, ask again.",
                chinese: "只执行了一次。如需重复，请再次发出请求。", preferredLanguages: preferredLanguages)
    }

    /// The text was written into a field, and right after it the field did not hold it (N3): it lost the focus or
    /// cleared itself. Starts with "Não consegui", so the end of the turn says it as it is (M13).
    public static func textNotKept(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        appText("Não consegui deixar o texto no campo: ele ficou vazio ou não mudou.", "I couldn't keep the text in the field: it ended up empty or unchanged.",
                chinese: "未能保留输入的文字，输入框为空或内容未发生变化。", preferredLanguages: preferredLanguages)
    }

    // MARK: - One item of the screen

    /// "Curti o post de Débora Lima." `item` is `ItemRequest.item(named:…)`.
    static func itemDone(_ request: ItemRequest, _ item: String, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        return switch (request.action, request.undoes) {
        case (.like, false): appText("Curti \(item).", "Liked \(item).",
                chinese: "已点赞\(item)。", preferredLanguages: preferredLanguages)
        case (.like, true): appText("Tirei a curtida: \(item).", "Unliked \(item).",
                chinese: "已取消点赞\(item)。", preferredLanguages: preferredLanguages)
        case (.save, false): appText("Salvei \(item).", "Saved \(item).",
                chinese: "已收藏\(item)。", preferredLanguages: preferredLanguages)
        case (.save, true): appText("Tirei \(item) dos itens salvos.", "Removed \(item) from saved items.",
                chinese: "已从收藏中移除\(item)。", preferredLanguages: preferredLanguages)
        case (.repost, false): appText("Repostei \(item).", "Reposted \(item).",
                chinese: "已转发\(item)。", preferredLanguages: preferredLanguages)
        case (.repost, true): appText("Desfiz o repost: \(item).", "Undid the repost of \(item).",
                chinese: "已撤销对\(item)的转发。", preferredLanguages: preferredLanguages)
        case (.comment, _): appText("Publiquei sua resposta: \(item).", "Posted your reply to \(item).",
                chinese: "已发布对\(item)的回复。", preferredLanguages: preferredLanguages)
        case (.follow, false): appText("Agora você segue \(item).", "You now follow \(item).",
                chinese: "已关注\(item)。", preferredLanguages: preferredLanguages)
        case (.follow, true): appText("Você deixou de seguir \(item).", "You no longer follow \(item).",
                chinese: "已取消关注\(item)。", preferredLanguages: preferredLanguages)
        }
    }

    /// Pressing again would take it back, so nothing was pressed.
    static func itemAlreadySo(_ request: ItemRequest, _ item: String, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        return switch (request.action, request.undoes) {
        case (.like, false): appText("Já está curtido.", "It's already liked.",
                chinese: "已经点过赞。", preferredLanguages: preferredLanguages)
        case (.like, true): appText("Não está curtido.", "It isn't liked.",
                chinese: "尚未点赞。", preferredLanguages: preferredLanguages)
        case (.save, false): appText("Já está salvo.", "It's already saved.",
                chinese: "已经收藏。", preferredLanguages: preferredLanguages)
        case (.save, true): appText("Não está nos itens salvos.", "It isn't in your saved items.",
                chinese: "未收藏此项。", preferredLanguages: preferredLanguages)
        case (.repost, false): appText("Você já repostou.", "You already reposted it.",
                chinese: "已经转发过了。", preferredLanguages: preferredLanguages)
        case (.repost, true): appText("Você não repostou esse.", "You haven't reposted it.",
                chinese: "尚未转发。", preferredLanguages: preferredLanguages)
        case (.comment, _): appText("Já está publicado.", "It's already posted.",
                chinese: "已经发布。", preferredLanguages: preferredLanguages)
        case (.follow, false): appText("Você já segue \(item).", "You already follow \(item).",
                chinese: "你已关注\(item)。", preferredLanguages: preferredLanguages)
        case (.follow, true): appText("Você não segue \(item).", "You don't follow \(item).",
                chinese: "你尚未关注\(item)。", preferredLanguages: preferredLanguages)
        }
    }

    /// Several items fit as well: nothing is pressed until the person says which.
    static func chooseItem(_ names: [(name: String, isPerson: Bool)], preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        let pt = isPortuguese(preferredLanguages)
        guard Set(names.map(\.name)).count == names.count, names.allSatisfy({ !$0.name.isEmpty }) else {
            return appText("Há mais de um igual na tela. Diga a posição, como “o primeiro” ou “o segundo”.", "There's more than one like that on the screen. Say its place, like “the first” or “the second”.",
                    chinese: "屏幕上有多个相同的项目。请说出位置，例如“第一个”或“第二个”。", preferredLanguages: preferredLanguages)
        }
        let shown = names.map { item in
            let name = shortened(item.name, maxCharacters: 40)
            if usesSimplifiedChinese(preferredLanguages) { return item.isPerson ? "\(name)发布的内容" : "“\(name)”" }
            return item.isPerson ? (pt ? "o de \(name)" : "the one by \(name)") : "“\(name)”"
        }
        return appText("Qual: \(joined(shown, last: "ou"))?", "Which one: \(joined(shown, last: "or"))?",
                chinese: "请选择：\(shown.joined(separator: "、"))？", preferredLanguages: preferredLanguages)
    }

    /// The person said which one, and it is not on the screen any more, or has nothing to press.
    static func chosenItemGone(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        appText("Esse não está mais na tela. Não fiz nada.", "That one is no longer on the screen. I did nothing.",
                chinese: "该项目已不在屏幕上，未执行任何操作。", preferredLanguages: preferredLanguages)
    }

    /// The button was pressed and the screen has not changed in the time it usually takes.
    static func itemNotConfirmed(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        appText("Cliquei no botão, mas a tela ainda não mostrou a mudança. Confira antes de repetir.", "I clicked the button, but the screen hasn't shown the change yet. Check before asking again.",
                chinese: "已点击按钮，但屏幕尚未显示变化。请先检查再重试。", preferredLanguages: preferredLanguages)
    }

    static func commentLacksText(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        appText("Diga o comentário junto: “comenta nesse post, que lindo”.", "Say the comment along with it: “comment on this post, so nice”.",
                chinese: "请同时说出评论内容，例如“评论这条帖子，真不错”。", preferredLanguages: preferredLanguages)
    }

    static func repostChoiceMissing(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        appText("Cliquei em repostar, mas não vi a opção de confirmar. Confira na tela.", "I clicked repost, but didn't see the option to confirm. Check the screen.",
                chinese: "已点击转发，但没有看到确认选项，请检查屏幕。", preferredLanguages: preferredLanguages)
    }

    static func replyFieldMissing(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        appText("O campo da resposta não apareceu. Não escrevi nada.", "The reply field didn't show up. I wrote nothing.",
                chinese: "回复框没有出现，未写入任何内容。", preferredLanguages: preferredLanguages)
    }

    static func replyFieldTaken(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        appText("O campo da resposta já tem um texto. Não mexi nele.", "The reply field already has text in it. I left it alone.",
                chinese: "回复框里已有文字，未作更改。", preferredLanguages: preferredLanguages)
    }

    static func replyNotPublished(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        appText("Escrevi a resposta, mas não publiquei: não achei o botão de publicar pronto.", "I wrote the reply but didn't post it: I couldn't find the post button ready.",
                chinese: "已写好回复，但找不到可用的发布按钮，尚未发布。", preferredLanguages: preferredLanguages)
    }

    private static func shortened(_ text: String, maxCharacters: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > maxCharacters else { return trimmed }
        return String(trimmed.prefix(maxCharacters - 1)) + "…"
    }

    private static func joined(_ names: [String], last conjunction: String) -> String {
        guard let final = names.last, names.count > 1 else { return names.first ?? "" }
        return names.dropLast().joined(separator: ", ") + " \(conjunction) " + final
    }
}
