import Foundation

/// The question a confirmation asks, in plain words: what will be done, to which item, with which value.
///
/// The retest of 21/12/2026 (M10) read "executar a ação de acessibilidade Name:lixo Target:0x0 Selector:",
/// "definir o valor de um campo em Ardia (Maria: página de teste de…" and "pressionar delete em Notas": the raw
/// action, a window title cut in the middle, and never the item or the value. Now: "Apagar a nota “Teste
/// Versailles”?", "Escrever “Maria” no campo “Nome” em Ardia?". Only a long value is cut, and a value bound for a
/// password field is never shown. The whole question goes through `PrivacyRedactor`.
public enum ConfirmationQuestion {
    /// Longest value shown before it is cut.
    static let valueLimit = 40
    /// Longest item name shown before it is cut.
    static let nameLimit = 60

    public static func text(
        for action: Action, context: SafetyContext, preferredLanguages languages: [String] = Locale.preferredLanguages
    ) -> String {
        if usesSimplifiedChinese(languages) {
            return PrivacyRedactor().redactText(chinese(action, context: context)).text
        }
        let question = localizedText("pt", "en", languages) == "pt"
            ? portuguese(action, context: context) : english(action, context: context)
        return PrivacyRedactor().redactText(question).text
    }

    /// The question about an item of the screen: whose it is, and all that would be published in it.
    ///
    /// - Parameters:
    ///   - name: how the page calls the item, or who wrote it. Only shown.
    ///   - opens: the press only opens the place to write or to choose; nothing is sent by it.
    public static func text(
        for request: ItemRequest, named name: String, isPerson: Bool, opens: Bool,
        preferredLanguages languages: [String] = Locale.preferredLanguages
    ) -> String {
        let isPortuguese = localizedText("pt", "en", languages) == "pt"
        let name = cut(name, limit: nameLimit) ?? ""
        let item = request.item(named: name, isPerson: isPerson, portuguese: isPortuguese)
        let written = quoted(cut(request.text, limit: publishedLimit)) ?? ""
        if usesSimplifiedChinese(languages) {
            let object = request.chineseItem(named: name, isPerson: isPerson)
            let question = switch (request.action, request.undoes) {
            case (.comment, _) where opens: "要打开\(object)的回复框吗？"
            case (.comment, _): "要给\(object)回复\(written)吗？"
            case (.like, false): "要点赞\(object)吗？"
            case (.like, true): "要取消对\(object)的点赞吗？"
            case (.save, false): "要收藏\(object)吗？"
            case (.save, true): "要将\(object)移出收藏吗？"
            case (.repost, false): "要转发\(object)吗？"
            case (.repost, true): "要撤销对\(object)的转发吗？"
            case (.follow, false): "要关注\(object)吗？"
            case (.follow, true): "要取消关注\(object)吗？"
            }
            return PrivacyRedactor().redactText(question).text
        }
        /// "De" and "a" joined to the article of the item.
        func of(_ item: String) -> String { item.hasPrefix("o ") ? "d" + item : item.hasPrefix("a ") ? "d" + item : "de " + item }
        func to(_ item: String) -> String { item.hasPrefix("o ") ? "a" + item : item.hasPrefix("a ") ? "à" + item.dropFirst() : "a " + item }
        let question = switch (request.action, request.undoes) {
        case (.comment, _) where opens: isPortuguese ? "Abrir a resposta \(to(item))?" : "Open the reply to \(item)?"
        case (.comment, _):
            isPortuguese ? "Responder \(to(isPerson && !name.isEmpty ? name : item)) com \(written)?"
                : "Reply to \(isPerson && !name.isEmpty ? name : item) with \(written)?"
        case (.like, false): isPortuguese ? "Curtir \(item)?" : "Like \(item)?"
        case (.like, true): isPortuguese ? "Tirar a curtida \(of(item))?" : "Unlike \(item)?"
        case (.save, false): isPortuguese ? "Salvar \(item)?" : "Save \(item)?"
        case (.save, true): isPortuguese ? "Tirar \(item) dos itens salvos?" : "Remove \(item) from saved items?"
        case (.repost, false): isPortuguese ? "Repostar \(item)?" : "Repost \(item)?"
        case (.repost, true): isPortuguese ? "Desfazer o repost \(of(item))?" : "Undo the repost of \(item)?"
        case (.follow, false): isPortuguese ? "Seguir \(item)?" : "Follow \(item)?"
        case (.follow, true): isPortuguese ? "Deixar de seguir \(item)?" : "Unfollow \(item)?"
        }
        return PrivacyRedactor().redactText(question).text
    }
    /// What other people will read is shown whole: a request has at most 80 words (`ItemRequest.read`).
    private static let publishedLimit = 1_000

