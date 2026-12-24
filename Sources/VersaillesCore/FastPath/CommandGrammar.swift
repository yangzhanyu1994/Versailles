import Foundation

/// Result of matching the instant-command grammar (fastpath.md §3, §5).
public enum CommandMatch: Sendable, Equatable {
    /// Exactly one command closes locally.
    case local([Action])
    /// Grammar matched but the target is ambiguous/unresolved.
    case decision(FastPathReason)
    /// Grammar matched and the answer is a sentence, not an action: nothing is clicked and no model is asked
    /// (an application that is not installed, two applications for one name, an address that is not web).
    case clarify(FastPathClarification)
    /// Grammar did not close; the caller decides planner vs ignore.
    case noMatch(FastPathReason)
    /// A screen command that closes locally and is resolved on the screen by the caller (`ScreenIntent`).
    case intent(ScreenIntent)
}

/// The instant-command grammar (fastpath.md §3): one verb + at most one named target.
public struct CommandGrammar: Sendable {
    /// Current config snapshot (aliases are looked up per call so tests can vary them).
    public var config: FastPathConfig
    let appResolver: (any FastPathApplicationResolving)?

    public init(
        config: FastPathConfig = .default,
        appResolver: (any FastPathApplicationResolving)? = nil
    ) {
        self.config = config
        self.appResolver = appResolver
    }

    // MARK: - helpers

    private func combo(_ key: String, _ modifiers: [Modifier] = []) -> Action? {
        comboAction(key: key, modifiers: modifiers)
    }

    private func comboAction(key: String, modifiers: [Modifier] = []) -> Action? {
        guard let combo = try? KeyCombo(key: key, modifiers: Set(modifiers)) else { return nil }
        return .press(combo)
    }

    private func pressLine(_ action: Action?) -> Bool { action != nil }

    /// Canonical line for an action, or nil when it cannot serialize.
    private func line(_ action: Action) -> String? { try? action.line }

    // MARK: - entry point

    /// Matches at most one instant command against already-normalized words.
    /// `originalRemainder` carries the un-normalized tail for literal `type` text.
    public func parse(
        normalized: String,
        originalRemainder: String?,
        snapshot: AccessibilitySnapshot?,
        lastActionLine: String?
    ) -> CommandMatch {
        let words = TextNormalizer.words(normalized)
        guard !words.isEmpty else { return .noMatch(.incompleteUtterance) }
        let joined = words.joined(separator: " ")

        // Chinese verbs need no whitespace. Resolve the entire object exactly so that
        // negations, quoted instructions and compound requests cannot match a prefix.
        if let action = chineseOpening(joined, original: originalRemainder) {
            return .local([action])
        }

        // --- locate-by-description: "acha o botão de enviar" needs semantic
        // aiming (choice/box) — the label copy "Enviar" exists, but aiming by
        // description is the DecisionProvider's job (fastpath.md §3.5, §5).
        if words.first == "acha" || words.first == "encontra" || words.first == "find" || words.first == "locate" {
            return .decision(.unresolvedTarget)
        }

        // --- screen commands said whole: full screen, play/pause, seek, leaving the media, continuous scroll
        if let intent = MediaCommands.intent(words: words) { return .intent(intent) }

        // --- composite guard: two action verbs joined by "e"/"and" -> planner/decision
        if isComposite(words) { return .noMatch(.compositeCommand) }

        // "vai para o fim da página", "volta para o topo": before the scroll phrases, which would read "desce a
        // pagina ate o fim" as one short scroll.
        if let action = pageEndAction(words: words, front: snapshot?.app) { return .local([action]) }

        // "volta para o X", "switch to X": before the scroll phrases, which would take "muda pro X e rola pra
        // baixo" for one scroll.
        if let result = switchCommand(words: words) { return result }

        // --- scroll (a scroll with a trailing task tail -> decision, corpus #95/#171)
        if hasScrollTail(words) { return .decision(.openEndedTask) }
        switch scrollMatch(words: words) {
        case let .scroll(action)?: return .local([action])
        case .otherClause?: return .noMatch(.compositeCommand)
        case nil: break
        }
        // "desce", "sobe um pouco": a short scroll said alone.
        if let action = shortScrollAction(joined: joined) { return .local([action]) }
        // "mais", "de novo" right after a scroll: the same scroll again.
        if FollowUpRequest.repeats(words), let last = lastActionLine, last.hasPrefix("scroll "),
           let action = Action(line: last) {
            return .local([action])
        }
        if joined == "rola" || joined == "scroll" || joined == "scrowl" {
            return .noMatch(.incompleteUtterance)
        }

        // --- navigation phrases (exact / contains-key-phrase)
        if let action = navigationAction(normalized: normalized, words: words) { return .local([action]) }

        // --- close/minimize/maximize window-level shortcuts (no app argument)
        if let action = windowAction(normalized: normalized) { return .local([action]) }

        // --- undo/redo
        if let action = undoRedoAction(joined: joined) { return .local([action]) }

        // --- repeat last action (incl. legacy corpus lines like "press pagedown")
        if joined == "de novo" || joined == "repete" || joined == "outra vez"
            || joined == "again" || joined == "repeat that" || joined == "repete isso"
            || joined == "repete isso por favor" || joined == "outra vez por favor" {
            if let last = lastActionLine {
                if let action = Action(line: last) { return .local([Self.repeated(action, front: snapshot?.app)]) }
                // Legacy corpus spelling (e.g. "press pagedown"): normalize to the
                // current KeyName raw value before parsing.
                let normalized = normalizeLegacyPressLine(last)
                if let action = Action(line: normalized) { return .local([action]) }
                return .decision(.noReferent)
            }
            return .decision(.noReferent)
        }

        // --- open / go to
        if let result = openAction(words: words, joined: joined, originalRemainder: originalRemainder) { return result }

        // --- close everything / close all windows (`planner`: multi-step, §5)
        if joined == "fecha tudo" || joined == "close everything" || joined == "close all" {
            return .noMatch(.openEndedTask)
        }
        // --- close or quit a named app, a window or a tab
        if let result = closeCommand(words: words, original: originalRemainder, snapshot: snapshot) { return result }
        // --- close something else (a thing on the screen) -> decision
        if words.first == "fecha", words.count >= 2, !isTabClose(words) {
            return .decision(.unresolvedTarget)
        }
        // --- paste/copy/force-close named targets -> decision (FastPath does not aim)
        if words.first == "cola" || words.first == "copia" || joined.hasPrefix("forca o fechamento") {
            return .decision(.unresolvedTarget)
        }

        // --- press keys
        if let result = pressAction(words: words, joined: joined) { return result }

        // --- type literal text (original remainder preserves accents)
        if let result = typeAction(normalized: normalized, words: words, originalRemainder: originalRemainder) {
            return result
        }

        // --- click by snapshot label
        if let result = clickAction(words: words, snapshot: snapshot) { return result }

        return .noMatch(.noMatch)
    }

    // MARK: - composite detection

