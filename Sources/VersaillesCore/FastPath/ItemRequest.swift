import Foundation

/// "Curte esse post", "salva o vídeo da Ana", "comenta nesse post: …": one action on one item of a list, for whoever has
/// the screen to find the item and the button that belongs to it. Nothing here knows a site.
///
/// The whole sentence has to be the request. A word left over ("curte o show", "segue em frente", "salva o arquivo")
/// means that it is about something else, and it is read as it always was.
public struct ItemRequest: Hashable, Sendable, Codable {
    public enum Action: String, Hashable, Sendable, Codable, CaseIterable {
        case like, save, repost, comment, follow

        /// It reaches other people: with two items that fit, none is chosen for the person.
        public var publishes: Bool { self == .repost || self == .comment }
    }

    /// A comment was asked for and nobody said what to write.
    public var lacksText: Bool { action == .comment && text == nil }

    /// Which item of the screen.
    public enum Which: Hashable, Sendable, Codable {
        /// "Esse": the one the person is looking at.
        case this
        /// "Da Débora": whose it is, as normalized words. A thing may be named the same way ("o vídeo do foguete").
        case of([String])
        /// "Que fala do foguete": words of its text.
        case about([String])
        /// 1-based, in the order of the screen, or `last`.
        case position(Int)
    }

    /// What the person called it, to answer with the same word.
    public enum Thing: String, Hashable, Sendable, Codable {
        case post, video, photo, comment, email, product, account
        /// It was not named, or by a noun with nothing of its own to say.
        case item
    }

    public static let last = -1

    public var action: Action
    /// "Descurte", "tira dos salvos", "deixa de seguir".
    public var undoes: Bool
    public var which: Which
    public var thing: Thing
    /// What to write in a comment, as it was dictated. Nil when the comment was asked for and its words were not said.
    public var text: String?
    /// The verb is what recognizers often write for this one and also a word of its own ("discute" for "descurte"): it is
    /// this one only when the screen says there is something to take back.
    public var isGuess = false

    public init(action: Action, undoes: Bool = false, which: Which = .this, thing: Thing = .post, text: String? = nil) {
        self.action = action
        self.undoes = undoes
        self.which = which
        self.thing = thing
        self.text = text
    }
}

extension ItemRequest {
    /// "O post de Débora Lima", "the post by Débora Lima", "“Caneca azul”", or "o post" when it has no name. `name` comes
    /// from the page: it is only shown.
    public func item(named name: String, isPerson: Bool, portuguese: Bool) -> String {
        if action == .follow { return name.isEmpty ? (portuguese ? "este perfil" : "this profile") : name }
        if !name.isEmpty, !isPerson { return "“\(name)”" }
        let noun = switch thing {
        case .post, .item, .account: portuguese ? "o post" : "the post"
        case .video: portuguese ? "o vídeo" : "the video"
        case .photo: portuguese ? "a foto" : "the photo"
        case .comment: portuguese ? "o comentário" : "the comment"
        case .email: portuguese ? "o e-mail" : "the email"
        case .product: portuguese ? "o produto" : "the product"
        }
        return name.isEmpty ? noun : noun + (portuguese ? " de " : " by ") + name
    }
}

extension ItemRequest {
    /// The request `text` makes, in Portuguese or English, or nil when it makes none or something more.
    public static func read(_ text: String) -> ItemRequest? {
        let text = repostHeard(in: text) ?? text
        let said = LiveSpeechTokens(writtenForPost: text)
        let words = said.words
        guard !words.isEmpty, words.count <= 80 else { return nil }
        let start = afterLeadIns(words)
        guard start < words.count else { return nil }
        if let comment = comment(said, from: start) { return comment }
        let isSentence = said.tokens[start..<(words.count - 1)].contains { token in
            token.punctuationAfter && text[token.range.upperBound...].first.map { ".;!?:".contains($0) } == true
        }
        // Two sentences are two requests.
        guard !isSentence else { return nil }
        // "Curtiu o post do Davi" is how "curte" is often written; with a question mark somebody is being asked.
        if heardAsPast.contains(words[start]), text.contains("?") { return nil }
        let end = beforeCourtesy(words, from: start)
        let own = Array(words[start..<end])
        for opening in openings where opening.action != .comment {
            guard let object = opening.object(of: own) else { continue }
            if object.isEmpty {
                guard opening.standsAlone else { continue }
                return ItemRequest(action: opening.action, undoes: opening.undoes, thing: .item)
            }
            guard let item = item(object, said: said, at: start, for: opening.action) else { continue }
            var request = ItemRequest(action: opening.action, undoes: opening.undoes, which: item.which, thing: item.thing)
            request.isGuess = heardForUnlike.contains(own[0])
            return request
        }
        return nil
    }

    // MARK: - What is asked

    /// The words of an order: before the item, and after it when the item goes in the middle ("adiciona esse post aos
    /// favoritos", "give this post a like").
    private struct Opening {
        var action: Action
        var undoes = false
        var before: [Set<String>]
        var after: [Set<String>] = []