    private static func portuguese(_ action: Action, context: SafetyContext) -> String {
        let target = context.target
        var item = Item(target: target)
        if item.named == nil, target.element == nil, SafetyTextAnalysis.isFocusedKeyboardAction(action) {
            // The field that would take the keys is not known: say so, it is why this is asked.
            item.named = "um campo de destino desconhecido"
        }
        let place = placeName(target)
        let inPlace = place.map { " em \($0)" } ?? ""
        let showsValue = !SafetyTextAnalysis.isSecureTextField(target) && !target.isFocusedElementSecure

        if let effect = KeyEffect(action, context: context) {
            let app = target.app.flatMap { cut($0.name, limit: nameLimit) }
            let here = item.impliesApplication ? "" : place.map { " em \($0)" } ?? (item.named == nil ? " no app da frente" : "")
            let from = target.element == nil ? " de um campo desconhecido" : item.named.map { " \(origin(for: item))\($0)" } ?? ""
            switch effect {
            case .quit: return "Encerrar o app \(app ?? "da frente")?"
            case .closeTab: return "Fechar a aba\(place.map { " em \($0)" } ?? " da frente")?"
            case .closeWindow: return "Fechar a janela\(place.map { " em \($0)" } ?? " da frente")?"
            case .moveToTrash: return "Mover \(trashedName(target) ?? "os itens selecionados") para o Lixo?"
            case .copy: return "Copiar\(from)\(here)?"
            case .cut: return "Recortar\(from)\(here)?"
            case .paste: return "Colar\(item.named.map { " \(preposition(for: item))\($0)" } ?? "")\(here)?"
            }
        }
        switch action {
        case let .press(combo) where combo.key == "delete" || combo.key == "forward-delete":
            if let named = item.named { return "Apagar \(named)\(item.impliesApplication ? "" : inPlace)?" }
            return "Apertar \(keyName(combo))\(inPlace)?"
        case let .press(combo):
            let on = item.named.map { " \(preposition(for: item))\($0)" } ?? ""
            return "Apertar \(keyName(combo))\(on)\(item.impliesApplication ? "" : inPlace)?"
        case let .click(_, button, count):
            let verb: String
            switch (button, count) {
            case (.left, 2): verb = "Clicar duas vezes"
            case (.right, _): verb = "Clicar com o botão direito"
            case (.middle, _): verb = "Clicar com o botão do meio"
            case (_, let n) where n > 2: verb = "Clicar \(n) vezes"
            default: verb = "Clicar"
            }
            let on = item.named.map { " \(preposition(for: item))\($0)" } ?? ""
            return "\(verb)\(on)\(item.impliesApplication ? "" : inPlace)\(answered(action, target))?"
        case let .typeText(text, _):
            let what = showsValue ? quoted(cut(text, limit: valueLimit)) ?? "um texto" : "um texto"
            let returns = SafetyTextAnalysis.returnKeyCount(in: text)
            let then = returns == 0 ? "" : returns == 1 ? " e apertar Return" : " e apertar Return \(returns) vezes"
            let into = item.named.map { " \(preposition(for: item))\($0)" } ?? ""
            return "Escrever \(what)\(into)\(inPlace)\(then)?"
        case let .setValue(_, value):
            let what = showsValue ? quoted(cut(value, limit: valueLimit)) ?? "um valor vazio" : "um valor"
            let into = item.named.map { " \(preposition(for: item))\($0)" } ?? " num campo"
            return "Escrever \(what)\(into)\(inPlace)?"
        case let .performElementAction(_, name):
            let actionName = elementActionName(name)
            if deletes(actionName) {
                if let named = item.named { return "Apagar \(named)\(item.impliesApplication ? "" : inPlace)?" }
                return "Apagar um item\(inPlace)?"
            }
            let on = item.named.map { " \(preposition(for: item))\($0)" } ?? ""
            switch actionName {
            case "AXPress", "AXConfirm", "AXPick", nil:
                return "Clicar\(on)\(item.impliesApplication ? "" : inPlace)?"
            case "AXShowMenu":
                return "Abrir o menu\(item.named.map { " de \($0)" } ?? "")\(inPlace)?"
            case "AXIncrement":
                return "Aumentar\(item.named.map { " \($0)" } ?? " o valor")\(inPlace)?"
            case "AXDecrement":
                return "Diminuir\(item.named.map { " \($0)" } ?? " o valor")\(inPlace)?"
            case "AXCancel":
                return "Cancelar\(item.named.map { " \($0)" } ?? "")\(inPlace)?"
            case let custom?:
                return "Usar “\(custom)”\(on)\(item.impliesApplication ? "" : inPlace)?"
            }
        case let .openURL(url):
            if let host = url.host, !host.isEmpty { return "Abrir o site \(host)?" }
            return "Abrir um endereço?"
        case .drag:
            return "Arrastar\(item.named.map { " \($0)" } ?? "")\(inPlace)?"
        case .scroll:
            return "Rolar\(inPlace)?"
        case .moveMouse:
            return "Mover o cursor\(inPlace)?"
        case let .activate(app):
            return "Trazer o app \(cut(app.name, limit: nameLimit) ?? "pedido") para a frente?"
        case let .openApplication(name):
            return "Abrir o app \(cut(name, limit: nameLimit) ?? "pedido")?"
        case .wait:
            return "Aguardar?"
        }
    }

