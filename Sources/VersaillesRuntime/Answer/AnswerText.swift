import Foundation
import VersaillesCore

/// An answer as the person may see it: plain words, with nothing secret read off the screen.
///
/// The text comes from the model, and part of it may come from a page. It is only ever drawn, spoken and copied; here
/// it also loses what could hide something in it, and any password, card or identity number.
enum AnswerText {
    /// More than the pill shows at once, and still a quick answer.
    static let maximumCharacters = 600
    static let hidden = "••••"

    /// `isComplete` false: `text` is still being written. What is not settled yet stays back: the word being written,
    /// and a number until something else follows it, so a card number is never on screen for an instant.
    static func visible(_ text: String, isComplete: Bool, redactor: PrivacyRedactor = PrivacyRedactor()) -> String {
        var text = plain(text)
        if let key = text.range(of: "-----BEGIN") { text = String(text[..<key.lowerBound]) }
        if !isComplete { text = settled(text) }
        text = withoutPasswords(redactor.redactText(text).text)
            .replacingOccurrences(of: #"<redacted:[a-z-]+>"#, with: hidden, options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        guard text.count > maximumCharacters else { return text }
        let cut = text.prefix(maximumCharacters - 1)
        return cut[..<(cut.lastIndex(of: " ") ?? cut.endIndex)] + "…"
    }

    /// One paragraph, with no control character, no invisible one that reorders or hides text, and no markdown.
    private static func plain(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator: scalars.append(" ")
            // The joiner holds some emoji together; every other format character is invisible.
            case .format where scalar.value != 0x200D: continue
            default: scalars.append(scalar)
            }
        }
        return String(scalars)
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            + (scalars.last.map { $0 == " " } == true ? " " : "")
    }

    private static func settled(_ text: String) -> String {
        // Chinese sentences have no separating whitespace. Keep incomplete numbers
        // and unfinished words behind the last safe boundary.
        guard let boundary = text.lastIndex(where: { " 。！？".contains($0) }) else { return "" }
        let whole = text[..<(text[boundary] == " " ? boundary : text.index(after: boundary))]
        // Digits with what may stand between those of one number.
        let end = whole.lastIndex { !$0.isNumber && !" .-/".contains($0) }.map(whole.index(after:)) ?? whole.startIndex
        let tail = whole[end...]
        return String(tail.contains(where: \.isNumber) ? whole[..<end] : whole)
    }

    /// What follows "a senha é", "o código é", "the PIN is" is hidden to the end of its sentence, also when it is a plain word.
    static func withoutPasswords(_ text: String) -> String {
        let protected = text.replacingOccurrences(
            of: #"(?:密码|口令|验证码|动态码|密钥|银行卡号|身份证号)\s*(?:是|为|[:：=])\s*[^。！？\n]+"#,
            with: hidden, options: .regularExpression
        )
        return PlainPassword.hidden(in: withoutOddWords(protected), by: hidden)
    }

    /// "a senha é Abc123", "password: hunter2": a word that no text would have there.
    private static func withoutOddWords(_ text: String) -> String {
        guard let regex = passwords else { return text }
        var result = text
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let range = Range(match.range(at: 1), in: text) else { continue }
            let word = text[range]
            let quoted = range.lowerBound > text.startIndex && "\"'“‘«".contains(text[text.index(before: range.lowerBound)])
            let core = word.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?)\"'”’»"))
            guard quoted || core.contains(where: { !$0.isLetter && $0 != "-" }) || core.dropFirst().contains(where: \.isUppercase)
            else { continue }
            result.replaceSubrange(range, with: hidden)
        }
        return result
    }

    private static let passwords = try? NSRegularExpression(
        pattern: #"(?i)\b(?:senhas?|passwords?|passcodes?|passphrases?|pin|cvv|cvc)\b[^.!?]{0,40}?(?:\s(?:é|e|is|são|are)\s|[:=]\s?)["'“‘«]?([^\s"”’»]+)"#
    )
}
