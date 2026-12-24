import Foundation
import VersaillesCore

/// How a spoken utterance is classified while a confirmation request is pending.
public enum ConfirmationUtteranceClassification: Hashable, Sendable {
    /// User explicitly approved and policy permits voice approval.
    case approve
    /// User explicitly declined, cancelled, or asked to stop.
    case reject
    /// User uttered a yes-like answer that cannot approve under current safety rules
    /// (for example physical-only confirmation or missing required terms on high risk).
    /// Must not be treated as a barge-in.
    case nonAuthorizingAffirmative
    /// Unrelated new command or request that should barge in and cancel the active turn.
    case bargeIn
}

/// Classifies spoken replies while confirmation is pending, delegating safety rules to
/// `ConfirmationResponseEvaluator` whenever a `SafetyEvaluation` is attached.
public enum ConfirmationMatcher: Sendable {
    private static let genericApprovalPhrases = buttonPhrases.union([
        "sim", "pode", "pode sim", "sim pode", "confirma", "confirmo", "confirmado", "aprovo", "aprovado",
        "autorizo", "autorizado", "yes", "yes confirm", "confirm", "confirmed", "approve", "approved",
        "allow", "allowed", "go ahead", "proceed",
    ])

    /// The word on the button. It approves whatever a voice may approve, without saying what: it is what the person
    /// would press. Nobody says it by chance, as they do "sim" and "pode", and the recognizer does not make it up.
    private static let buttonPhrases: Set<String> = [
        "confirmar", "confirma", "confirmo", "pode confirmar", "sim confirmar", "sim confirma", "sim confirmo",
        "confirm", "yes confirm", "确认",
    ]

    private static let genericRejectionPhrases: Set<String> = [
        "nao", "nao pode", "cancela", "cancelar", "cancele", "recuso", "recusar",
        "para", "pare", "parar", "interrompe", "interrompa", "no", "do not", "don t",
        "cancel", "stop", "reject", "rejected", "取消", "不要", "不确认", "别发了", "停止", "取消操作",
    ]

    public static func classify(
        _ text: String,
        evaluation: SafetyEvaluation?,
        voiceAllowed: Bool,
        expectedTerms: [String]
    ) -> ConfirmationUtteranceClassification {
        let normalized = normalize(text)
        guard !normalized.isEmpty else { return .bargeIn }

        // Confirmation answers are intentionally exact-match only. A compound sentence is a
        // new command, never an approval of the old pending action.
        if genericRejectionPhrases.contains(normalized) {
            return .reject
        }

        // Said back to somebody, it is no request either: it must not take the place of the question.
        if ["ok", "okay"].contains(normalized) { return .nonAuthorizingAffirmative }
        guard isExactAffirmative(normalized, evaluation: evaluation, expectedTerms: expectedTerms) else {
            return .bargeIn
        }

        if let evaluation {
            if voiceAllowed, buttonPhrases.contains(normalized), SpokenApproval.takesTheButtonsWord(evaluation) {
                return .approve
            }
            if ConfirmationResponseEvaluator.isApprovalText(
                normalized,
                evaluation: evaluation,
                expectedTerms: expectedTerms
            ) {
                return voiceAllowed ? .approve : .nonAuthorizingAffirmative
            }
            return .nonAuthorizingAffirmative
        }

        return voiceAllowed ? .approve : .nonAuthorizingAffirmative
    }

    /// Whether `text` can only be an answer to a question: an approval, alone or naming what is approved ("pode mandar"), or a
    /// refusal. What it answers, if anything, is `classify`'s to say.
    public static func isAnswer(_ text: String) -> Bool {
        let words = normalize(text)
        return genericApprovalPhrases.contains(words) || genericRejectionPhrases.contains(words) || namesItsAct(words)
    }

    /// The same for words said without the name and without the shortcut. A "sim", a "pode" or an "ok" alone is no
    /// answer then: people say them to each other, and the recognizer writes "Sim." over music with nobody talking.
    /// And a question is somebody asking ("Confirma?", "Pode mandar?"), unless it refuses: a "não" does nothing.
    static func isAnswerAlone(_ text: String) -> Bool {
        let words = normalize(text)
        if asks(text), !genericRejectionPhrases.contains(words) { return false }
        return buttonPhrases.contains(words) || genericRejectionPhrases.contains(words) || namesItsAct(words)
    }

    /// The recognizer writes the mark when the voice goes up at the end.
    private static func asks(_ text: String) -> Bool { text.contains { "?\u{FF1F}".contains($0) } }

    static func isRefusal(_ text: String) -> Bool { genericRejectionPhrases.contains(normalize(text)) }

    /// "pode mandar", "yes, send".
    private static func namesItsAct(_ words: String) -> Bool {
        ["enviar", "pagar", "apagar", "fechar"].contains { term in
            let said = ConfirmationResponseEvaluator.sayingTheTerms(words, [term])
            return genericApprovalPhrases.contains { said == "\($0) \(term)" }
        }
    }

    private static func isExactAffirmative(
        _ normalized: String,
        evaluation: SafetyEvaluation?,
        expectedTerms: [String]
    ) -> Bool {
        if genericApprovalPhrases.contains(normalized) {
            return true
        }

        let normalized = ConfirmationResponseEvaluator.sayingTheTerms(normalized, expectedTerms)
        let terms = expectedTerms
            .map { normalize($0) }
            .filter { !$0.isEmpty }
        guard !terms.isEmpty else { return false }

        // An approval may repeat the critical terms, and at high risk it has to, but the whole utterance
        // still has to be exactly an approval variant plus those terms — nothing more.
        let termSequence = terms.joined(separator: " ")
        for approval in genericApprovalPhrases {
            if normalized == "\(approval) \(termSequence)" || normalized == "\(termSequence) \(approval)" {
                return true
            }
        }
        return false
    }

    private static func normalize(_ text: String) -> String {
        // Punctuation stripping must not turn a Chinese question or quotation into consent.
        if text.contains("确认") {
            let exact = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if ["确认", "确认。", "确认！", "确认!", "确认."].contains(exact) { return "确认" }
            if exact != "不确认" { return "" }
        }
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "pt_BR"))
        let cleaned = folded.unicodeScalars.map { scalar -> Character in
            if CharacterSet.alphanumerics.contains(scalar) {
                return Character(scalar)
            }
            return " "
        }
        return String(cleaned)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }
}