    private func isComposite(_ words: [String]) -> Bool {
        guard words.count >= 5 else { return false }
        // "abre o Safari e digita ..." / "open Safari and type ..."
        for index in words.indices where words[index] == "e" || words[index] == "and" {
            let before = words[..<index]
            let after = words[(index + 1)...]
            if actionVerbCount(Array(before)) >= 1, actionVerbCount(Array(after)) >= 1 {
                return true
            }
            // "abre o terminal e o Safari" / "open the terminal and Safari":
            // same verb opening two app resolves -> composite.
            if (before.first == "abre" || before.first == "open" || before.first == "abra"),
               !after.isEmpty {
                return true
            }
        }
        return false
    }

    /// Scroll + sequenced task tail is not one instant command -> decision.
    /// Covers "e rola pra cima depois" / "and scroll up after that": a leading
    /// turn-fragment ("e"/"and") followed by a scroll verb, plus a trailing
    /// sequencer token (depois/after/then/em seguida) beyond the scroll phrase.
    private func hasScrollTail(_ words: [String]) -> Bool {
        guard case .scroll? = scrollMatch(words: words) else { return false }
        let joined = words.joined(separator: " ")
        let tails = [" depois", "depois", " after that", " after", " em seguida", " then"]
        let hasTail = tails.contains { joined.hasSuffix($0) }
        let hasTurnLead = words.first == "e" || words.first == "and"
        return hasTail && (hasTurnLead || joined.hasSuffix(" depois") || joined.contains(" after that"))
    }

    // Volume is not handled here: `MediaCommands` reads it as a `ScreenIntent`, `FastPathEngine` adds a volume
    // reason, and the caller presses the volume keys of `KeyName`.

    /// Normalizes a legacy corpus action line ("press pagedown") to the
    /// current KeyName spellings so `Action(line:)` can parse it.
    private func normalizeLegacyPressLine(_ line: String) -> String {
        var result = line
        let map: [(String, String)] = [
            ("press pagedown", "press page-down"),
            ("press pageup", "press page-up"),
            ("press cmd+[", "press cmd+left-bracket"),
            ("press cmd+]", "press cmd+right-bracket"),
            ("press cmd+plus", "press cmd+equal")
        ]
        for (old, new) in map where result == old { result = new }
        return result
    }

    private func actionVerbCount(_ words: [String]) -> Int {
        let verbs: Set<String> = [
            "abre", "abra", "open", "fecha", "close", "digita", "escreve", "type", "write",
            "rola", "scroll", "clica", "click", "aperta", "pressiona", "press", "manda", "send"
        ]
        return words.filter { verbs.contains(fuzzyVerb($0)) }.count
    }

    /// Maps common STT mis-hearings of command verbs to the canonical verb.
    private func fuzzyVerb(_ word: String) -> String {
        switch word {
        case "clik", "clique", "clicar": return "click"
        case "scrowl", "escrola": return "scroll"
        case "rola", "rolar": return "rola"
        case "abrindo": return word // gerund never counts (fastpath.md §4)
        default: return word
        }
    }

    // MARK: - scroll

    /// A scroll phrase said alone (with at most politeness or a sequencer around it), or said next to another
    /// clause ("rola pra baixo, rola pra cima", "scroll down, click the first video"), which is not one scroll.
    private enum ScrollMatch {
        case scroll(Action)
        case otherClause
    }

    private func shortScrollAction(joined: String) -> Action? {
        let down: Set<String> = ["desce", "desce mais", "desce um pouco", "desce mais um pouco", "desce um pouquinho"]
        let up: Set<String> = ["sobe", "sobe mais", "sobe um pouco", "sobe mais um pouco", "sobe um pouquinho"]
        if down.contains(joined) { return .scroll(target: .focused, dx: 0, dy: -400) }
        if up.contains(joined) { return .scroll(target: .focused, dx: 0, dy: 400) }
        return nil
    }

    private func scrollMatch(words: [String]) -> ScrollMatch? {
        guard let action = scrollAction(words: words) else { return nil }
        let joined = words.joined(separator: " ")
        // The words around the scroll phrase: another action verb (or a screen command) there is another
        // clause, never something to drop.
        let phrases = scrollPhrases.down + scrollPhrases.up
        for phrase in phrases {
            let extra: String
            if joined == phrase {
                return .scroll(action)
            } else if joined.hasPrefix(phrase + " ") {
                extra = String(joined.dropFirst(phrase.count + 1))
            } else if joined.hasSuffix(" " + phrase) {
                extra = String(joined.dropLast(phrase.count + 1))
            } else {
                continue
            }
            let extraWords = MediaCommands.expandingFullScreen(TextNormalizer.words(extra))
            if extraWords.contains(where: { MediaCommands.clauseVerbs.contains(fuzzyVerb($0)) }) {
                return .otherClause
            }
        }
        return .scroll(action)
    }

    private var scrollPhrases: (down: [String], up: [String]) {
        (
            ["rola para baixo", "rola pra baixo", "rola pra baixu", "rola para baixu",
             "desce a pagina", "scroll down", "scrowl down", "rola para baixo agora"],
            ["rola para cima", "rola pra cima", "sobe a pagina",
             "scroll up", "scrowl up", "rola para cima agora", "rola pra cima agora"]
        )
    }

    private func scrollAction(words: [String]) -> Action? {
        let (downPhrases, upPhrases) = scrollPhrases
        let joined = words.joined(separator: " ")
        if downPhrases.contains(where: { fuzzyContains(joined, $0) }) {
            return .scroll(target: .focused, dx: 0, dy: -400)
        }
        if upPhrases.contains(where: { fuzzyContains(joined, $0) }) {
            return .scroll(target: .focused, dx: 0, dy: 400)
        }
        return Self.spokenScroll(words)
    }

    /// Verbs of a spoken scroll, by the way they go ("rola"/"role" need a direction).
    static let scrollEitherWayVerbs: Set<String> = ["rola", "role", "rolar", "scroll", "scrowl"]
    static let scrollDownVerbs: Set<String> = ["desce", "desca", "descer"]
    static let scrollUpVerbs: Set<String> = ["sobe", "suba", "subir"]
    /// What is scrolled, after an article ("a página", "o feed", "the page"): kinds of place, never a site.
    static let scrollPlaces: Set<String> = [
        "pagina", "tela", "site", "feed", "lista", "janela", "timeline", "documento", "conversa", "texto",
        "page", "screen", "list", "window", "document", "conversation",
    ]
    static let scrollPlaceArticles: Set<String> = ["a", "o", "essa", "esse", "esta", "este", "the", "this"]

