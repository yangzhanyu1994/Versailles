import Foundation
import VersaillesRuntime

/// Settings › Voice › "Words you use", without the screen: what each key and each paste does to the list. Every change is
/// saved at once, and the next listening reads it.
struct PersonalWordsEditor {
    enum Problem: Equatable { case tooLong, noLetter, full }

    /// What did not go in. `count` includes the one left in the field to be corrected.
    struct Refusal: Equatable {
        let problem: Problem
        let count: Int
    }

    struct Outcome: Equatable {
        var added: [String] = []
        var repeated: [String] = []
        var refusal: Refusal?
    }

    /// About five lines of chips. More than this, the rest waits behind a button and the page stays short.
    static let shownAtFirst = 24

    private let store: UserDefaults
    private(set) var list: PersonalWords {
        didSet {
            if list != oldValue { list.save(in: store) }
        }
    }
    var draft = "" {
        didSet {
            guard draft != oldValue else { return }
            repeated = []
            refusal = nil
        }
    }
    /// The words already here that were written again. They stay lit until the person writes something else.
    private(set) var repeated: Set<String> = []
    private(set) var refusal: Refusal?
    private(set) var selected: String?
    var showsAll = false

    init(store: UserDefaults = .standard) {
        self.store = store
        list = .load(from: store)
    }

    var isFull: Bool { list.words.count >= PersonalWords.maximumCount }
    var hasMore: Bool { list.words.count > Self.shownAtFirst }

    /// The newest first, beside the field. A repeated word that would be hidden comes to the front while it is lit.
    var shown: [String] {
        let newest = Array(list.words.reversed())
        guard hasMore, !showsAll else { return newest }
        let first = newest.prefix(Self.shownAtFirst)
        return newest.dropFirst(Self.shownAtFirst).filter(repeated.contains) + first
    }

    /// A comma or a line break ends a word, typed or pasted.
    var draftHasSeparator: Bool { draft.contains(where: Self.separates) }

    private static func separates(_ character: Character) -> Bool { character == "," || character.isNewline }

    /// Puts what is in the field in the list. The first word refused stays in the field.
    @discardableResult
    mutating func add() -> Outcome {
        var words = list.words
        var known = Dictionary(words.map { (PersonalWords.key($0), $0) }, uniquingKeysWith: { first, _ in first })
        var outcome = Outcome()
        var refused: [(word: String, problem: Problem)] = []
        for piece in draft.split(whereSeparator: Self.separates) {
            let word = PersonalWords.cleaned(String(piece))
            if word.isEmpty { continue }
            let key = PersonalWords.key(word)
            if let problem = PersonalWords.problem(with: word) {
                refused.append((word, problem == .tooLong ? .tooLong : .noLetter))
            } else if let same = known[key] {
                if !outcome.added.contains(same), !outcome.repeated.contains(same) { outcome.repeated.append(same) }
            } else if words.count >= PersonalWords.maximumCount {
                refused.append((word, .full))
            } else {
                known[key] = word
                words.append(word)
                outcome.added.append(word)
            }
        }
        list = PersonalWords(words)
        // With the list full the field is off, so nothing can stay in it.
        draft = isFull ? "" : refused.first?.word ?? ""
        if let first = refused.first {
            outcome.refusal = Refusal(problem: isFull ? .full : first.problem, count: refused.count)
        }
        repeated = Set(outcome.repeated)
        refusal = outcome.refusal
        return outcome
    }

    mutating func remove(_ word: String) {
        let before = shown
        list = PersonalWords(list.words.filter { $0 != word })
        repeated.remove(word)
        if refusal?.problem == .full { refusal = nil }
        guard selected == word, let index = before.firstIndex(of: word) else { return }
        // The next one takes its place, so Delete can be pressed again.
        selected = shown.isEmpty ? nil : shown[min(index, shown.count - 1)]
    }

    /// Backspace in the empty field.
    mutating func removeNewest() -> String? {
        guard draft.isEmpty, let newest = list.words.last else { return nil }
        remove(newest)
        return newest
    }

    mutating func removeSelected() -> String? {
        guard let word = selected else { return nil }
        remove(word)
        return word
    }

    mutating func select(_ word: String) {
        if list.words.contains(word) { selected = word }
    }

    /// Something is always selected while the chips have the keyboard.
    mutating func selectSomething() {
        if selected.map(shown.contains) != true { selected = shown.first }
    }

    mutating func moveSelection(_ step: Int) {
        guard let index = selected.flatMap(shown.firstIndex) else { return selectSomething() }
        selected = shown[min(max(index + step, 0), shown.count - 1)]
    }
}

/// User-facing strings for "Palavras que você usa", following the system language.
struct PersonalWordsCopy: Equatable, Sendable {
    var preferredLanguages = Locale.preferredLanguages