        /// "Dá um like", "dá RT", "retuíta": the words say what is done, and to nothing but the item in front. "Curte" and
        /// "salva" alone do not.
        var standsAlone: Bool { after.isEmpty && action != .follow && (before.count > 1 || action == .repost) }

        /// The words left for the item, none when it is not named.
        func object(of words: [String]) -> ArraySlice<String>? {
            guard words.count >= before.count + after.count,
                  zip(before, words).allSatisfy({ $0.contains($1) }),
                  zip(after, words.suffix(after.count)).allSatisfy({ $0.contains($1) }) else { return nil }
            return words[before.count..<(words.count - after.count)]
        }
    }

    private static let openings: [Opening] = likes + saves + reposts + follows + comments

    private static let one: Set<String> = ["um", "uma", "1", "o", "a", "meu", "minha", "the", "my"]
    private static let giving = ActionVerbs.forms(["deixar", "mandar", "botar"]).union(["da", "de", "dar", "poe", "ponha"])
    private static let taking = ActionVerbs.forms(["tirar", "remover", "retirar"]).union(["remove", "delete", "take"])
    private static let undoing = taking.union(ActionVerbs.forms(["cancelar"])).union(["desfaz", "desfaca", "desfazer", "undo", "cancel"])
    private static let putting = ActionVerbs.forms(["adicionar", "colocar", "botar", "guardar", "salvar"])
        .union(["poe", "ponha", "add", "put", "save"])

    private static let likeWords: Set<String> = ["like", "curtida", "joinha"]
    private static let likes: [Opening] = [
        Opening(action: .like, before: [ActionVerbs.forms(["curtir"]).union(["like", "curtiu"])]),
        Opening(action: .like, before: [giving, one, likeWords]),
        Opening(action: .like, before: [giving, likeWords]),
        Opening(action: .like, before: [["give"]], after: [["a", "1"], ["like"]]),
        Opening(action: .like, undoes: true, before: [ActionVerbs.forms(["descurtir"]).union(["unlike"]).union(heardForUnlike)]),
        Opening(action: .like, undoes: true, before: [undoing, one, likeWords]),
    ]

    private static let kept: Set<String> = ["salvos", "favoritos", "bookmarks", "favorites", "favourites"]
    private static let saves: [Opening] = {
        let into: Set<String> = ["aos", "nos", "to", "in"], from: Set<String> = ["dos", "from"]
        let mine: Set<String> = ["meus", "my", "the"], items: Set<String> = ["itens", "posts", "saved"]
        let ways: [[Set<String>]] = [[kept], [mine, kept], [items, ["salvos", "items", "posts"]], [mine, items, ["salvos", "items", "posts"]]]
        let star: Set<String> = ["estrela", "star"]
        return ways.map { Opening(action: .save, before: [putting], after: [into] + $0) }
            + ways.map { Opening(action: .save, undoes: true, before: [taking], after: [from] + $0) }
            + [
                Opening(action: .save, before: [ActionVerbs.forms(["salvar", "guardar", "favoritar"]).union(["salvo", "save", "bookmark", "favorite", "star"])]),
                Opening(action: .save, before: [giving, one, star]),
                Opening(action: .save, before: [ActionVerbs.forms(["marcar"])], after: [["com"], ["uma", "1", "a"], star]),
                Opening(action: .save, before: [ActionVerbs.forms(["marcar"])], after: [["com"], star]),
                Opening(action: .save, undoes: true, before: [ActionVerbs.forms(["desfavoritar"]).union(["unsave", "unbookmark", "unstar"])]),
                Opening(action: .save, undoes: true, before: [taking, one, star]),
            ]
    }()

    private static let repostWords: Set<String> = ["rt", "retweet", "repost", "retuite"]
    private static let reposts: [Opening] = [
        Opening(action: .repost, before: [ActionVerbs.forms(["repostar", "retuitar", "retweetar", "retweitar", "retwitar", "republicar"]).union(["repost", "retweet"])]),
        Opening(action: .repost, before: [giving.union(["faz", "faca", "fazer"]), one, repostWords]),
        Opening(action: .repost, before: [giving.union(["faz", "faca", "fazer"]), repostWords]),
        Opening(action: .repost, undoes: true, before: [undoing, one, repostWords]),
        Opening(action: .repost, undoes: true, before: [["unrepost", "unretweet"]]),
    ]

    private static let follows: [Opening] = {
        let follow: Set<String> = ["segue", "siga", "seguir"], join = ActionVerbs.forms(["inscrever"])
        return [
            Opening(action: .follow, undoes: true, before: [ActionVerbs.forms(["deixar", "parar"]), ["de"], follow]),
            Opening(action: .follow, undoes: true, before: [["unfollow", "unsubscribe"]]),
            Opening(action: .follow, undoes: true, before: [["stop"], ["following"]]),
            Opening(action: .follow, undoes: true, before: [ActionVerbs.forms(["cancelar"]), one, ["inscricao"]]),
            Opening(action: .follow, before: [follow.union(["follow", "subscribe"])]),
            Opening(action: .follow, before: [["se", "me"], join]),
            Opening(action: .follow, before: [join, ["se"]]),
        ]
    }()