    /// A scroll said whole in any of the usual shapes: "Role a página para baixo", "desça a tela", "suba",
    /// "scroll the page up". A scroll verb, at most an article and a kind of place, then the way (needed after
    /// "rola"/"role"; "desce" and "sobe" carry it). Courtesy around it is allowed; any other word makes it
    /// something else, so "rola a página até o comentário" is never scrolled blindly. Voice test, 21/12/2026:
    /// "Role a página para baixo" matched no fixed phrase.
    static func spokenScroll(_ input: [String]) -> Action? {
        var words = ArraySlice(input)
        let courtesy: Set<String> = ["por", "favor", "please", "agora", "now", "rapido", "ai", "so", "ok", "entao"]
        while let first = words.first, courtesy.contains(first) { words = words.dropFirst() }
        while let last = words.last, courtesy.contains(last) { words = words.dropLast() }
        guard let verb = words.first else { return nil }
        words = words.dropFirst()
        if words.count >= 2, let article = words.first, scrollPlaceArticles.contains(article),
           scrollPlaces.contains(words[words.startIndex + 1]) {
            words = words.dropFirst(2)
        }
        // "Suba mais para cima", "desce para baixo mais um pouco", "scroll further down": how much, around the way.
        words = withoutAmount(words)
        let down: Bool?
        switch Array(words) {
        case []: down = nil
        case ["pra", "baixo"], ["para", "baixo"], ["pro", "baixo"], ["abaixo"], ["down"]: down = true
        case ["pra", "cima"], ["para", "cima"], ["pro", "alto"], ["acima"], ["up"]: down = false
        default: return nil
        }
        let goesDown: Bool
        if scrollDownVerbs.contains(verb) {
            guard down != false else { return nil }
            goesDown = true
        } else if scrollUpVerbs.contains(verb) {
            guard down != true else { return nil }
            goesDown = false
        } else if scrollEitherWayVerbs.contains(verb), let down {
            goesDown = down
        } else {
            return nil
        }
        return .scroll(target: .focused, dx: 0, dy: goesDown ? -400 : 400)
    }

    private static let scrollAmounts: [[String]] = [
        ["um", "pouco"], ["um", "pouquinho"], ["a", "little"], ["a", "bit"], ["a", "little", "bit"], ["some"], ["mais"], ["more"], ["further"], ["farther"],
    ]

    private static func withoutAmount(_ words: ArraySlice<String>) -> ArraySlice<String> {
        var words = words
        while let amount = scrollAmounts.first(where: { words.starts(with: $0) }) { words = words.dropFirst(amount.count) }
        while let amount = scrollAmounts.first(where: { words.suffix($0.count).elementsEqual($0) }) { words = words.dropLast(amount.count) }
        return words
    }

    private func fuzzyContains(_ text: String, _ phrase: String) -> Bool {
        if text == phrase { return true }
        // Allow a leading politeness/adverb word ("rapido rola pra baixo",
        // "please scroll down") and a trailing sequencer tail
        // ("rola pra cima depois", "scroll up after that" — hasScrollTail
        // intercepts those before this becomes a local scroll).
        if text.hasSuffix(" " + phrase) { return true }
        if text.hasPrefix(phrase + " ") { return true }
        return false
    }

    // MARK: - navigation

    private func navigationAction(normalized: String, words: [String]) -> Action? {
        let joined = normalized
        // New/close tab, back/forward, page, zoom, reload (checked before generic open/close).
        let table: [(phrase: String, key: String, mods: [Modifier])] = [
            ("nova aba", "t", [.command]),
            ("aba nova", "t", [.command]),
            ("new tab", "t", [.command]),
            ("fecha a aba", "w", [.command]),
            ("fecha esta aba", "w", [.command]),
            ("close tab", "w", [.command]),
            ("close this tab", "w", [.command]),
            ("pagina abaixo", "page-down", []),
            ("pajina abaixo", "page-down", []),
            ("next page", "page-down", []),
            ("proxima pagina", "page-down", []),
            ("pagina acima", "page-up", []),
            ("previous page", "page-up", []),
            ("pagina anterior", "page-up", []),
            ("voltar para a pagina anterior", "left-bracket", [.command]),
            ("volta para a pagina anterior", "left-bracket", [.command]),
            ("go back", "left-bracket", [.command]),
            ("voltar", "left-bracket", [.command]),
            ("volta", "left-bracket", [.command]),
            ("go forward", "right-bracket", [.command]),
            ("avanca", "right-bracket", [.command]),
            ("recarrega a pagina", "r", [.command]),
            ("atualiza a pagina", "r", [.command]),
            ("reload the page", "r", [.command]),
            ("reload page", "r", [.command]),
            ("aumenta o zoom", "equal", [.command]),
            ("zoom mais", "equal", [.command]),
            ("zoom in", "equal", [.command]),
            ("diminui o zoom", "minus", [.command]),
            ("zoom menos", "minus", [.command]),
            ("zoom out", "minus", [.command])
        ]
        // Exact phrase wins; "pode voltar, por favor" style tails fall back to verb-first checks.
        for row in table where joined == row.phrase {
            return combo(row.key, row.mods)
        }
        // "volta" / "voltar" bare, politeness tails, and "now close the tab".
        // Politeness tails may or may not survive engine lead-in stripping
        // ("pode voltar, por favor"); accept the normalized tail any way.
        if joined == "volta" || joined == "voltar" || joined == "pode voltar"
            || joined == "pode voltar por favor" || joined == "voltar por favor" {
            return combo("left-bracket", [.command])
        }
        if joined == "now close the tab" || joined == "close the tab" {
            return combo("w", [.command])
        }
        if joined == "avanca" { return combo("right-bracket", [.command]) }
        return nil
    }

    // MARK: - window shortcuts

    private func windowAction(normalized: String) -> Action? {
        switch normalized {
        case "minimiza esta janela", "minimize this window", "minimiza a janela":
            return combo("m", [.command])
        case "maximiza esta janela", "maximize this window", "maximiza a janela":
            // Full-screen toggle: cmd+ctrl+f (fastpath.md corpus).
            return combo("f", [.command, .control])
        case "seleciona tudo", "select all":
            return combo("a", [.command])
        case "salva o arquivo", "save the file":
            return combo("s", [.command])
        case "imprime isso", "print this":
            return combo("p", [.command])
        default:
            return nil
        }
    }

    // MARK: - undo/redo

    private func undoRedoAction(joined: String) -> Action? {
        switch joined {
        case "desfaz", "desfazer", "desfaiz", "undo", "desfaz isso":
            return combo("z", [.command])
        case "refaz", "refazer", "redo":
            return combo("z", [.command, .shift])
        default:
            return nil
        }
    }

    // MARK: - tab close helper

    private func isTabClose(_ words: [String]) -> Bool {
        let joined = words.joined(separator: " ")
        return joined.contains("aba") || joined.contains("tab")
    }

    // MARK: - open / go to

    /// Endings that only say the app is on this computer: "no meu Mac", "no Mac", "neste Mac", "no computador",
    /// "on my Mac". Kept when nothing else is left ("abre o Mac" stays as it is).
    private static let thisComputerTails: [[String]] = [
        ["aqui", "no", "meu", "mac"], ["no", "meu", "mac"], ["aqui", "no", "mac"], ["no", "mac"], ["neste", "mac"],
        ["nesse", "mac"], ["do", "meu", "mac"], ["no", "meu", "computador"], ["no", "computador"],
        ["on", "my", "mac"], ["on", "the", "mac"], ["on", "this", "mac"], ["on", "my", "computer"],
    ]