    /// What a key everybody knows does: the question says it instead of the key. Only the words change. What a spoken yes
    /// needs comes from the action (`VoiceApproval`, `SpokenApproval.terms`).
    private enum KeyEffect {
        case quit, closeTab, closeWindow, moveToTrash, copy, cut, paste

        init?(_ action: Action, context: SafetyContext) {
            guard case let .press(combo) = action, combo.modifiers == [.command] else { return nil }
            let app = context.target.app?.bundleID
            switch combo.key {
            case "q": self = .quit
            case "w": self = KnownApplications.isBrowser(app) ? .closeTab : .closeWindow
            case "c": self = .copy
            case "x": self = .cut
            case "v": self = .paste
            case "delete":
                // In a name being edited it erases the text; in the Trash it puts back.
                guard app?.lowercased() == "com.apple.finder", !RiskClassifier.isTextInput(context.target.element),
                      !RiskClassifier.saysForGood(context), !Self.isTrash(context.target.windowTitle) else { return nil }
                self = .moveToTrash
            default: return nil
            }
        }

        private static func isTrash(_ title: String?) -> Bool {
            title.map { ["lixo", "lixeira", "trash", "bin"].contains(TextNormalizer.normalize($0)) } ?? false
        }
    }

    /// The name of what goes to the Trash. With the focus on anything but an item, what goes is the selection.
    private static func trashedName(_ target: TargetContext) -> String? {
        guard let element = target.element, [.row, .cell, .image, .staticText].contains(element.role) else { return nil }
        return quoted(cut(name(of: element), limit: nameLimit))
    }

    /// What the click answers, when the button does not say it: ", em resposta a “Excluir permanentemente 340 itens?”".
    private static func answered(_ action: Action, _ target: TargetContext) -> String {
        guard DialogPurpose.of(action, target: target) != nil, let text = cut(target.dialogText, limit: dialogLimit) else { return "" }
        return ", em resposta a “\(text)”"
    }