    private static let heardAsPast: Set<String> = ["curtiu", "salvo", "respondi"]
    private static let heardForUnlike: Set<String> = ["discute", "descute"]

    private static let answering = ActionVerbs.forms(["responder"]).union(["reply", "respondi"])
    private static let comments: [Opening] = [
        Opening(action: .comment, before: [ActionVerbs.forms(["deixar", "escrever", "fazer", "publicar"]).union(["poe", "faz", "leave", "write", "post", "add"]),
                                           ["um", "1", "a"], ["comentario", "comment"]]),
        Opening(action: .comment, before: [ActionVerbs.forms(["comentar"]).union(["comment"]).union(answering)]),
    ]

    // MARK: - Which item

    /// Reads all of `words` as the name of one item. `at` is where the order starts in the sentence, to look at how a name
    /// was written.
    private static func item(
        _ words: ArraySlice<String>, said: LiveSpeechTokens, at start: Int, for action: Action
    ) -> (which: Which, thing: Thing)? {
        var rest = words
        var isPointed = false
        var steps = 0
        while let first = rest.first, steps < 3 {
            if pointing.contains(first) {
                isPointed = true
            } else if !leading.contains(first) { break }
            rest.removeFirst()
            steps += 1
        }
        guard let first = rest.first else {
            // "Curte isso", "like this". A bare "salva isso" is the file as much as the item.
            guard let last = words.last, pronouns.contains(last), action != .save || said.words[start...].contains(where: explicit.contains)
            else { return nil }
            return (.this, .item)
        }
        if action == .follow, rest.count == 1, people.contains(first) { return (.this, .account) }

        // "O primeiro post", "o post 2", "o último vídeo".
        if let position = ordinals[first], rest.count >= 2 {
            guard let (thing, used) = noun(rest.dropFirst(), for: action), used + 1 == rest.count else { return nil }
            return (.position(position), thing)
        }
        // "Debora's post".
        if let owner = rest.firstIndex(of: "s"), owner > rest.startIndex, let (thing, used) = noun(rest[(owner + 1)...], for: action),
           owner + 1 + used == rest.endIndex, isAName(rest[..<owner]) {
            return (.of(Array(rest[..<owner])), thing)
        }
        guard let (thing, used) = noun(rest, for: action) else {
            guard action == .follow, isWrittenAsAName(rest, said: said, at: start) else { return nil }
            return (.of(rest.filter { !linking.contains($0) }), .account)
        }
        let after = rest.dropFirst(used)
        guard let next = after.first else {
            // "Curte o vídeo" may be the film: "esse vídeo" is the one on the screen.
            return isPointed || plain.contains(first) ? (.this, thing) : nil
        }
        if after.count <= 2, let number = ordinals[after.last ?? ""] ?? after.last.flatMap(Int.init), (1...20).contains(number) || number == last,
           after.count == 1 || ["numero", "number"].contains(next) {
            return (.position(number), thing)
        }
        return qualifier(after).map { ($0, thing) }
    }

    /// "Da Débora", "que fala do foguete", "sobre o foguete", "by Débora", "that mentions the rocket".
    private static func qualifier(_ words: ArraySlice<String>) -> Which? {
        var rest = words
        var isAbout = false
        if ["que", "that", "which"].contains(rest.first ?? "") {
            guard rest.count >= 3, telling.contains(rest[rest.startIndex + 1]) else { return nil }
            rest.removeFirst(2)
            isAbout = true
        } else if ["sobre", "about"].contains(rest.first ?? "") {
            rest.removeFirst()
            isAbout = true
        } else if ["da", "do", "de", "das", "dos", "by", "from"].contains(rest.first ?? "") {
            rest.removeFirst()
        } else { return nil }
        while let first = rest.first, linking.contains(first) || ["sobre", "about", "no", "na", "em"].contains(first) { rest.removeFirst() }
        let name = rest.filter { !linking.contains($0) }
        guard isAName(rest), !name.isEmpty else { return nil }
        return isAbout ? .about(name) : .of(name)
    }

    /// Up to six words, none of which goes on with another request or puts it off.
    static func isAName(_ words: ArraySlice<String>) -> Bool {
        (1...6).contains(words.count) && !words.contains(where: neverInAName.contains)
    }