    static func strippingThisComputer(_ rest: [String]) -> [String] {
        for tail in thisComputerTails where rest.count > tail.count && Array(rest.suffix(tail.count)) == tail {
            return Array(rest.dropLast(tail.count))
        }
        return rest
    }

    private func openAction(words: [String], joined: String, originalRemainder: String?) -> CommandMatch? {
        let openVerbs: Set<String> = ["abre", "abra", "abrir", "open"]
        let goVerbs: Set<String> = ["vai", "go"]

        // Polite wrappers handled by caller stripping; here require verb-first.
        guard let first = words.first else { return nil }
        let isOpen = openVerbs.contains(first)
        let isGo = goVerbs.contains(first)
        guard isOpen || isGo else { return nil }

        var rest = Array(words.dropFirst())
        if isGo {
            if rest.first == "para" || rest.first == "to" || rest.first == "for" { rest.removeFirst() }
            if let firstRest = rest.first, firstRest == "o" || firstRest == "a" { rest.removeFirst() }
        }
        if isOpen {
            rest = TextNormalizer.words(TextNormalizer.stripLeadingArticle(rest.joined(separator: " ")))
        }
        // `rest` is a tail of `words` here; the politeness tail then cuts it from the end. Where the object
        // sits in `words` tells which of the original's own words it is.
        let objectStart = words.count - rest.count
        // Trailing politeness: "abre o terminal, por favor" -> strip "por favor"/"please".
        rest = stripPolitenessTail(rest)
        // "abre as notas no meu Mac": the computer it runs on adds nothing to the app's name.
        if isOpen { rest = Self.strippingThisComputer(rest) }

        guard !rest.isEmpty else { return .noMatch(.incompleteUtterance) }
        let object = rest.joined(separator: " ")
        // The object as it was written or said, with its own spelling, punctuation and dots; nil when the
        // original cannot be cut cleanly.
        let originalObject = OriginalAlignment(words: words, original: originalRemainder)
            .originalText(wordRange: objectStart..<(objectStart + rest.count))
            .map(Self.trimmedObject)

        // An address: "abre o site example.com", "abre example.com". Only the web opens; a scheme that is
        // not http or https is refused with a sentence.
        if isOpen, let address = addressMatch(rest: rest, original: originalObject) { return address }

        // "abre o site da X", "a página do X", "the X website": a site by its name, never an app of that name.
        if let site = siteNamed(rest: rest, object: object) { return site }

        // "abre a pasta Downloads": a folder of the system, in the file manager; any other folder is the planner's.
        if let folder = folderNamed(rest: rest) { return folder }

        // "abre uma aba nova" / quantified tabs.
        if object == "aba nova" || object == "nova aba" || object == "uma aba nova" || object == "new tab" {
            if let action = combo("t", [.command]) { return .local([action]) }
        }
        // Quantity > 1 ("abre 3 abas", "abre tres abas"): decision (fastpath.md §5).
        if rest.count >= 2, rest[0].count > 0, rest[0].allSatisfy({ $0.isNumber }),
           let n = Int(rest[0]), n > 1, object.contains("aba") || object.contains("tab") {
            return .decision(.unresolvedTarget)
        }
        if object.contains("abas") || object.contains("tabs") {
            // "abre 3 abas" single-command quantified plural -> decision.
            if rest.first?.allSatisfy({ $0.isNumber }) == true { return .decision(.unresolvedTarget) }
        }
        // New tab with verb: "open a new tab" (rest already article-stripped).
        if object == "new tab" || object == "aba nova" {
            if let action = combo("t", [.command]) { return .local([action]) }
        }

        // URL: the normalizer drops "://" and "." ("google com", "https example com news").
        // Detect the host from the normalized object before any app alias:
        // a trailing known TLD token joined to the previous token is a host,
        // and "https/http" prefix means a full URL whose path follows.
        if let action = urlFromNormalizedObject(rest: rest, originalRest: nil) {
            // ... except that a recognizer writes "WhatsApp" as "whats app", and ".app" is a domain: an
            // installed app of that name wins, and one that only sounds like it opens too.
            if let appResolver, rest.first != "https", rest.first != "http" {
                if let app = appResolver.resolveApplication(named: object) ?? similarApplication(to: object) {
                    return .local([.openApplication(name: app.displayName)])
                }
            }
            return .local([action])
        }

        // "abre o navegador": the system's default browser, never one picked by name (L8).
        if Self.browserObjects.contains(object), let browser = appResolver?.defaultBrowser() {
            return .local([.openApplication(name: browser.displayName)])
        }

        // An injected installed-app catalog resolves locally. The display name
        // stays in the action so RiskClassifier sees installers/password managers.
        let isCommonWord = Self.isCommonWord(object)
        if let appResolver {
            let whole = appResolver.application(wholeNamed: object)
            // "Gmail" is no spelling of Mail.
            if whole == nil, let service = SearchSites.service(named: rest) { return .local([.openURL(service)]) }
            if let app = isCommonWord ? whole : appResolver.resolveApplication(named: object) {
                return .local([.openApplication(name: app.displayName)])
            }
            // "Vai para o meio", "abre um app": no app is meant by a word that only resembles its name.
            if isCommonWord { return .decision(.unresolvedTarget) }
            // A legacy alias is only a fallback for spellings absent from the
            // catalog's own alias table; an explicit catalog rejection is final.
            if !appResolver.hasApplicationAlias(object) {
                // Two or more apps answer to the name equally well ("System" for System Settings and System
                // Information): ask which, never pick one for the person. A name that is clearly closer to one
                // app has already opened it above.
                if !Self.positionWords.contains(object) {
                    let tied = appResolver.tiedApplications(for: object)
                    if tied.count > 1 { return .clarify(.chooseApplication(heard: object, tied)) }
                }
                let canonical = config.appAliases[object] ?? fuzzyAlias(object)
                if let canonical, let app = appResolver.resolveApplication(named: canonical) {
                    return .local([.openApplication(name: app.displayName)])
                }
                // Sounds like an installed app but is not one for sure ("Notchon" for "Notion"): open the closest
                // one, with no question (the person decided an installed app opens without confirmation), and
                // never hand the name to the screen, where something with a similar name could be clicked
                // instead. With several equally close apps `similarApplications` lists the likeliest first;
                // the pill shows the name of the one opened.
                if let app = similarApplication(to: object) {
                    return .local([.openApplication(name: app.displayName)])
                }
            }
            // No installed app, but a site of the table by its name ("abre o YouTube"): its home page, locally.
            if let site = SearchSites.site(named: rest) { return .local([.openURL(site.home)]) }
            // No installed app, but a short name the browser's history knows as a site ("Abre o X para mim",
            // voice test 21/12/2026): that site's home page, locally. Never a kind of thing ("abre a nota X") or a
            // position ("abre o primeiro"); an installed app of that name has already opened above.
            if isOpen, let site = historySite(named: rest) { return .local([.openURL(site)]) }
            // The name matches no installed app, not even by ear (issue #90): say so, with the name as it was
            // given, and neither click the screen nor ask a model about it.
            if isOpen, let name = missingApplicationName(rest: rest, original: originalObject) {
                return .clarify(.applicationNotFound(name: name))
            }
            return .decision(.unresolvedTarget)
        }

        // App alias (exact normalized key), then fuzzy alias for STT errors.
        if let canonical = config.appAliases[object] {
            return .local([.openApplication(name: canonical)])
        }
        if let service = SearchSites.service(named: rest) { return .local([.openURL(service)]) }
        if !isCommonWord, let canonical = fuzzyAlias(object) {
            return .local([.openApplication(name: canonical)])
        }

        // A site of the table by its name ("abre o YouTube"): its home page, locally. Opening a site never
        // depends on reading the window in front.
        if let site = SearchSites.site(named: rest) { return .local([.openURL(site.home)]) }

        // Single-token unknown app name: decision (do not guess installed apps, §3.1).
        if rest.count == 1 {
            return .decision(.unresolvedTarget)
        }
        // Multi-word unknown object ("o aplicativo que eu uso para editar video",
        // "o bloco de notas"): decision.
        return .decision(.unresolvedTarget)
    }