    /// The same questions in English. The item goes after the verb with no article to agree with.
    private static func english(_ action: Action, context: SafetyContext) -> String {
        let target = context.target
        let item = EnglishItem(action: action, target: target)
        let named = item.named
        let anyPlace = placeName(target).map { " in \($0)" } ?? ""
        let place = item.impliesApplication ? "" : anyPlace
        let showsValue = !SafetyTextAnalysis.isSecureTextField(target) && !target.isFocusedElementSecure

        if let effect = KeyEffect(action, context: context) {
            let app = target.app.flatMap { cut($0.name, limit: nameLimit) }
            let here = place.isEmpty && named == nil ? " in the app in front" : place
            let from = target.element == nil ? " from an unknown field" : named.map { " from \($0)" } ?? ""
            switch effect {
            // Not "Quit Calculator?": of a question read aloud, two words would be enough to be taken for its echo.
            case .quit: return "Quit the app \(app ?? "in front")?"
            case .closeTab: return "Close the tab\(anyPlace.isEmpty ? " in front" : anyPlace)?"
            case .closeWindow: return "Close the window\(anyPlace.isEmpty ? " in front" : anyPlace)?"
            case .moveToTrash: return "Move \(trashedName(target) ?? "the selected items") to the Trash?"
            case .copy: return "Copy\(from)\(here)?"
            case .cut: return "Cut\(from)\(here)?"
            case .paste: return "Paste\(named.map { " in \($0)" } ?? "")\(here)?"
            }
        }
        switch action {
        case let .press(combo) where combo.key == "delete" || combo.key == "forward-delete":
            if let named { return "Delete \(named)\(place)?" }
            return "Press \(keyName(combo, english: true))\(anyPlace)?"
        case let .press(combo):
            return "Press \(keyName(combo, english: true))\(named.map { " in \($0)" } ?? "")\(place)?"
        case let .click(_, button, count):
            let verb = switch (button, count) {
            case (.left, 2): "Double-click"
            case (.right, _): "Right-click"
            case (.middle, _): "Middle-click"
            default: "Click"
            }
            let times = count > 2 && button == .left ? " \(count) times" : ""
            let answer = DialogPurpose.of(action, target: target) == nil ? nil : cut(target.dialogText, limit: dialogLimit)
            return "\(verb)\(named.map { " \($0)" } ?? "")\(place)\(times)\(answer.map { ", answering “\($0)”" } ?? "")?"
        case let .typeText(text, _):
            let what = showsValue ? quoted(cut(text, limit: valueLimit)) ?? "some text" : "some text"
            let returns = SafetyTextAnalysis.returnKeyCount(in: text)
            let then = returns == 0 ? "" : returns == 1 ? " and press Return" : " and press Return \(returns) times"
            return "Type \(what)\(named.map { " in \($0)" } ?? "")\(anyPlace)\(then)?"
        case let .setValue(_, value):
            // Not "an empty value": the spoken answer reads "empty" as a deletion.
            let what = showsValue ? quoted(cut(value, limit: valueLimit)) ?? "a blank value" : "a value"
            return "Type \(what) in \(named ?? "a field")\(anyPlace)?"
        case let .performElementAction(_, name):
            let actionName = elementActionName(name)
            if deletes(actionName) {
                return "Delete \(named ?? "an item")\(place)?"
            }
            switch actionName {
            case "AXPress", "AXConfirm", "AXPick", nil:
                return "Click\(named.map { " \($0)" } ?? "")\(place)?"
            case "AXShowMenu":
                return "Open the menu\(named.map { " of \($0)" } ?? "")\(anyPlace)?"
            case "AXIncrement":
                return "Increase \(named ?? "the value")\(anyPlace)?"
            case "AXDecrement":
                return "Decrease \(named ?? "the value")\(anyPlace)?"
            case "AXCancel":
                return "Cancel\(named.map { " \($0)" } ?? "")\(anyPlace)?"
            case let custom?:
                return "Use “\(custom)”\(named.map { " on \($0)" } ?? "")\(place)?"
            }
        case let .openURL(url):
            if let host = url.host, !host.isEmpty { return "Open the website \(host)?" }
            return "Open an address?"
        case .drag:
            return "Drag\(named.map { " \($0)" } ?? "")\(anyPlace)?"
        case .scroll:
            return "Scroll\(anyPlace)?"
        case .moveMouse:
            return "Move the pointer\(anyPlace)?"
        case let .activate(app):
            return "Bring \(cut(app.name, limit: nameLimit).map { "the app \($0)" } ?? "the requested app") to the front?"
        case let .openApplication(name):
            return "Open \(cut(name, limit: nameLimit).map { "the app \($0)" } ?? "the requested app")?"
        case .wait:
            return "Wait?"
        }
    }