    /// For following somebody with no noun ("segue a Débora Lima", "follow @debora"): with a capital in every word, or an "@".
    private static func isWrittenAsAName(_ words: ArraySlice<String>, said: LiveSpeechTokens, at start: Int) -> Bool {
        guard isAName(words) else { return false }
        let name = Array(words)
        guard let place = (start...max(start, said.words.count - name.count)).last(where: { place in
            place + name.count <= said.words.count && Array(said.words[place..<(place + name.count)]) == name
        }) else { return false }
        let tokens = said.tokens[place..<(place + name.count)]
        if let first = tokens.first?.range.lowerBound, first > said.text.startIndex, said.text[said.text.index(before: first)] == "@" { return true }
        return tokens.allSatisfy { linking.contains($0.word) || said.text[$0.range].first?.isUppercase == true }
    }

    /// The noun that opens `words`, and how many of them it takes.
    static func noun(_ words: ArraySlice<String>, for action: Action) -> (Thing, Int)? {
        guard let first = words.first else { return nil }
        if ["e", "blog"].contains(first), let next = words.dropFirst().first {
            if first == "e", ["mail"].contains(next) { return action == .save ? (.email, 2) : nil }
            if first == "blog", next == "post" { return (.post, 2) }
        }
        if action == .follow {
            if accounts.contains(first) { return (.account, 1) }
            // "Segue esse post" follows a talk, which no button here means.
            return nil
        }
        guard let thing = nouns[first], thing != .email || action == .save else { return nil }
        return (thing, 1)
    }

    /// Nouns said of an item of a list and hardly of anything else: "o post" is the one on the screen.
    static let plain: Set<String> = ["post", "postagem", "publicacao", "tweet", "tuite", "tuit"]
    private static let nouns: [String: Thing] = [
        "post": .post, "postagem": .post, "publicacao": .post, "tweet": .post, "tuite": .post, "tuit": .post, "story": .post, "thread": .post,
        "video": .video, "reel": .video, "reels": .video, "short": .video, "clip": .video, "clipe": .video,
        "foto": .photo, "imagem": .photo, "photo": .photo, "picture": .photo, "image": .photo,
        "comentario": .comment, "comment": .comment, "email": .email,
        "produto": .product, "product": .product, "anuncio": .product, "listing": .product,
        "item": .item, "artigo": .item, "article": .item, "noticia": .item, "receita": .item, "recipe": .item, "repositorio": .item, "repo": .item,
        "repository": .item, "projeto": .item, "project": .item, "musica": .item, "song": .item, "podcast": .item, "episodio": .item, "episode": .item,
    ]
    private static let accounts: Set<String> = [
        "perfil", "conta", "canal", "pagina", "pessoa", "usuario", "usuaria", "profile", "account", "channel", "page", "person", "user",
    ]
    private static let people: Set<String> = ["ele", "ela", "him", "her", "them"]

    private static let leading: Set<String> = ["em", "no", "na", "ao", "a", "o", "do", "da", "de", "pra", "pro", "para", "to", "on", "in", "from", "off", "at", "the", "of"]
    private static let pointing: Set<String> = [
        "esse", "essa", "este", "esta", "isso", "isto", "nesse", "nessa", "neste", "nesta", "nisso", "nisto", "desse", "dessa", "deste", "desta",
        "disso", "disto", "this", "that", "it",
    ]
    private static let pronouns: Set<String> = ["isso", "isto", "nisso", "nisto", "disso", "disto", "this", "that", "it"]
    /// Words of keeping an item, which no file is kept with.
    private static let explicit: Set<String> = kept.union(["bookmark", "favorita", "favorite", "favoritar", "unsave", "unbookmark", "desfavorita", "salvos", "saved"])
    static let linking: Set<String> = ["o", "a", "os", "as", "do", "da", "de", "dos", "das", "the", "of"]
    private static let telling: Set<String> = ["fala", "falam", "diz", "menciona", "cita", "trata", "conta", "mostra", "says", "mentions", "talks", "shows"]
    private static let neverInAName: Set<String> = [
        "e", "and", "que", "se", "if", "quando", "when", "depois", "then", "amanha", "tomorrow", "nao", "not", "ou", "or", "mas", "but", "para", "pra",
        "to", "todos", "todas", "all", "every", "cada", "frente", "adiante", "instrucoes", "instructions",
    ]

    static let ordinals: [String: Int] = [
        "primeiro": 1, "primeira": 1, "segundo": 2, "segunda": 2, "terceiro": 3, "terceira": 3, "quarto": 4, "quarta": 4, "quinto": 5, "quinta": 5,
        "first": 1, "second": 2, "third": 3, "fourth": 4, "fifth": 5, "ultimo": last, "ultima": last, "last": last,
    ]

    // MARK: - A comment