    /// The site asked for as a site ("o site da X", "a página de X", "X website", "X's site"): the table's or the
    /// history's home page, and with neither the request is the planner's, which sees the screen. It is never
    /// taken for an installed app, nor for an item on the screen. Nil when no site was asked for.
    private func siteNamed(rest: [String], object: String) -> CommandMatch? {
        guard rest.count >= 2, let first = rest.first, let last = rest.last else { return nil }
        var name: [String]
        if ["site", "website", "pagina"].contains(first), Self.ofWords.contains(rest[1]) {
            name = Array(rest.dropFirst(2))
        } else if first == "site" || first == "website" {
            name = Array(rest.dropFirst())
        } else if last == "website" || last == "site" {
            // An app really called "… Site" opens as any other.
            if appResolver?.resolveExactApplication(named: object) != nil { return nil }
            name = Array(rest.dropLast())
            // "X's site": the apostrophe became a space.
            if name.count > 1, name.last == "s" { name.removeLast() }
        } else {
            return nil
        }
        if let site = SearchSites.site(named: name) { return .local([.openURL(site.home)]) }
        if let site = historySite(named: name) { return .local([.openURL(site)]) }
        return .noMatch(.openEndedTask)
    }

    /// The name after an opening verb: no article, no "por favor", no "no meu Mac".
    private func openedName(_ words: [String]) -> [String] {
        let rest = TextNormalizer.words(TextNormalizer.stripLeadingArticle(words.joined(separator: " ")))
        return Self.strippingThisComputer(stripPolitenessTail(rest))
    }

    /// What opens when `words` are, whole, the name of an installed app, of a site of the table or of a site of the
    /// browser's history; nil for anything else. Never by ear, by part of a name or by asking.
    func wholeNameOpening(_ words: [String]) -> Action? {
        let name = openedName(words)
        guard !name.isEmpty else { return nil }
        if let app = appResolver?.resolveExactApplication(named: name.joined(separator: " ")) {
            return .openApplication(name: app.displayName)
        }
        // "Chrome", "calendario".
        if let app = appResolver?.application(wholeNamed: name.joined(separator: " ")) { return .openApplication(name: app.displayName) }
        return tabSite(name).map(Action.openURL)
    }

    /// The home page of the site a tab's asked name is, by the table or the browser's history; nil when it is none.
    func tabSite(_ words: [String]) -> URL? {
        SearchSites.site(named: words)?.home ?? SearchSites.service(named: words) ?? historySite(named: words)
    }

    /// Whether `words` could be a site's name in the browser's history, once it is read: "o X", "o site do X".
    func couldNameASite(_ words: [String]) -> Bool {
        var name = openedName(words)
        if let first = name.first, ["site", "website", "pagina"].contains(first) {
            name.removeFirst()
            if let next = name.first, Self.ofWords.contains(next) { name.removeFirst() }
        }
        return Self.isSiteName(name)
    }

    /// A short name that is no kind of thing ("a nota X") and no position ("o primeiro").
    private static func isSiteName(_ words: [String]) -> Bool {
        (1...2).contains(words.count) && !positionWords.contains(words.joined(separator: " "))
            && !words.contains(where: nonApplicationHeads.contains)
    }

    private static let ofWords: Set<String> = ["da", "do", "de", "das", "dos", "of"]

    /// The home page of a short name the browser's history knows as a site. Never a kind of thing ("a nota X") or a
    /// position ("o primeiro").
    private func historySite(named words: [String]) -> URL? {
        let name = words.joined(separator: " ")
        guard Self.isSiteName(words), let site = appResolver?.knownSite(named: name),
              ["http", "https"].contains(site.scheme?.lowercased()) else { return nil }
        return site
    }

    /// Words that name a position or a reference in the thing being talked about ("abre o primeiro e-mail",
    /// "open the last one"), never an application. They are ordinary words of the language, and one of them
    /// can sound like an app's name ("primeiro" and "Premiere"), so they are never taken for an app by ear.
    /// An app that is really called so still opens: only the by-ear match is skipped.
    static let positionWords: Set<String> = [
        "primeiro", "primeira", "segundo", "segunda", "terceiro", "terceira", "quarto", "quarta", "quinto",
        "quinta", "sexto", "sexta", "setimo", "oitavo", "nono", "decimo", "ultimo", "ultima", "penultimo",
        "proximo", "proxima", "anterior", "seguinte", "outro", "outra", "mesmo", "mesma", "novo", "nova",
        "first", "second", "third", "fourth", "fifth", "last", "next", "previous", "other", "same", "new",
    ]

    /// Ordinary words of the language that sound like an app's name ("meio" and Mail): only an app really called so opens.
    static let commonWords: Set<String> = [
        "meio", "app", "aplicativo", "programa", "site", "pagina", "inicio", "comeco", "fim", "final", "topo", "coisa", "negocio", "lugar", "casa",
        "aula", "aulas", "trabalho", "rua",
        "middle", "application", "program", "website", "page", "start", "beginning", "end", "top", "bottom", "thing", "class", "work", "street",
    ]
    static func isCommonWord(_ word: String) -> Bool {
        commonWords.contains(word) || OpenMicrophoneFilter.house.contains(word) || OpenMicrophoneFilter.family.contains(word)
    }

    /// The installed app whose name sounds most like `object` when it is none for sure, or nil.
    private func similarApplication(to object: String) -> FastPathApplication? {
        guard let appResolver, !Self.positionWords.contains(object) else { return nil }
        return appResolver.similarApplications(to: object).first
    }