    /// The target element in English: "the note “Shopping”", "the “Send” button".
    private struct EnglishItem {
        var named: String?
        var impliesApplication = false

        init(action: Action, target: TargetContext) {
            guard let element = target.element else {
                if SafetyTextAnalysis.isFocusedKeyboardAction(action) { named = "an unknown target field" }
                return
            }
            guard let name = ConfirmationQuestion.cut(ConfirmationQuestion.name(of: element), limit: ConfirmationQuestion.nameLimit)
            else { return }
            let quotedName = "“\(name)”"
            switch element.role {
            case .row, .cell:
                let noun = target.app?.bundleID.flatMap { ConfirmationQuestion.englishItemNouns[$0.lowercased()] }
                named = "the \(noun ?? "item") \(quotedName)"
                impliesApplication = noun != nil
            case .textField, .textArea, .comboBox: named = "the \(quotedName) field"
            case .button: named = "the \(quotedName) button"
            case .link: named = "the \(quotedName) link"
            case .checkbox: named = "the \(quotedName) checkbox"
            case .menuItem: named = "the \(quotedName) menu item"
            case .tab: named = "the \(quotedName) tab"
            default: named = quotedName
            }
        }
    }

    private static let englishItemNouns: [String: String] = [
        "com.apple.notes": "note",
        "com.apple.reminders": "reminder",
        "com.apple.mail": "message",
    ]

    private static let dialogLimit = 90

    /// The target element as a phrase: "a nota “Teste Versailles”", "o campo “Nome”", "o botão “Enviar”".
    struct Item {
        var named: String?
        /// The noun already says the app ("a nota" is Notes), so "em Notas" is left out.
        var impliesApplication = false

        init(target: TargetContext) {
            guard let element = target.element,
                  let name = ConfirmationQuestion.cut(ConfirmationQuestion.name(of: element), limit: ConfirmationQuestion.nameLimit)
            else { return }
            let quotedName = "“\(name)”"
            switch element.role {
            case .row, .cell:
                if let noun = ConfirmationQuestion.itemNoun(for: target.app) {
                    named = "\(noun) \(quotedName)"
                    impliesApplication = true
                } else {
                    named = "o item \(quotedName)"
                }
            case .textField, .textArea, .comboBox:
                named = "o campo \(quotedName)"
            case .button: named = "o botão \(quotedName)"
            case .link: named = "o link \(quotedName)"
            case .checkbox: named = "a caixa \(quotedName)"
            case .menuItem: named = "o item de menu \(quotedName)"
            case .tab: named = "a aba \(quotedName)"
            default: named = quotedName
            }
        }
    }

    /// "no campo", "na nota", "em “Enviar”": the contraction that goes before the item phrase.
    private static func preposition(for item: Item) -> String {
        guard let named = item.named else { return "" }
        if named.hasPrefix("o ") || named.hasPrefix("a ") { return "n" }
        if named.hasPrefix("um ") { return "n" }
        return "em "
    }

    /// "do campo", "da nota", "de “Enviar”".
    private static func origin(for item: Item) -> String {
        guard let named = item.named else { return "" }
        return named.hasPrefix("o ") || named.hasPrefix("a ") ? "d" : "de "
    }