    /// Only what was dictated goes as it is: after a colon, between quotes, or after "dizendo", "escrevendo", "com", "saying".
    /// "Comenta que eu adorei" and "responde algo engraçado" ask for words still to be written, which is the model's work.
    private static func comment(_ said: LiveSpeechTokens, from start: Int) -> ItemRequest? {
        let words = said.words
        let own = Array(words[start...])
        guard let opening = comments.first(where: { opening in
            own.count > opening.before.count && zip(opening.before, own).allSatisfy { $0.contains($1) }
        }) else { return nil }
        let head = start + opening.before.count
        if let end = itemEnd(said, from: head, for: words[start]) {
            guard let item = item(words[head..<end], said: said, at: start, for: .comment) else { return nil }
            func request(_ text: String?) -> ItemRequest { ItemRequest(action: .comment, which: item.which, thing: item.thing, text: text) }
            // Asked for, and stopped there: the words are still to come.
            guard end < words.count, end < beforeCourtesy(words, from: start) else { return request(nil) }
            let gap = said.text[said.tokens[end - 1].range.upperBound..<said.tokens[end].range.lowerBound]
            if !gap.contains(where: { ":“\"«".contains($0) }), !marks.contains(words[end]), words[end] != "com" {
                // Nobody says "dois-pontos": what comes after the item is the text, unless it tells what the text should be.
                guard words[start] != "respondi", isDictated(said, from: end), let shown = written(said.text(from: end)) else { return nil }
                return request(shown)
            }
        }
        if let (object, text) = exclamationBeforeItem(said, from: head), let item = item(object[...], said: said, at: start, for: .comment) {
            return ItemRequest(action: .comment, which: item.which, thing: item.thing, text: written(text))
        }
        guard let mark = dictation(said, from: head) else { return nil }
        if !mark.isExact {
            let dictated = LiveSpeechTokens(mark.text)
            guard !asksForMore(dictated, from: 0), !endsAskingPlease(dictated.words), dictated.words.first.map({ isDescribing($0) || opensAnOrder.contains($0) }) != true else { return nil }
        }
        var text = mark.text
        var object = words[head..<mark.before]
        if object.isEmpty, let tail = trailingItem(of: mark.text) {
            // "Comenta: que lindo, nesse post".
            (object, text) = (tail.item[...], tail.text)
        }
        guard let shown = written(text) else {
            // "Comenta nesse post:", and nothing after it.
            guard mark.isExact, mark.text.allSatisfy({ !$0.isLetter && !$0.isNumber }),
                  let item = item(object, said: said, at: start, for: .comment) else { return nil }
            return ItemRequest(action: .comment, which: item.which, thing: item.thing)
        }
        if object.isEmpty {
            // "Responde: já vou" answers somebody; only "comenta" is always about an item.
            guard !answering.contains(words[start]) else { return nil }
            return ItemRequest(action: .comment, thing: .item, text: shown)
        }
        guard let item = item(object, said: said, at: start, for: .comment) else { return nil }
        return ItemRequest(action: .comment, which: item.which, thing: item.thing, text: shown)
    }

    /// Where the item said right after the verb ends, when it is whole there: "nesse post", "on this post", "no primeiro post", or
    /// "no post da Débora" up to a mark. "Comenta esse post" talks about it, and is not this.
    private static func itemEnd(_ said: LiveSpeechTokens, from head: Int, for verb: String) -> Int? {
        let words = said.words
        var index = head
        while index < words.count, index < head + 2, leading.contains(words[index]) { index += 1 }
        guard index < words.count else { return nil }
        let isPointed = pointing.contains(words[index]) && !["isso", "isto", "nisso", "nisto", "disso", "disto", "it"].contains(words[index])
        let isIn = index > head || words[index].hasPrefix("n") || answering.contains(verb)
        if isIn, isPointed || ordinals[words[index]] != nil, let (_, used) = noun(words[(index + 1)...], for: .comment) {
            let end = index + 1 + used
            let goesOn = end < words.count && !said.tokens[end - 1].punctuationAfter
                && (["da", "do", "das", "dos", "de", "by", "from"].contains(words[end])
                    || words[end] == "que" && end + 1 < words.count && telling.contains(words[end + 1]))
            if !goesOn { return end }
        }
        guard isIn else { return nil }
        // A name has no end of its own: only where the recognizer heard a pause.
        for end in (head + 1)...words.count {
            let isMarked = end == words.count || said.tokens[end - 1].punctuationAfter || marks.contains(words[end]) || words[end] == "com"
            // "No post da Débora que foto linda": the name ends where what can only be a text begins.
            let isCry = end < words.count && words[end] == "que" && isExclamation(words[end...])
            guard isMarked || isCry else { continue }
            if let found = item(words[head..<end], said: said, at: head, for: .comment) {
                // "Débora Lima" is a name; in "Débora muito bom" the text has begun with no pause.
                if case let .of(name) = found.which, name.count > 1, said.tokens[head..<end].contains(where: { token in
                    name.contains(token.word) && said.text[token.range].first?.isUppercase != true
                }) { return nil }
                return end
            }
            if isMarked { return nil }
        }
        return nil
    }