    private func stripPolitenessTail(_ words: [String]) -> [String] {
        var rest = words
        var changed = true
        while changed {
            changed = false
            while let last = rest.last, last == "favor" || last == "please" || last == "por" {
                rest.removeLast()
                if last == "por", rest.last == "favor" { rest.removeLast() }
                changed = true
            }
            if rest.suffix(2).map({ $0 }) == ["por", "favor"] { rest.removeLast(2); changed = true }
            // Benefactive tail: "abre o Elyra pra mim" / "open Safari for me".
            let tail = Array(rest.suffix(2))
            if rest.count > 2, tail == ["pra", "mim"] || tail == ["para", "mim"] || tail == ["for", "me"] {
                rest.removeLast(2)
                changed = true
            }
        }
        return rest
    }


    // MARK: - an application that is not installed

    /// Nouns that name a kind of thing to open, or a kind of app, and never one app: with one of them first,
    /// the request is not "open the app called X" and goes on as before ("abre a nota Compras", "abre o site do
    /// banco", "abre o arquivo relatório", "abre o navegador").
    static let nonApplicationHeads: Set<String> = [
        // Things inside apps or on disk.
        "nota", "notas", "arquivo", "arquivos", "pasta", "pastas", "documento", "documentos", "doc", "docs",
        "aba", "abas", "janela", "janelas", "guia", "guias", "link", "links", "pagina", "paginas", "url", "endereco",
        "mensagem", "mensagens", "email", "emails", "e", "conversa", "conversas", "chat", "contato", "contatos",
        "evento", "eventos", "lembrete", "lembretes", "foto", "fotos", "imagem", "imagens", "video", "videos",
        "musica", "musicas", "playlist", "menu", "painel", "resultado", "resultados", "atalho", "projeto",
        "planilha", "apresentacao", "slide", "relatorio", "download", "downloads", "lixeira", "area",
        "site", "sites", "website", "web",
        "note", "notes", "file", "files", "folder", "folders", "document", "documents", "tab", "tabs", "window",
        "windows", "page", "pages", "message", "messages", "conversation", "contact", "contacts", "event",
        "events", "reminder", "reminders", "photo", "photos", "image", "images", "song", "songs", "result",
        "results", "shortcut", "project", "spreadsheet", "presentation", "report", "trash",
        // A kind of app, not its name.
        "navegador", "browser", "internet", "editor", "leitor", "reader", "player", "tocador", "gerenciador",
        "manager", "cliente", "client", "visualizador", "viewer", "calendario", "calendar", "aplicativos",
        "apps", "applications", "programas",
        // Words that point at something said or shown, or ask a question: never a name.
        "isso", "isto", "aquilo", "esse", "essa", "este", "esta", "aquele", "aquela", "meu", "minha", "seu",
        "sua", "que", "qual", "quais", "quem", "onde", "como", "this", "that", "my", "your", "what", "which",
    ]

    /// What "the browser" is called after "abre", normalized and without the article.
    static let browserObjects: Set<String> = [
        "navegador", "navegador padrao", "navegador de internet", "navegador da internet", "navegador web",
        "meu navegador", "browser", "web browser", "default browser", "internet browser", "my browser",
        "the browser",
    ]

    /// Words that say "app" before the name: "abre o app Photoshop Mágico".
    private static let applicationNouns: Set<String> = [
        "app", "aplicativo", "aplicacao", "programa", "application", "program",
    ]

    /// Words that mean the object is a whole sentence, not a name.
    private static let sentenceWords: Set<String> = [
        "que", "eu", "voce", "uso", "usar", "quero", "preciso", "para", "pra", "com", "e", "depois", "then", "and",
        "quando", "onde", "como", "porque",
    ]

    /// The name of the app asked for when the request reads as "open the app called X" and X is none, as the
    /// person gave it (spelling, accents and capitals kept); nil for every other kind of request.
    private func missingApplicationName(rest: [String], original: String?) -> String? {
        var words = rest
        var name = original
        if let first = words.first, Self.applicationNouns.contains(first), words.count > 1 {
            words.removeFirst()
            name = name.flatMap { Self.droppingFirstToken($0) }
        }
        guard let head = words.first, (1...4).contains(words.count) else { return nil }
        if Self.nonApplicationHeads.contains(head) || Self.positionWords.contains(head) { return nil }
        if words.contains(where: Self.sentenceWords.contains) { return nil }
        // A site the table knows by name ("abre o YouTube") is not an app request either.
        if SearchSites.isKnownSite(words: words) { return nil }
        // Digits alone, or a name that has a dot, a slash or a tilde, is a number, a file or an address.
        if words.allSatisfy({ $0.allSatisfy(\.isNumber) }) { return nil }
        let shown = name ?? words.joined(separator: " ")
        if shown.contains("/") || shown.contains("~") || shown.contains("@") || shown.contains("\\") { return nil }
        if Self.hasInnerDot(shown) { return nil }
        let cleaned = shown.trimmingCharacters(in: Self.objectEdges)
        guard !cleaned.isEmpty, cleaned.count <= 60 else { return nil }
        return cleaned
    }

    private static let objectEdges = CharacterSet(charactersIn: " ,;.!?\"'“”‘’()").union(.whitespacesAndNewlines)

    /// The object with the punctuation of the sentence taken off both ends.
    static func trimmedObject(_ text: String) -> String {
        text.trimmingCharacters(in: objectEdges)
    }

    private static func droppingFirstToken(_ text: String) -> String? {
        let tokens = text.split(whereSeparator: \.isWhitespace)
        guard tokens.count > 1 else { return nil }
        return tokens.dropFirst().joined(separator: " ")
    }

    /// A dot with a letter or a digit on each side ("example.com", "relatorio.pdf", "1.5").
    private static func hasInnerDot(_ text: String) -> Bool {
        let chars = Array(text)
        guard chars.count >= 3 else { return false }
        for index in 1..<(chars.count - 1) where chars[index] == "." {
            if (chars[index - 1].isLetter || chars[index - 1].isNumber)
                && (chars[index + 1].isLetter || chars[index + 1].isNumber) { return true }
        }
        return false
    }

    // MARK: - a web address

    /// Words that say "site" before an address: "abre o site example.com".
    private static let siteWords: Set<String> = ["site", "website", "pagina", "page"]

    /// "abre o site example.com", "abre example.com", "abre https://example.com/a": the page opens in the
    /// default browser, through the same `open-url` as a search, and the step passes the safety gate as any
    /// other. Needs the word "site" or something shaped like a domain (a dot and a valid top-level domain).
    /// Only http and https: "javascript:", "file:", "data:" and any other scheme are refused with a sentence.
    private func addressMatch(rest: [String], original: String?) -> CommandMatch? {
        var words = rest
        var text = original
        var saidSite = false
        if let first = words.first, Self.siteWords.contains(first), words.count > 1 {
            saidSite = true
            words.removeFirst()
            text = text.flatMap { Self.droppingFirstToken($0) }
        }
        // The address is one word in the original; "site do banco" is not one.
        if let text, !text.contains(where: \.isWhitespace) {
            if let scheme = Self.unsupportedScheme(of: text) { return .clarify(.unsupportedAddress(scheme: scheme)) }
            if let url = WebAddress.url(from: text, saidSite: saidSite) { return .local([.openURL(url)]) }
            return nil
        }
        // No original to read (a test, a recognizer): "example com" after the normalizer took the dot.
        if text == nil, words.count == 2, let url = WebAddress.url(host: words[0] + "." + words[1], saidSite: saidSite) {
            return .local([.openURL(url)])
        }
        return nil
    }

