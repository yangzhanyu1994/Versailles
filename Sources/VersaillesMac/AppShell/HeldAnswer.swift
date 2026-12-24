import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime

/// The shortcut held over a question on the screen: what is said while it is down answers that question.
///
/// It listens with a microphone of its own, since the one of the request may be closed for good by then. Pressing cancels
/// nothing; releasing hands the words to the session, which decides what they approve. Words that are no answer come back
/// as a request. Made for one press.
@MainActor
public final class HeldAnswer {
    public enum Ending: Equatable, Sendable {
        /// The question took the words, or says how to answer it.
        case taken
        case request(Transcript)
        /// They came after the question's time.
        case expired
        /// Given up, or the question was answered meanwhile.
        case dropped
    }

    /// A recognizer that has to load first takes up to about 18 s.
    public nonisolated static let limit: Duration = .seconds(45)

    private let session: SessionCoordinator
    private let makeVoice: () async throws -> any InvocationVoiceControlling
    private var voice: (any InvocationVoiceControlling)?
    private let show: (String?) -> Void
    private let ended: (Ending) -> Void
    private let opensLate: () -> Void
    private let limit: Duration
    private var question: UUID?
    private var words: Transcript?
    private var listening = false
    private var released = false
    private var isOver = false
    private var opening: Task<Void, Never>?
    private var readers: [Task<Void, Never>] = []
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var closed = false
    private var delivering = false
    /// The answer before this one, until it was handed over, and the question it was for.
    private var previous: HeldAnswer?
    private var about: UUID?
    /// Pressed while the one before still became text: no microphone opens for this one until it was handed over.
    public private(set) var isWaiting = false

    /// What was said is not text yet, here or in one before.
    public var isBecomingWords: Bool { previous?.isBecomingWords == true || released && !isOver && !delivering }

    /// `voice`: a microphone nobody else reads, made while the session closes its own. `show`: writes what is heard under the question; nil takes it away. `ended` runs once, with the microphone closed. `opensLate`: it waited for the one before, and listens from now on.
    public init(session: SessionCoordinator, voice: @escaping () async throws -> any InvocationVoiceControlling,
                limit: Duration = HeldAnswer.limit, opensLate: @escaping () -> Void = {},
                show: @escaping (String?) -> Void, ended: @escaping (Ending) -> Void) {
        self.session = session
        makeVoice = voice
        self.limit = limit
        self.show = show
        self.ended = ended
        self.opensLate = opensLate
    }

    /// The shortcut went down. `previous`: an answer just before this one, handed over before this one opens. If it still
    /// was no text, this one is for the same question and for no other.
    public func begin(after previous: HeldAnswer? = nil) {
        self.previous = previous
        isWaiting = previous?.isBecomingWords == true
        let isForTheSame = isWaiting || previous?.delivering == true && previous?.isOver == false
        opening = Task {
            await previous?.handOver()
            about = previous?.question ?? previous?.about
            self.previous = nil
            guard !isOver else { return }
            if isForTheSame, about == nil { return finish(.dropped) }
            if isWaiting { opensLate() }
            isWaiting = false
            await open(for: isForTheSame ? about : nil)
        }
    }

    /// The shortcut came up after the tap limit: what was said is the answer.
    public func release() {
        guard !isOver, !released else { return }
        released = true
        // Nothing listened to it.
        guard !isWaiting else { return finish(.dropped) }
        if listening { Task { [voice] in await voice?.finishUtterance() } }
        readers.append(Task { [weak self, limit] in
            guard (try? await Task.sleep(for: limit)) != nil else { return }
            ShortcutTrace.log("answer: no end of speech in time", level: .error)
            self?.finish(.dropped)
        })
    }

    /// A tap, or another key joined the shortcut: nothing said counts, and the question stays as it was.
    public func drop() { finish(.dropped) }

    /// Returns when the microphone is closed. Words for a question whose time ran out are waited for; any other end of the
    /// session ends them too.
    public func settle() async {
        if let question, await session.questionExpired(question) {} else { drop() }
        await previous?.settle()
        await close()
    }

    /// What was already said is delivered; one with the shortcut still down is dropped.
    private func handOver() async {
        if !released { drop() }
        await close()
    }

    /// Returns when it is over and its microphone closed.
    private func close() async {
        guard !closed else { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    private func open(for expected: UUID?) async {
        guard !isOver else { return }
        guard let asked = await session.beginHeldAnswer(for: expected) else { return finish(.dropped) }
        guard !isOver else { return }
        question = asked
        let voice: any InvocationVoiceControlling
        do { voice = try await makeVoice() } catch { return fail(error) }
        guard !isOver else { return }
        self.voice = voice
        readers.append(Task { [weak self, voice] in
            for await event in voice.events {
                guard !Task.isCancelled, let self else { break }
                await hear(event)
            }
        })
        readers.append(Task { [weak self, voice] in
            for await error in voice.errors {
                guard !Task.isCancelled else { break }
                self?.fail(error)
            }
        })
        await voice.setManualEndpointing(true)
        do {
            try await voice.startListening(
                locale: SpeechLanguage.currentLocale(), format: AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16))
        } catch {
            return fail(error)
        }
        guard !isOver else { return }
        listening = true
        ShortcutTrace.log("answer: listening")
        if words == nil { show(Self.speakNow) }
        if released { await voice.finishUtterance() }
    }

    static let speakNow = appText("Pode falar", "Go ahead", chinese: "继续执行")

    private func fail(_ error: any Error) {
        guard !isOver else { return }
        ShortcutTrace.log("answer: microphone failed: \(ShortcutTrace.describe(error))", level: .error)
        show(SpokenMessages.answerUnheard())
        finish(.taken)
    }

    private func hear(_ event: VoiceEvent) async {
        guard !isOver else { return }
        switch event {
        case let .transcript(heard):
            let text = heard.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            guard heard.isFinal else { return show(text) }
            var whole = heard
            // One final brings the whole speech. If two ever come, none is lost: a "não" before a yes still counts.
            if let before = words { whole.text = before.text + ". " + text }
            whole.origin = .shortcut
            words = whole
            show(whole.text)
        case .endpointReached:
            await deliver()
        case .userSpeechStarted, .speechStarted, .speechFinished, .bargeInDetected:
            break
        }
    }

    private func deliver() async {
        guard let question else { return finish(.dropped) }
        delivering = true
        let now = Date()
        let said = words ?? Transcript(id: UUID(), text: "", isFinal: true, locale: SpeechLanguage.currentLocale(), startedAt: now,
                                       updatedAt: now, providerID: "shortcut", origin: .shortcut)
        let ending = await session.answer(said, to: question)
        ShortcutTrace.log("answer: ended as \(ending)")
        switch ending {
        case .taken: finish(.taken)
        case .request: finish(.request(said))
        case .expired: finish(.expired)
        case .closed: finish(.dropped)
        }
    }

    private func finish(_ ending: Ending) {
        guard !isOver else { return }
        isOver = true
        // Taken: the question goes away with its line, or already says how to answer.
        if ending != .taken, question != nil { show(nil) }
        Task { [self] in
            // A microphone still opening is closed once it opened.
            await opening?.value
            for reader in readers { reader.cancel() }
            await voice?.stopListening()
            await session.endHeldAnswer()
            closed = true
            ended(ending)
            for waiter in waiting { waiter.resume() }
            waiting = []
        }
    }
}