    /// Whether the words after the item are the comment itself. "Elogiando a foto", "uma piada", "sobre o preço" and "que eu
    /// adorei" tell what to write; "por favor", "amanhã" and "e curte" are about the request.
    private static func isDictated(_ said: LiveSpeechTokens, from start: Int) -> Bool {
        let words = said.words, rest = words[start...]
        guard let first = rest.first else { return false }
        if first == "que" || first == "that" { return isExclamation(rest) }
        let next = rest.dropFirst().first ?? ""
        if tellsWhat.contains(first) || first == "o" && next == "que" || ["o", "a", "os", "as"].contains(first) && owned.contains(next) { return false }
        if isDescribing(first) { return false }
        // "Comenta nesse post não" takes it back.
        if rest.count == 1, ["nao", "not", "no"].contains(first) { return false }
        if rest.count == 1, first.count > 6, first.hasSuffix("mente") || first.hasSuffix("ly") { return false }
        if rest.count == 1, ["isso", "isto", "this", "it", "that"].contains(first) { return false }
        if rest.allSatisfy({ whenOrWhere.contains($0) || partsOfDay.contains($0) }) || (whenItIs + toldInOtherWords).contains(where: rest.starts(with:)) { return false }
        // Said in one breath, "bem legal" is how to do it.
        if !said.tokens[start - 1].punctuationAfter, rest.allSatisfy(["bem", "legal", "bonito", "direitinho", "nicely"].contains) { return false }
        return !asksForMore(said, from: start) && !endsAskingPlease(Array(rest))
    }

    /// "Parabéns, por favor": it cannot be told whether that is asked of the assistant or of who reads the comment.
    private static func endsAskingPlease(_ words: [String]) -> Bool {
        [["por", "favor"], ["pfv"], ["please"]].contains { words.count > $0.count && Array(words.suffix($0.count)) == $0 }
    }

    /// "Elogiando", "rindo", "criticizing": how to write it. "Lindo" and "amazing" only look like one.
    private static func isDescribing(_ word: String) -> Bool {
        if word.count > 4, ["ando", "endo", "indo"].contains(where: word.hasSuffix) { return !praise.contains(word) }
        return word.count > 5 && word.hasSuffix("ing") && !praisingInEnglish.contains(word)
    }

    private static let praisingInEnglish: Set<String> = [
        "amazing", "stunning", "interesting", "inspiring", "charming", "breathtaking", "outstanding", "fascinating", "refreshing", "touching", "exciting",
        "nothing", "everything", "morning", "evening", "looking", "loving", "missing", "waiting",
    ]
    private static let partsOfDay: Set<String> = ["de", "da", "a", "manha", "noite", "in", "the", "morning", "evening", "night", "afternoon"]
    private static let whenItIs: [[String]] = [["daqui", "a"], ["outra", "vez"], ["assim", "que"], ["mais", "tarde"], ["as", "soon", "as"]]
    /// "A mesma coisa", "tudo que você achou", "duas palavras gentis": it tells what to write.
    private static let toldInOtherWords: [[String]] = [
        ["a", "mesma"], ["o", "mesmo"], ["a", "opiniao"], ["o", "seguinte"], ["tudo", "que"], ["tudo", "o", "que"], ["bem", "educado"], ["igual", "ao"], ["igual", "a"],
        ["dois"], ["duas"], ["tres"], ["2"], ["3"], ["your", "opinion"], ["the", "same"], ["two"], ["three"],
    ]
    /// After "dizendo" too, these open what it should be about, or for whom.
    private static let opensAnOrder: Set<String> = ["sobre", "about", "pra", "para", "to", "em", "in", "minha", "meu", "my"]

    /// Whether another request comes in or after the words: "parabéns, e curte", "Fecha a aba".
    private static func asksForMore(_ said: LiveSpeechTokens, from start: Int) -> Bool {
        let words = said.words
        return (start..<words.count).contains { index in
            guard index == start || said.tokens[index - 1].punctuationAfter || ["e", "and", "depois", "then"].contains(words[index - 1]) else { return false }
            if index == words.count - 1, index > start, courtesies.contains([words[index]]) { return false }
            // "Nice shot, and like it": the verb, and not "like" of a comparison.
            if words[index] == "like", index > start, ["and", "then"].contains(words[index - 1]), index + 1 < words.count, ["it", "this", "the"].contains(words[index + 1]) { return true }
            return openings.contains { $0.before[0].contains(words[index]) && !["o", "a", "da", "de", "se", "me", "like", "love"].contains(words[index]) }
                // "Show de bola" is praise.
                || CalledByName.imperatives.contains(words[index]) && words[index] != "show"
        }
    }

    /// "Que lindo", "que foto linda", and nothing more. "Que eu adorei" and "que a foto está linda" tell what to say.
    private static func isExclamation(_ words: ArraySlice<String>) -> Bool {
        let words = Array(words)
        guard words.first == "que", let last = words.last, praise.contains(last) else { return false }
        return words.count == 2 || words.count == 3 && !notNouns.contains(words[1])
    }