    /// The scheme of "scheme:rest" when it is not http or https: letters, digits, "+" or "-" before the colon,
    /// and something after it that is not just a port number ("localhost:3000").
    static func unsupportedScheme(of text: String) -> String? {
        guard let colon = text.firstIndex(of: ":") else { return nil }
        let scheme = String(text[..<colon])
        let after = text[text.index(after: colon)...]
        guard let first = scheme.first, first.isLetter, first.isASCII,
              scheme.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "+" || $0 == "-") }),
              !after.isEmpty, !after.allSatisfy(\.isNumber) else { return nil }
        let lowered = scheme.lowercased()
        return lowered == "http" || lowered == "https" ? nil : lowered
    }

    private func openURLAction(host: String) -> Action? {
        var h = host
        if h.hasPrefix("https://") { return URL(string: h).map(Action.openURL) }
        if h.hasPrefix("http://") { return URL(string: h).map(Action.openURL) }
        h = "https://" + h
        return URL(string: h).map(Action.openURL)
    }

    /// Rebuilds a host/URL from the normalized object tokens (dots lost).
    /// "google com" -> google.com; "https example com news" -> https://example.com/news.
    private func urlFromNormalizedObject(rest: [String], originalRest: String?) -> Action? {
        _ = originalRest
        let tlds: Set<String> = ["com", "org", "net", "io", "dev", "br", "co", "ai", "app", "site", "online"]
        guard rest.count >= 2 else { return nil }
        // Full URL with scheme word: https example com news [...]
        if rest.first == "https" || rest.first == "http" {
            let scheme = rest[0]
            let after = Array(rest.dropFirst())
            guard after.count >= 2, tlds.contains(after[1]) else { return nil }
            var host = after[0] + "." + after[1]
            let path = Array(after.dropFirst(2))
            if !path.isEmpty { host += "/" + path.joined(separator: "/") }
            return openURLAction(host: scheme + "://" + host)
        }
        // Bare host: exactly "<label> <tld>" (2 tokens), no path. The host
        // label is kept as one word even when the normalizer split it at a
        // dot ("youtube com" stays two tokens — handled here because rest[0]
        // is the full label).
        if rest.count == 2, tlds.contains(rest[1]) {
            return openURLAction(host: rest[0] + "." + rest[1])
        }
        // "vai para o youtube com" style: the spoken host splits into a
        // sub-label before the TLD ("youtube com" after articles stripped);
        // rest[0] may itself be a dotted label already handled below.
        // Bare host with dotted token preserved (normalize kept it).
        if rest.count == 1, rest[0].contains(".") {
            return openURLAction(host: rest[0])
        }
        return nil
    }

    private func fuzzyAlias(_ object: String) -> String? {
        // STT-error tolerance for known aliases (edit distance <= 3 on the key).
        var bestDistance = Int.max
        var bestTargets: Set<String> = []
        for (key, target) in config.appAliases where key.count >= 4 {
            let distance = editDistance(object, key)
            guard distance <= 3 else { continue }
            if distance < bestDistance {
                bestDistance = distance
                bestTargets = [target]
            } else if distance == bestDistance {
                bestTargets.insert(target)
            }
        }
        return bestTargets.count == 1 ? bestTargets.first : nil
    }

    private func editDistance(_ a: String, _ b: String) -> Int {
        let aChars = Array(a), bChars = Array(b)
        if aChars.isEmpty { return bChars.count }
        if bChars.isEmpty { return aChars.count }
        var previous = Array(0...bChars.count)
        for i in 1...aChars.count {
            var current = [i] + Array(repeating: 0, count: bChars.count)
            for j in 1...bChars.count {
                let cost = aChars[i - 1] == bChars[j - 1] ? 0 : 1
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
            }
            previous = current
        }
        return previous[bChars.count]
    }

    // MARK: - press keys

    private func pressAction(words: [String], joined: String) -> CommandMatch? {
        let pressVerbs: Set<String> = ["pressiona", "aperta", "aperte", "press"]
        guard let first = words.first, pressVerbs.contains(first) else { return nil }
        let rest = Array(words.dropFirst())
        guard !rest.isEmpty else { return .noMatch(.incompleteUtterance) }

        // Canonical token form: "cmd+t", "escape", "pagedown" style single token.
        if rest.count == 1 {
            if let action = parseComboToken(rest[0]) { return .local([action]) }
            return .decision(.unresolvedTarget)
        }
        // Spoken form: modifiers + final key ("command shift p", "cmd t").
        var modifiers: [Modifier] = []
        var keyToken: String?
        for token in rest {
            switch token {
            case "cmd", "command", "comando": modifiers.append(.command)
            case "shift": modifiers.append(.shift)
            case "option", "alt", "opt": modifiers.append(.option)
            case "control", "ctrl": modifiers.append(.control)
            case "fn", "function": modifiers.append(.function)
            default: keyToken = token
            }
        }
        guard let key = keyToken, let action = spokenKeyAction(key: key, modifiers: modifiers) else {
            return .decision(.unresolvedTarget)
        }
        return .local([action])
    }

    /// Parses a canonical combo token such as `cmd+t`, `escape`, `cmd+[` legacy spelling.
    private func parseComboToken(_ token: String) -> Action? {
        // Legacy corpus spellings normalized to current KeyName raw values.
        let legacy: [String: String] = [
            "pagedown": "page-down", "pageup": "page-up",
            "plus": "equal", "-": "minus", "[": "left-bracket", "]": "right-bracket"
        ]
        if let mapped = legacy[token], let action = comboAction(key: mapped) { return action }
        if KeyCombo.isValidKeyName(token), let action = comboAction(key: token) { return action }
        let parts = token.split(separator: "+").map(String.init)
        guard parts.count >= 2, let last = parts.last else { return nil }
        var mods: [Modifier] = []
        for part in parts.dropLast() {
            switch part {
            case "cmd", "command": mods.append(.command)
            case "ctrl", "control": mods.append(.control)
            case "opt", "option", "alt": mods.append(.option)
            case "shift": mods.append(.shift)
            case "fn", "function": mods.append(.function)
            default: return nil
            }
        }
        let key = legacy[last] ?? last
        return comboAction(key: key, modifiers: mods)
    }

    private func spokenKeyAction(key: String, modifiers: [Modifier]) -> Action? {
        let spoken: [String: String] = [
            "escape": "escape", "esc": "escape", "return": "return", "enter": "return",
            "tab": "tab", "space": "space", "espaco": "space", "delete": "delete",
            "backspace": "delete", "home": "home", "end": "end",
            "pageup": "page-up", "pagedown": "page-down",
            "up": "up", "down": "down", "left": "left", "right": "right",
            "mais": "equal", "plus": "equal", "menos": "minus",
            "f1": "f1", "f2": "f2", "f3": "f3", "f4": "f4", "f5": "f5", "f6": "f6",
            "f7": "f7", "f8": "f8", "f9": "f9", "f10": "f10", "f11": "f11", "f12": "f12"
        ]
        if let mapped = spoken[key] { return comboAction(key: mapped, modifiers: modifiers) }
        if key.count == 1 { return comboAction(key: key, modifiers: modifiers) }
        if KeyCombo.isValidKeyName(key) { return comboAction(key: key, modifiers: modifiers) }
        return nil
    }

    // MARK: - type

    /// The most words typed as they are; more may be something to write.
    static let longestDictation = 12

    private func typeAction(normalized: String, words: [String], originalRemainder: String?) -> CommandMatch? {
        let typeVerbs: Set<String> = ["digita", "digite", "escreve", "escreva", "type", "write"]
        guard let first = words.first, typeVerbs.contains(first) else { return nil }

        // Named-field targeting ("digita X no campo de busca", "escreve '...' no campo de notas"):
        // the FastPath does not aim -> decision.
        if normalized.contains(" no campo") || normalized.contains(" em campo") || normalized.contains("into the field") {
            return .decision(.unresolvedTarget)
        }
        // "na busca", "in the Name field": the place is never typed as if it were part of the text.
        if let originalRemainder, FieldTypingRequest.read(originalRemainder)?.isCertain == true {
            return .decision(.unresolvedTarget)
        }
        // Long composed text ("escreve um e-mail para o chefe...") -> planner (§5).
        if let originalTail = originalRemainder {
            // The remainder still carries the type verb ("digita olá mundo"):
            // drop it so the literal tail is exactly the dictated text.
            var tail = originalTail.trimmingCharacters(in: .whitespaces)
            let verbTokens = tail.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
            if verbTokens.count == 2 {
                let head = TextNormalizer.normalize(String(verbTokens[0]))
                if ["digita", "digite", "escreve", "escreva", "type", "write"].contains(head) {
                    tail = String(verbTokens[1]).trimmingCharacters(in: .whitespaces)
                }
            }
            if !tail.isEmpty {
                // Quoted literal tail is always local.
                if tail.hasPrefix("\"") || tail.hasPrefix("'") {
                    let literal = unquote(tail)
                    if !literal.isEmpty { return .local([.typeText(text: literal, into: nil)]) }
                }
                // Unquoted tail: short dictation is local; long prose with
                // composition intent ("um e-mail", "pedindo") goes to planner.
                let lower = TextNormalizer.normalize(tail)
                let compositionMarkers = ["um e-mail", "uma mensagem", "pedindo", "asking"]
                if compositionMarkers.contains(where: { lower.contains($0) }) {
                    return .noMatch(.openEndedTask)
                }
                // N1: text asked for somewhere new ("num documento novo …") is never typed where the
                // focus is, and text to be composed ("um poema", "uma carta", "um texto sobre …") is not
                // dictation: both go on, never as a literal `type` into the field in front.
                if NewItemRequest.requestedKind(in: tail) != nil || WrittenComposition.isComposition(tail) {
                    return .noMatch(.openEndedTask)
                }
                if lower.split(separator: " ").count <= Self.longestDictation {
                    return .local([.typeText(text: tail, into: nil)])
                }
                return .noMatch(.openEndedTask)
            }
        }
        return .noMatch(.openEndedTask)
    }

    private func unquote(_ text: String) -> String {
        var value = text.trimmingCharacters(in: .whitespaces)
        if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 {
            value = String(value.dropFirst().dropLast())
        } else if value.hasPrefix("'"), value.hasSuffix("'"), value.count >= 2 {
            value = String(value.dropFirst().dropLast())
        }
        return value
    }

    // MARK: - click

    private func clickAction(words: [String], snapshot: AccessibilitySnapshot?) -> CommandMatch? {
        let clickVerbs: Set<String> = ["clica", "clique", "click", "clik"]
        guard let first = words.first, clickVerbs.contains(first) else { return nil }

        var rest = Array(words.dropFirst())
        if rest.first == "em" || rest.first == "on" || rest.first == "no" || rest.first == "na" {
            rest.removeFirst()
        }
        // "clica no botao Salvar": drop role word, keep the label.
        if rest.first == "botao" || rest.first == "button" {
            rest.removeFirst()
        }
        rest = TextNormalizer.words(TextNormalizer.stripLeadingArticle(rest.joined(separator: " ")))
        guard !rest.isEmpty else { return .noMatch(.incompleteUtterance) }
        let label = rest.joined(separator: " ")

        // Description instead of label ("botao de fechar da janela") -> decision.
        if label.contains(" de ") || label.contains(" da ") || label.contains(" do ")
            || label.hasPrefix("botao de") || label.hasPrefix("button") && label.contains(" de ") {
            return .decision(.unresolvedTarget)
        }

        guard let snapshot else { return .decision(.noMatch) }
        // With no press to ask for, the mouse presses it, and needs to know where it is.
        func canBePressed(_ element: ScreenElement) -> Bool {
            element.actions.contains("AXPress") || (element.isPressable && element.frame != nil)
        }
        // Exact label match first (title/label normalized equality); placeholder
        // only breaks an otherwise-absent tie — a control whose label differs
        // ("Salvar rascunho") must not shadow the exact "Salvar".
        let titleOrLabelMatches = snapshot.elements.filter { element in
            guard element.isEnabled, canBePressed(element) else { return false }
            let candidates = [element.title, element.label]
                .compactMap { $0 }
                .map { TextNormalizer.normalize($0) }
            return candidates.contains(label)
        }
        let matches: [ScreenElement]
        if !titleOrLabelMatches.isEmpty {
            matches = titleOrLabelMatches
        } else {
            matches = snapshot.elements.filter { element in
                guard element.isEnabled, canBePressed(element) else { return false }
                let ph = element.placeholder.map { TextNormalizer.normalize($0) }
                return ph == label
            }
        }
        if matches.count == 1, let only = matches.first {
            return .local([.click(target: .element(only.id), button: .left, count: 1)])
        }
        if matches.isEmpty { return .decision(.noMatch) }
        return .decision(.multipleMatches)
    }
}

extension CommandGrammar {
    private func chineseOpening(_ text: String, original: String?) -> Action? {
        guard text.contains("打开") || text.contains("启动") else { return nil }
        if let original, original.contains(where: { "？?「」“”‘’".contains($0) }) { return nil }
        var command = text[...]
        for lead in ["请帮我", "麻烦你", "帮我", "请"] where command.hasPrefix(lead) {
            command = command.dropFirst(lead.count).drop(while: \.isWhitespace)
            break
        }
        guard command.hasPrefix("打开") || command.hasPrefix("启动") else { return nil }
        let name = String(command.dropFirst(2).drop(while: \.isWhitespace))
        guard !name.isEmpty else { return nil }
        if let id = config.appAliases[name] { return .openApplication(name: id) }
        if let app = appResolver?.resolveExactApplication(named: name) {
            return .openApplication(name: app.displayName)
        }
        return nil
    }
}