    private func text(_ portuguese: String, _ english: String, chinese: String) -> String {
        appText(portuguese, english, chinese: chinese, preferredLanguages: preferredLanguages)
    }

    var title: String { text("Palavras que você usa", "Words you use", chinese: "你常用的词") }
    var detail: String {
        text("Nomes que o Versailles costuma ouvir errado, como GitHub ou um sobrenome. Ficam só neste Mac.",
             "Names Versailles tends to mishear, like GitHub or a surname. They stay on this Mac.",
             chinese: "Versailles 容易听错的名称，例如 GitHub 或姓氏。这些内容只保存在这台 Mac 上。")
    }
    /// Nil when the voice in use reads the list.
    func notice(voice: SpeechEngineOption?, appleVoice: Bool = SpeechRecommendation.appleVoiceIsHere) -> String? {
        if voice == .parakeetLocal { return nil }
        return appleVoice
            ? text("Esta lista só vale com “Apple + Parakeet”.", "This list only works with “Apple + Parakeet”.", chinese: "此列表仅在使用“Apple + Parakeet”时有效。")
            : text("Esta lista só vale com a voz Parakeet.", "This list only works with the Parakeet voice.", chinese: "此列表仅在使用 Parakeet 语音时有效。")
    }
    var add: String { text("Adicionar", "Add", chinese: "添加") }
    var remove: String { text("Remover", "Remove", chinese: "移除") }
    var showLess: String { text("Mostrar menos", "Show Fewer", chinese: "收起") }

    func placeholder(isEmpty: Bool, isFull: Bool) -> String {
        if isFull { return text("Lista cheia", "The list is full", chinese: "列表已满") }
        return isEmpty ? text("Escreva a primeira palavra", "Type the first word", chinese: "输入第一个词") : text("Outra palavra", "Another word", chinese: "再输入一个词")
    }

    func showAll(_ count: Int) -> String { text("Mostrar todas as \(count)", "Show All \(count)", chinese: "显示全部 \(count) 个") }

    func chip(_ word: String) -> String { text("\(word), remover", "\(word), remove", chinese: "\(word)，移除") }
    func removed(_ word: String) -> String { text("\(word), removida", "\(word), removed", chinese: "\(word)，已移除") }

    func full(refused: Int = 0) -> String {
        leftOut(refused) + text("São até \(PersonalWords.maximumCount) palavras. Tire uma para escrever outra.",
                                "The limit is \(PersonalWords.maximumCount) words. Remove one to add another.",
                                chinese: "最多 \(PersonalWords.maximumCount) 个词。请先删掉一个再添加。")
    }

    func message(_ refusal: PersonalWordsEditor.Refusal) -> String {
        // One alone is still in the field: no need to say that it did not go in.
        let others = refusal.count > 1 ? leftOut(refusal.count) : ""
        switch refusal.problem {
        case .full: return full(refused: refusal.count)
        case .tooLong:
            return others + text("Comprida demais: use até \(PersonalWords.maximumLength) letras.",
                                 "Too long: use up to \(PersonalWords.maximumLength) letters.",
                                 chinese: "太长了：最多 \(PersonalWords.maximumLength) 个字符。")
        case .noLetter: return others + text("Falta uma letra ou um número.", "It needs a letter or a number.", chinese: "需要包含字母或数字。")
        }
    }

    private func leftOut(_ count: Int) -> String {
        switch count {
        case 0: ""
        case 1: text("Uma não entrou. ", "One was left out. ", chinese: "有一个没有加入。")
        default: text("\(count) não entraram. ", "\(count) were left out. ", chinese: "有 \(count) 个没有加入。")
        }
    }

    /// What VoiceOver says after the field is read. Nothing when it was empty.
    func announcement(_ outcome: PersonalWordsEditor.Outcome) -> String? {
        var parts: [String] = []
        if outcome.added.count == 1 { parts.append(text("\(outcome.added[0]), adicionada.", "\(outcome.added[0]), added.", chinese: "\(outcome.added[0])，已添加。")) }
        if outcome.added.count > 1 {
            parts.append(text("\(outcome.added.count) palavras adicionadas.", "\(outcome.added.count) words added.", chinese: "已添加 \(outcome.added.count) 个词。"))
        }
        if outcome.repeated.count == 1 {
            parts.append(text("\(outcome.repeated[0]) já está na lista.", "\(outcome.repeated[0]) is already in the list.", chinese: "\(outcome.repeated[0]) 已在列表中。"))
        }
        if outcome.repeated.count > 1 {
            parts.append(text("\(outcome.repeated.count) já estavam na lista.", "\(outcome.repeated.count) were already in the list.", chinese: "有 \(outcome.repeated.count) 个已在列表中。"))
        }
        if let refusal = outcome.refusal { parts.append(message(refusal)) }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}