    /// "Comenta que lindo nesse post".
    private static func exclamationBeforeItem(_ said: LiveSpeechTokens, from head: Int) -> (item: [String], text: String)? {
        guard head < said.words.count, said.words[head] == "que", let tail = trailingItem(of: said.text(from: head)),
              isExclamation(LiveSpeechTokens(tail.text).words[...]) else { return nil }
        return tail
    }

    private static let praise: Set<String> = [
        "lindo", "linda", "lindos", "lindas", "bom", "boa", "bons", "boas", "legal", "massa", "incrivel", "maravilha", "maravilhoso", "maravilhosa", "bonito",
        "bonita", "otimo", "otima", "top", "show", "fofo", "fofa", "engracado", "engracada", "bacana", "perfeito", "perfeita", "delicia", "triste",
        "interessante", "sensacional", "demais", "saudade", "saudades", "orgulho", "alegria", "sonho", "genial", "absurdo", "chique", "emocionante",
    ]
    private static let notNouns: Set<String> = [
        "eu", "ele", "ela", "eles", "elas", "voce", "voces", "nos", "a", "o", "as", "os", "e", "eh", "esta", "ta", "foi", "era", "ficou", "nao", "isso", "tudo",
        "seja", "achei", "acho", "parece",
    ]
    private static let owned: Set<String> = ["meu", "minha", "meus", "minhas", "seu", "sua"]
    private static let tellsWhat: Set<String> = [
        // What kind of text.
        "algo", "alguma", "algum", "algumas", "alguns", "um", "uma", "1", "uns", "umas", "qualquer", "meu", "minha", "meus", "minhas", "coisa", "coisas",
        "something", "anything", "some", "an", "my", "emoji", "emojis", "figurinha", "gif", "elogio", "elogios", "piada",
        // About what, how, with whom.
        "sobre", "com", "comigo", "como", "conforme", "contra", "de", "do", "da", "em", "no", "na", "nos", "nas", "para", "pra", "pro", "por", "pelo", "pela",
        "sem", "usando", "about", "with", "in", "on", "for", "from", "by", "as", "how", "why", "what", "to", "praising", "thanking", "asking", "congratulating",
        "mentioning", "telling", "complaining", "agreeing", "using",
        // On what condition, and what else.
        "se", "if", "quando", "when", "enquanto", "e", "and", "ou", "or", "mas", "but", "depois", "then", "antes", "before", "after", "please", "tambem", "too",
    ]
    private static let whenOrWhere: Set<String> = [
        "amanha", "hoje", "mais", "tarde", "cedo", "logo", "agora", "ja", "aqui", "ai", "tomorrow", "today", "later", "now", "here", "rapido", "rapidinho", "again",
        "novamente",
    ]

    private struct Dictation {
        /// The words of the item end here.
        var before: Int
        var text: String
        /// It was between quotes, or said after a colon: whatever the words are, they are the text.
        var isExact: Bool
    }

    private static func dictation(_ said: LiveSpeechTokens, from head: Int) -> Dictation? {
        let words = said.words
        for index in (head - 1)..<words.count {
            let from = said.tokens[index].range.upperBound
            let to = index + 1 < words.count ? said.tokens[index + 1].range.lowerBound : said.text.endIndex
            let gap = said.text[from..<to]
            if let colon = gap.firstIndex(of: ":") {
                return Dictation(before: index + 1, text: String(said.text[said.text.index(after: colon)...]), isExact: true)
            }
            if let quote = gap.firstIndex(where: { "“\"«".contains($0) }) {
                let open = said.text.index(after: quote)
                guard let close = said.text[open...].firstIndex(where: { "”\"»".contains($0) }) else { return nil }
                // Nothing but a full stop may come after what is quoted.
                guard !said.text[close...].contains(where: { $0.isLetter || $0.isNumber }) else { return nil }
                let isMarked = index >= head && (marks.contains(words[index]) || words[index] == "com")
                return Dictation(before: isMarked ? index : index + 1, text: String(said.text[open..<close]), isExact: true)
            }
            guard index >= head, index + 1 < words.count else { continue }
            // "Com" says how as often as it says what ("com carinho", "com um elogio"): only after the item, and not before those.
            let isMark = marks.contains(words[index]) || words[index] == "com" && index > head
            guard isMark else { continue }
            guard !asksForWords.contains(words[index + 1]) || isExclamation(words[(index + 1)...]), words[index] != "com" || !manners.contains(words[index + 1]) && words.count > index + 2,
                  !(words[index] == "com" && manners.contains(words[index + 2])) else { return nil }
            return Dictation(before: index, text: said.text(from: index + 1), isExact: false)
        }
        return nil
    }