    /// What names an element on screen, in the order a person reads it.
    public static func name(of element: ScreenElement) -> String? {
        for candidate in [element.label, element.title, element.placeholder] {
            if let candidate, !candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return candidate }
        }
        switch element.role {
        case .staticText, .row, .cell:
            return element.value
        default:
            return nil
        }
    }

    /// Apps whose list items have a name of their own, keyed by lowercased bundle identifier.
    private static let itemNouns: [String: String] = [
        "com.apple.notes": "a nota",
        "com.apple.reminders": "o lembrete",
        "com.apple.mail": "a mensagem",
    ]

    static func itemNoun(for app: AppRef?) -> String? {
        app?.bundleID.flatMap { itemNouns[$0.lowercased()] }
    }

    /// Where it happens: the app, and the site for a web page. Never the window title, which can be anything.
    private static func placeName(_ target: TargetContext) -> String? {
        let app = target.app.flatMap { cut($0.name, limit: nameLimit) }
        let host = target.url?.host.flatMap { $0.isEmpty ? nil : $0 }
        switch (app, host) {
        case let (app?, host?): return "\(app) (\(host))"
        case let (app?, nil): return app
        case let (nil, host?): return host
        default: return nil
        }
    }

    /// "Name:lixo Target:0x0 Selector:(null)" (an app's own action, as macOS describes it) reads "lixo".
    static func elementActionName(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("Name:") {
            var name = trimmed.dropFirst("Name:".count)
            if let end = name.range(of: " Target:") { name = name[..<end.lowerBound] }
            return cut(String(name), limit: nameLimit)
        }
        return cut(trimmed, limit: nameLimit)
    }

    private static let deletingActionWords = [
        "apagar", "apaga", "excluir", "exclui", "remover", "remove", "lixo", "lixeira", "delete", "trash", "eliminar",
    ]

    static func deletes(_ actionName: String?) -> Bool {
        guard let name = actionName.map(TextNormalizer.normalize) else { return false }
        return deletingActionWords.contains { name.contains($0) }
    }

    private static func keyName(_ combo: KeyCombo, english: Bool = false) -> String {
        var parts: [String] = []
        if combo.modifiers.contains(.control) { parts.append("⌃") }
        if combo.modifiers.contains(.option) { parts.append("⌥") }
        if combo.modifiers.contains(.shift) { parts.append("⇧") }
        if combo.modifiers.contains(.command) { parts.append("⌘") }
        let names: [String: String] = [
            "return": "Return", "enter": "Enter", "delete": "Delete", "forward-delete": english ? "Forward Delete" : "Delete para a frente",
            "escape": "Esc", "tab": "Tab", "space": english ? "Space" : "Espaço", "up": "↑", "down": "↓", "left": "←", "right": "→",
            "home": "Home", "end": "End", "page-up": "Page Up", "page-down": "Page Down",
        ]
        let key = names[combo.key] ?? combo.key.uppercased()
        return parts.isEmpty ? key : parts.joined() + key
    }

    private static func quoted(_ text: String?) -> String? {
        text.map { "“\($0)”" }
    }

    /// One line, no invisible characters, and at most `limit` characters, the cut marked with "…".
    static func cut(_ text: String?, limit: Int) -> String? {
        guard let text else { return nil }
        let line = text
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let scalars = line.unicodeScalars.filter { scalar in
            switch scalar.value {
            case 0x00AD, 0x200B...0x200F, 0x202A...0x202E, 0x2060...0x206F, 0xFEFF: false
            default: !CharacterSet.controlCharacters.contains(scalar)
            }
        }
        let clean = String(String.UnicodeScalarView(scalars))
        guard !clean.isEmpty else { return nil }
        guard clean.count > limit else { return clean }
        return String(clean.prefix(limit - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }

    private static func chinese(_ action: Action, context: SafetyContext) -> String {
        let target = context.target
        let place = placeName(target).map { "在“\($0)”中" } ?? ""
        let label = target.element.flatMap { cut(name(of: $0), limit: nameLimit) }
        let name = quoted(label) ?? ""
        let role: String = switch target.element?.role {
        case .textField, .textArea, .comboBox: "输入框"
        case .button: "按钮"
        case .link: "链接"
        case .checkbox: "复选框"
        case .menuItem: "菜单项"
        case .tab: "标签页"
        case .cell, .row:
            switch target.app?.bundleID?.lowercased() {
            case "com.apple.notes": "备忘录"
            case "com.apple.mail": "邮件"
            case "com.apple.reminders": "提醒事项"
            default: "项目"
            }
        default: ""
        }
        let item = name + role
        let field = item.isEmpty ? "未知输入框" : item
        let canShow = !SafetyTextAnalysis.isSecureTextField(target) && !target.isFocusedElementSecure
        if let effect = KeyEffect(action, context: context) {
            switch effect {
            case .quit: return "要退出\(quoted(cut(target.app?.name, limit: nameLimit)) ?? "前台应用")吗？"
            case .closeTab: return "要\(place)关闭当前标签页吗？"
            case .closeWindow: return "要\(place)关闭当前窗口吗？"
            case .moveToTrash: return "要将\(trashedName(target) ?? "所选项目")移到废纸篓吗？"
            case .copy: return "要\(place)复制\(field)中的所选内容吗？"
            case .cut: return "要\(place)剪切\(field)中的所选内容吗？"
            case .paste: return "要\(place)将剪贴板内容粘贴到\(field)吗？"
            }
        }
        switch action {
        case let .press(combo):
            if !name.isEmpty, ["delete", "forward-delete"].contains(combo.key) {
                return "要\(place)删除\(item)吗？"
            }
            return "要\(place)对\(field)按下 \(keyName(combo, english: true)) 吗？"
        case let .click(_, button, count):
            let verb = switch button {
            case .left: count == 2 ? "双击" : "点击"
            case .right: "右键点击"
            case .middle: "用中键点击"
            }
            let times = count > 1 && verb != "双击" ? " \(count) 次" : ""
            let dialog = DialogPurpose.of(action, target: target) == nil ? nil : cut(target.dialogText, limit: dialogLimit)
            let prefix = dialog.map { "针对“\($0)”，" } ?? ""
            return "\(prefix)要\(place)\(verb)\(item.isEmpty ? "目标位置" : item)\(times)吗？"
        case let .typeText(text, _):
            let value = canShow ? quoted(cut(text, limit: valueLimit)) ?? "文字" : "文字"
            let count = SafetyTextAnalysis.returnKeyCount(in: text)
            let enter = count > 0 ? "，并按 \(count) 次回车键" : ""
            return "要\(place)向\(field)输入\(value)\(enter)吗？"
        case let .setValue(_, value):
            let shown = canShow ? quoted(cut(value, limit: valueLimit)) ?? "空值" : "指定值"
            return "要\(place)将\(field)设为\(shown)吗？"
        case let .performElementAction(_, raw):
            let actionName = elementActionName(raw)
            let object = item.isEmpty ? "该项目" : item
            if deletes(actionName) { return "要\(place)删除\(object)吗？" }
            let verb = switch actionName {
            case "AXPress", "AXPick", "AXConfirm", nil: "点击\(object)"
            case "AXShowMenu": "打开\(object)的菜单"
            case "AXIncrement": "增大\(object)的值"
            case "AXDecrement": "减小\(object)的值"
            case "AXCancel": "取消\(object)"
            case let custom?: "对\(object)执行“\(custom)”"
            }
            return "要\(place)\(verb)吗？"
        case let .openURL(url): return url.host.map { "要打开网站“\($0)”吗？" } ?? "要打开这个地址吗？"
        case .drag: return "要\(place)拖动\(item.isEmpty ? "目标" : item)吗？"
        case .scroll: return "要\(place)滚动页面吗？"
        case .moveMouse: return "要\(place)移动指针吗？"
        case let .activate(app): return "要将\(quoted(cut(app.name, limit: nameLimit)) ?? "应用")切到前台吗？"
        case let .openApplication(app): return "要打开\(quoted(cut(app, limit: nameLimit)) ?? "应用")吗？"
        case .wait: return "要等待吗？"
        }
    }
}