    private static let marks: Set<String> = ["dizendo", "escrevendo", "saying", "writing"]
    /// After "dizendo", these tell what the comment should be, not its words.
    private static let asksForWords: Set<String> = [
        "que", "that", "algo", "alguma", "algum", "something", "um", "uma", "a", "an", "some", "se", "if", "como", "how", "quanto", "o",
    ]
    private static let manners: Set<String> = [
        "muito", "muita", "bastante", "educacao", "carinho", "humor", "ironia", "gentileza", "cuidado", "calma", "elogio", "elogios", "piada", "emoji", "emojis",
        "figurinha", "gif", "foto", "imagem", "link", "resposta", "texto", "mensagem", "critica", "sarcasmo", "respeito", "simpatia", "entusiasmo",
        "alegria", "sinceridade", "base", "palavras", "certeza", "amor", "raiva", "prazer", "todo", "toda", "dois", "duas", "tres", "2", "3", "two", "three", "sure", "minhas", "meu", "meus", "minha",
    ]

    /// The item said after the words: "que lindo nesse post", "so nice on this post".
    private static func trailingItem(of text: String) -> (item: [String], text: String)? {
        let said = LiveSpeechTokens(writtenForPost: text)
        let words = said.words
        for count in [2, 3] where words.count > count {
            let tail = Array(words.suffix(count))
            guard plain.contains(tail[count - 1]) || nouns[tail[count - 1]] == .video,
                  count == 2 ? pointing.contains(tail[0]) && tail[0].hasPrefix("n") : ["on", "to", "em"].contains(tail[0]) && pointing.contains(tail[1])
            else { continue }
            let end = said.tokens[words.count - count].range.lowerBound
            return (tail, String(said.text[..<end]))
        }
        return nil
    }

    /// The text as it goes in the field: no quotes around it, a capital first, the marks of the speech kept.
    private static func written(_ text: String) -> String? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = text.first, "“\"«".contains(first), let last = text.last, "”\"»".contains(last), text.count > 2 {
            text = String(text.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        while text.last == "," { text.removeLast() }
        // A line break would be typed as Return, which may send by itself.
        guard text.contains(where: { $0.isLetter || $0.isNumber || $0.unicodeScalars.contains { $0.properties.isEmojiPresentation } }),
              !text.contains(where: \.isNewline), let first = text.first else { return nil }
        return SpokenName.written(in: first.uppercased() + text.dropFirst())
    }

    // MARK: - Courtesy

    private static let leadIns: [[String]] = [
        ["por", "favor"], ["voce", "pode"], ["voce", "consegue"], ["vc", "pode"], ["eu", "quero"], ["quero", "que", "voce"], ["quero"], ["pode"], ["poderia"], ["consegue"],
        ["can", "you"], ["could", "you"], ["i", "want", "to"], ["please"], ["agora"], ["entao"], ["ai"], ["ei"], ["oi"], ["hey"],
    ]
    private static let courtesies: [[String]] = [
        ["por", "favor"], ["pra", "mim"], ["para", "mim"], ["for", "me"], ["please"], ["agora"], ["now"], ["ai"], ["aqui"], ["here"], ["pfv"],
    ]

    private static func afterLeadIns(_ words: [String]) -> Int {
        var start = 0
        while let lead = leadIns.first(where: { words[start...].starts(with: $0) }) { start += lead.count }
        return start
    }

    private static func beforeCourtesy(_ words: [String], from start: Int) -> Int {
        var end = words.count
        while let courtesy = courtesies.first(where: { end - $0.count > start && Array(words[(end - $0.count)..<end]) == $0 }) { end -= courtesy.count }
        return end
    }
}

extension LiveSpeechTokens {
    /// `text` with the words recognizers write for "post" read as it, where it is what is pointed at or somebody's: "esse
    /// pulso", "o posto do Davi". What is dictated keeps its own, since only the word and not the text changes.
    init(writtenForPost text: String) {
        let heard = LiveSpeechTokens(text)
        var tokens = heard.tokens
        let words = heard.words
        for index in tokens.indices where Self.heardForPost.contains(words[index]) {
            let isPointed = index > 0 && Self.pointed.contains(words[index - 1])
            let isSomebodys = index + 2 < words.count && ["da", "do"].contains(words[index + 1])
            if isPointed || isSomebodys || words[index] == "posth" { tokens[index].word = "post" }
        }
        self.text = heard.text
        self.tokens = tokens
    }

    private static let heardForPost: Set<String> = ["posto", "poste", "poco", "pulso", "push", "posth"]
    private static let pointed: Set<String> = ["esse", "este", "nesse", "neste", "desse", "deste"]
}

extension ItemRequest {
    package func chineseItem(named name: String, isPerson: Bool) -> String {
        if action == .follow { return name.isEmpty ? "此账号" : "“\(name)”" }
        if !name.isEmpty && !isPerson { return "“\(name)”" }
        let noun = switch thing {
        case .post, .item, .account: "帖子"
        case .video: "视频"
        case .photo: "照片"
        case .comment: "评论"
        case .email: "邮件"
        case .product: "商品"
        }
        return name.isEmpty ? "此" + noun : "“\(name)”的" + noun
    }
}
