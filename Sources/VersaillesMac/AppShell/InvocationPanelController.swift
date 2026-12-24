import AppKit
import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

public protocol InvocationVoiceControlling: Sendable {
    var events: AsyncStream<VoiceEvent> { get }
    var errors: AsyncStream<VersaillesError> { get }
    var level: AsyncStream<Float> { get }
    func startListening(locale: String, format: AudioFormat) async throws
    func stopListening() async
    /// The same after a request made by voice: the microphone goes on for whoever hears "pare" while it runs.
    func stopListeningAfterTheRequest() async
    /// The microphone and the recognizer are really running. `VoicePipeline.start` can return without
    /// error and without listening (a stop crossed it), so the panel checks.
    var isListeningNow: Bool { get async }
    /// Hold to talk: a pause does not end the utterance; `finishUtterance()` does. Set before `startListening`.
    func setManualEndpointing(_ manual: Bool) async
    /// Ends the utterance now (the shortcut was released): the final transcript and `endpointReached` follow.
    func finishUtterance() async
}

public extension InvocationVoiceControlling {
    var isListeningNow: Bool { get async { true } }
    func stopListeningAfterTheRequest() async { await stopListening() }
    func setManualEndpointing(_ manual: Bool) async {}
    func finishUtterance() async {}
}

public struct InvocationVoiceAdapter: InvocationVoiceControlling {
    let pipeline: VoicePipeline
    public let events: AsyncStream<VoiceEvent>
    public let errors: AsyncStream<VersaillesError>
    public let level: AsyncStream<Float>

    @MainActor
    public init(pipeline: VoicePipeline) async {
        self.pipeline = pipeline
        events = await pipeline.events
        errors = await pipeline.errors
        level = await pipeline.level
    }

    public func startListening(locale: String, format: AudioFormat) async throws {
        try await pipeline.start(locale: locale, format: format)
    }

    public func stopListening() async {
        await pipeline.stop()
    }

    public func stopListeningAfterTheRequest() async {
        await pipeline.stop(leavingItFor: .nextRequest)
    }

    public var isListeningNow: Bool {
        get async { await pipeline.isListeningNow }
    }

    public func setManualEndpointing(_ manual: Bool) async {
        await pipeline.setManualEndpointing(manual)
    }

    public func finishUtterance() async {
        await pipeline.finishUtterance()
    }
}

/// How a submitted request ended, as far as the panel is concerned.
public enum InvocationTurnEnding: Hashable, Sendable {
    /// Done, failed, refused or stopped: the panel closes, as always.
    case finished
    /// The assistant asked the person something (the planner's `ask`): the question waits for the answer.
    case asked
    /// The session took the words for nobody's request: nothing ran.
    case ignored
}

/// How a clause said while the shortcut was held ended, as far as the panel is concerned.
public enum InvocationClauseEnding: Hashable, Sendable {
    /// It ran (done, failed, refused or stopped: the session says which on its own).
    case handled
    /// The router took it for words not addressed to the assistant: nothing ran, and nothing says so but the panel.
    case ignored
}

public protocol InvocationTurnCoordinating: Sendable {
    func runTurn(transcript: Transcript) async
    /// Runs a clause said while the shortcut was held, as a turn of its own, and says whether the session ignored it.
    /// By default it runs `runTurn` and the clause counts as handled.
    func runClauseTurn(transcript: Transcript) async -> InvocationClauseEnding
    /// Runs a request typed or spoken in the panel and says how it ended. By default it runs `runTurn` and the turn
    /// counts as finished.
    func runSubmittedTurn(transcript: Transcript) async -> InvocationTurnEnding
    /// The final turn after live speech: `createdItemApplication` is the app in which a new note, window or
    /// tab was already created while the person spoke (nil when none was).
    func runTurn(transcript: Transcript, createdItemApplication: AppRef?) async
    func interrupt() async
    /// Stops the running request, saying what stopped it: the shortcut pressed again, or Escape.
    func interrupt(source: InterruptSource) async
    /// Stops the running request while the person still holds the shortcut and talks ("para" said in the middle):
    /// the microphone the panel listens with stays open. By default the same as `interrupt(source:)`.
    func interruptKeepingMicrophone(source: InterruptSource) async
    /// A partial of the speech still being held, for speculation only; never executes anything.
    func speculate(partial: Transcript) async
    /// The pill opened and the person may talk: the screen is read and the connections warmed, beside the microphone.
    /// Returns at once. `handsOverPartials`: the partials come through `speculate(partial:)` (held).
    func beginSpeech(handsOverPartials: Bool) async
    /// The speech was given up before it became a request: everything started for it ends now, model call included.
    func cancelSpeech() async
    /// A question waits on the screen: what is said now may be its answer. False by default.
    var isAsking: Bool { get async }
    /// "Para" in a conversation with nothing running: "Which one: …?" does not wait any more.
    func dropWhichOne() async
}

extension InvocationTurnCoordinating {
    public var isAsking: Bool { get async { false } }
    public func dropWhichOne() async {}
    public func speculate(partial: Transcript) async {}
    public func beginSpeech(handsOverPartials: Bool) async {}
    public func cancelSpeech() async {}

    public func runSubmittedTurn(transcript: Transcript) async -> InvocationTurnEnding {
        await runTurn(transcript: transcript)
        return .finished
    }

    public func runTurn(transcript: Transcript, createdItemApplication: AppRef?) async {
        await runTurn(transcript: transcript)
    }

    public func interrupt(source: InterruptSource) async {
        await interrupt()
    }

    public func runClauseTurn(transcript: Transcript) async -> InvocationClauseEnding {
        await runTurn(transcript: transcript)
        return .handled
    }

    public func interruptKeepingMicrophone(source: InterruptSource) async {
        await interrupt(source: source)
    }
}

/// The time the stability of a partial is measured by, and the sleep that waits for it: always the same clock.
public struct SpeechTime: Sendable {
    let now: @Sendable () -> ContinuousClock.Instant
    let sleep: @Sendable (Duration) async throws -> Void

    public init(
        now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.now = now
        self.sleep = sleep
    }
}

public struct InvocationCoordinatorAdapter: InvocationTurnCoordinating {
    let session: SessionCoordinator

    public init(session: SessionCoordinator) { self.session = session }

    public var isAsking: Bool { get async { await session.isAsking } }
    public func dropWhichOne() async { await session.dropWhichOne() }

    public func runTurn(transcript: Transcript) async {
        await session.runTurn(transcript: transcript)
    }

    /// The session marks the end of a turn that asked with `turnFinished` "ask", buffered before `runTurn` returns.
    public func runSubmittedTurn(transcript: Transcript) async -> InvocationTurnEnding {
        let completion = await TurnCompletion(session: session)
        await session.runTurn(transcript: transcript)
        return await completion.submittedEnding()
    }

    public func runTurn(transcript: Transcript, createdItemApplication: AppRef?) async {
        await session.runTurn(transcript: transcript, createdItemApplication: createdItemApplication)
    }

    public func interrupt() async {
        await session.interrupt(source: .escapeKey)
    }

    public func interrupt(source: InterruptSource) async {
        await session.interrupt(source: source)
    }

    /// The session marks a turn it ignored with `turnFinished` "ignored", buffered before `runTurn` returns.
    public func runClauseTurn(transcript: Transcript) async -> InvocationClauseEnding {
        let completion = await TurnCompletion(session: session)
        await session.runClauseTurn(transcript: transcript)
        return await completion.endedIgnored() ? .ignored : .handled
    }

    public func interruptKeepingMicrophone(source: InterruptSource) async {
        await session.interrupt(source: source, keepsMicrophone: true)
    }

    public func speculate(partial: Transcript) async {
        await session.speculate(partial: partial)
    }

    public func beginSpeech(handsOverPartials: Bool) async {
        await session.beginPanelSpeech(handsOverPartials: handsOverPartials)
    }

    public func cancelSpeech() async {
        await session.cancelPanelSpeech()
    }
}

@MainActor
public final class InvocationPanelController {
    private let model: InvocationPanelModel
    private let voice: any InvocationVoiceControlling
    private let coordinator: any InvocationTurnCoordinating
    private let idleTimeout: Duration
    private let typingTimeout: Duration
    private let failureHold: Duration
    private let failureSleep: @Sendable (Duration) async throws -> Void
    private let present: () -> Void
    private let dismiss: () -> Void
    private let announce: (String) -> Void
    private let onFailure: (String) -> Void
    /// Runs before a submitted request starts its turn: the panel gives the screen back to the app that was in
    /// front, so the session never sees (or acts on) Versailles' own window.
    private let releaseFocus: @MainActor () async -> Void
    /// Shows the pill for a held shortcut without taking the keyboard from the app in front: the person is talking.
    private let presentForVoice: (() -> Void)?
    /// The pill became the typing field: it takes the keyboard, with the caret in the field.
    private let focusForTyping: () -> Void
    /// Whether the pill's window has the keyboard now. Read when a session starts and at each `keyboardMoved()`.
    private let hasKeyboardFocus: () -> Bool
    /// The session's own pill steps aside when the typing field takes its words over (a question asked back).
    private let sessionPillYields: () -> Void
    /// Takes the listening pill off the screen, without closing it, while an answer has its place.
    private let hideForAnswer: () -> Void
    /// The answer to a question of this conversation is on screen, where the listening pill was.
    private var answerHasThePlace = false
    /// This opening will not use the voice after all (a tap that types, or a microphone that is not there): the
    /// recognizer the press started loading gives back what it loaded. Called at most once per opening.
    private let voiceNotNeeded: (String) -> Void

    private var session: InvocationSession?
    private var idleTimer: Task<Void, Never>?
    private var voiceTask: Task<Void, Never>?
    private var levelTask: Task<Void, Never>?
    private var errorTask: Task<Void, Never>?
    private var submissionTask: Task<Void, Never>?
    private var microphoneTask: Task<Void, Never>?
    /// The limit for the microphone to open. Its own task, since `startListening` cannot be cancelled: whoever gives the
    /// opening up ends the limit too.
    private var microphoneWatchdog: Task<Void, Never>?
    /// Counts the openings of the microphone: one that returns late must not close the one after it.
    private var microphoneOpening = 0
    private var finalVoiceTranscript: Transcript?
    private var isOpen = false
    /// Showing an error before closing. Only Escape, the shortcut or the hold's end act now.
    private var failureTask: Task<Void, Never>?
    /// Speech started but no endpoint (and so no transcript) came back in time.
    private var voiceWatchdog: Task<Void, Never>?
    private let voiceLimit: Duration
    /// Opening the microphone (permission, voice processing, engine) must return within this.
    private let microphoneLimit: Duration
    /// With the microphone open, the first audio level must arrive within this.
    private let audioLimit: Duration
    /// How the two microphone watchdogs wait. Real time in the app; a test passes its own gate so the outcome
    /// never depends on how loaded the machine is.
    private let watchdogSleep: @Sendable (Duration) async throws -> Void
    /// How long the words being said have stayed the same. Tests move it themselves.
    private let speechTime: SpeechTime
    private var heardAudio = false
    private var audioWatchdog: Task<Void, Never>?
    private var lastLoggedState: InvocationState?
    /// Held to talk: the shortcut's keys are still down. Typing is ignored and a pause does not end the speech.
    private var holding = false
    /// The hold ended as talk; the speech is being finished and sent.
    private var holdReleased = false
    private var awaitsWords = false {
        didSet { if !awaitsWords { model.stillTranscribing(false) } }
    }
    /// The release came before the microphone was open: finish as soon as it is.
    private var finishWhenListening = false
    private var microphoneListening = false
    private var liveSpeech: LiveSpeechCoordinator?
    /// What a new utterance of an open conversation is read with.
    private var liveSpeechGrammar: (fastPath: FastPathEngine, names: (@Sendable () -> [String])?, recentLine: (@Sendable () -> String?)?)?
    /// What was heard, written only when the owner of this Mac asked for it (`TranscriptDebugLog`).
    var transcripts = ShortcutTrace.transcripts
    /// Open conversation ("Ativar escuta"): how long it lasts after the last accepted request, and whether words
    /// heard in it are a request at all, given whether this Mac was playing sound. Nil: one request per opening.
    private var conversation: Conversation?
    private struct Conversation {
        let window: Duration
        let soundPlaying: () -> Bool?
        let isRequest: (_ words: String, _ soundPlaying: Bool) -> Bool
        let hintOverSound: (_ words: String) -> String?
        let saidByName: (_ words: String) -> String?
        let passesWhenNobodyCanTell: (_ words: String) -> Bool
        let measure: (Transcript) async -> MeasuredVoice?
        let measureBySound: (Transcript) -> MeasuredVoice?
    }
    /// The last final was of this Mac: the end of it is still to come.
    private var hasSetAside = false
    /// The words of a final are being compared with what this Mac played: the window does not close on them.
    private var isMeasuring = false
    private var windowEndedMeanwhile = false
    /// The pill said, in this conversation, how to be heard over sound. Once is enough: a video keeps talking.
    private var gaveSoundHint = false
    private var soundHint: Task<Void, Never>?
    /// The line shown for a moment, and the pill's own, which comes back after it.
    private var passingLine: (shown: String, before: String?)?
    nonisolated static let soundHintDuration: Duration = .seconds(2)
    /// Another process was playing at some moment of the utterance being said. It holds until the utterance ends: a
    /// video that stops right after its sentence was still what the microphone heard.
    private var utteranceHeardSound = false
    /// The utterance being said has words already.
    private var utteranceHasWords = false
    /// This opening is a conversation: a final ends an utterance, not the pill.
    private var conversing = false
    private var conversationHadRequest = false
    /// The final of the last utterance came: the next words are a new one.
    private var utteranceEnded = false
    /// An early request of a conversation is running under the pill: the session's own pill stays away.
    private var conversationPillShowsTurn = false
    /// The shortcut is held over a question: the microphone is the answer's, and this panel leaves it alone.
    private var answering = false
    /// The pill took the keyboard and has not given it back: no action may run under it.
    private var pillHasKeyboard = false
    /// The app in front when the screen was last read for the words being said.
    private var screenReadApp: String?

    /// A conversation is open: the pill is not key, Escape closes it and a click elsewhere does not.
    public var isConversing: Bool { isOpen && conversing }
    /// The last closing ended a conversation: the person, or the silence, ended the listening.
    public private(set) var closedConversation = false
    private var liveSpeechStabilityTask: Task<Void, Never>?
    /// Held partials on their way to the session for speculation, newest only, one at a time (`feedSpeculation`).
    private var speculationFeed: AsyncStream<Transcript>.Continuation?
    /// The session was told this opening is for speech (`beginSpeech`), and not yet that the speech was given up.
    private var speechBegan: Task<Void, Never>?
    /// The last speech given up, on its way to the session: the next opening waits for it, or it would end that one.
    private var speechGivenUp: Task<Void, Never>?
    private var liveSpeechQueueTask: Task<Void, Never>?
    private var liveSpeechQueue: [LiveSpeechRequest] = []
    private var liveSpeechHadEarlyAction = false
    private var liveSpeechNeedsFinalTurn = false
    private var liveSpeechEndpointPending = false
    private var liveSpeechFinalHandled = false
    /// The app in which this utterance's own new note/window/tab ran while the person spoke.
    private var liveSpeechCreatedItem: AppRef?
    /// The session reported an error during the early clause running now (the pill shows it instead of what was done).
    private var liveSpeechActionFailed = false
    /// A turn of the live speech queue (an early clause or the final) is running in the session now.
    private var liveSpeechTurnRunning = false
    /// A stop said while holding, on its way to the session. Nothing queued starts before it arrives.
    private var liveSpeechStopTask: Task<Void, Never>?
    /// The session ignored a clause said while holding: the end says so instead of closing as done.
    private var liveSpeechIgnoredClause = false
    /// What the session told the person of the request that is ending in this conversation (why it did nothing, what it
    /// did not find). The listening pill comes back over the session's own at once, and says it until new words come.
    private var conversationTold: String?
    /// Words said over sound that passed as a player's, and that the session set aside for want of one on the screen.
    private var setAsideOverSound: String?
    /// The clause turn that just ended, when the session ignored it: what depends on it goes with it to the final.
    private var liveSpeechIgnoredRequest: LiveSpeechRequest?
    /// Why the listening ended was written for this opening.
    private var listeningEndLogged = false
    /// The session behind the pill stopped while an error showed: the shortcut then only closes the error.
    private var sessionStoppedBehindFailure = false
    /// The assistant's question written over the typing field, waiting for the answer: no idle timeout meanwhile.
    private var pendingQuestion: String?
    /// The last words the session wrote on its pill as a notice while a typed request ran. A question asked back
    /// comes that way (`.interrupted` with the question), and the end of the turn says whether it was one.
    private var submissionMessage: String?
    /// `voiceNotNeeded` already ran for this opening.
    private var voiceReleased = false
    /// The app in front right now (bundle identifier). A new note/window/tab said while holding runs only
    /// once the app this request opened is the one in front.
    private let frontmostApplication: @MainActor () -> String?
    /// How long a new note/window/tab waits for that app to come to the front before going to the final turn.
    private let frontmostLimit: Duration
    /// Read only after the microphone failed to open, to say why when the Mac can tell (a closed lid). The
    /// default reads nothing, so a test never depends on the machine it runs on; the app passes the real one.
    private let microphoneCircumstances: @Sendable () -> MicrophoneCircumstances

    public var isActive: Bool { isOpen }
    /// The shortcut came up and what was said with it is not text yet. Another press then is no order to cancel it.
    public var isWaitingForWords: Bool { isOpen && awaitsWords && failureTask == nil && session?.state == .voice }
    /// Open in hold mode with the keys still down.
    public var isHolding: Bool { isOpen && holding }
    /// The pill shows an error and closes by itself shortly.
    public var isShowingFailure: Bool { failureTask != nil }
    var hasIdleTimer: Bool { idleTimer != nil }
    /// What the idle timer still waits for (read by tests).
    var remainingTimeoutForTesting: Duration? { session?.remainingTimeout }
    /// The first audio level reached the panel (read by tests to know the level stream was consumed).
    var heardAudioForTesting: Bool { heardAudio }
    /// `startListening` returned and the audio watchdog is armed (read by tests).
    var microphoneListeningForTesting: Bool { microphoneListening }
    /// The task that releases the focus and runs the turn of the last submission.
    var submissionTaskForTesting: Task<Void, Never>? { submissionTask }
    /// The question waiting in the typing field for its answer (read by tests).
    var pendingQuestionForTesting: String? { pendingQuestion }

    public init(
        model: InvocationPanelModel,
        voice: any InvocationVoiceControlling,
        coordinator: any InvocationTurnCoordinating,
        idleTimeout: Duration = InvocationConfiguration.defaultIdleTimeout,
        typingTimeout: Duration = InvocationConfiguration.defaultTypingTimeout,
        failureHold: Duration = .seconds(3),
        failureSleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        voiceLimit: Duration = .seconds(45),
        microphoneLimit: Duration = .seconds(6),
        audioLimit: Duration = .seconds(3),
        watchdogSleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        speechTime: SpeechTime = SpeechTime(),
        present: @escaping () -> Void,
        dismiss: @escaping () -> Void,
        announce: @escaping (String) -> Void,
        onFailure: @escaping (String) -> Void = { _ in },
        releaseFocus: @escaping @MainActor () async -> Void = {},
        presentForVoice: (() -> Void)? = nil,
        focusForTyping: @escaping () -> Void = {},
        hasKeyboardFocus: @escaping () -> Bool = { false },
        sessionPillYields: @escaping () -> Void = {},
        hideForAnswer: @escaping () -> Void = {},
        voiceNotNeeded: @escaping (String) -> Void = { _ in },
        frontmostApplication: @escaping @MainActor () -> String? = {
            NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        },
        frontmostLimit: Duration = .seconds(2),
        microphoneCircumstances: @escaping @Sendable () -> MicrophoneCircumstances = { .unread }
    ) {
        self.model = model
        self.voice = voice
        self.coordinator = coordinator
        self.idleTimeout = idleTimeout
        self.typingTimeout = typingTimeout
        self.failureHold = failureHold
        self.failureSleep = failureSleep
        self.voiceLimit = voiceLimit
        self.microphoneLimit = microphoneLimit
        self.audioLimit = audioLimit
        self.watchdogSleep = watchdogSleep
        self.speechTime = speechTime
        self.present = present
        self.dismiss = dismiss
        self.announce = announce
        self.onFailure = onFailure
        self.releaseFocus = releaseFocus
        self.presentForVoice = presentForVoice
        self.focusForTyping = focusForTyping
        self.hasKeyboardFocus = hasKeyboardFocus
        self.sessionPillYields = sessionPillYields
        self.hideForAnswer = hideForAnswer
        self.voiceNotNeeded = voiceNotNeeded
        self.frontmostApplication = frontmostApplication
        self.frontmostLimit = frontmostLimit
        self.microphoneCircumstances = microphoneCircumstances
        model.configure(
            draftChanged: { [weak self] in self?.textChanged($0) },
            submit: { [weak self] in self?.handle(.submitPressed) },
            cancel: { [weak self] in self?.cancel() })
    }

    /// Supplies the same local grammar and installed-app catalog used by the session router.
    /// `applicationNames` (local only, never logged) lets "abre as notas" run as soon as the name is stable.
    /// `recentLine`: what the request before left to go on with (`RecentRequest`).
    public func configureLiveSpeech(
        fastPath: FastPathEngine, applicationNames: (@Sendable () -> [String])? = nil, recentLine: (@Sendable () -> String?)? = nil
    ) {
        liveSpeechGrammar = (fastPath, applicationNames, recentLine)
        liveSpeech = LiveSpeechCoordinator(fastPath: fastPath, applicationNames: applicationNames, recentLine: recentLine,
                                           now: speechTime.now)
    }

    /// Hears a held request with the same grammar and does nothing before the shortcut comes up: the whole sentence is
    /// judged once (`SpokenTest`). What is heard is never written, whatever this Mac's debug setting says.
    public func configureListeningOnly(fastPath: FastPathEngine) {
        liveSpeechGrammar = (fastPath, nil, nil)
        liveSpeech = nil
        transcripts = .disabled
    }

    /// Makes an opening for speech without the key held a conversation: after each request the pill listens for
    /// the next one, until the shortcut, Escape, "pare de ouvir" or `window` without a request.
    /// `soundPlaying`: whether another process of this Mac is playing sound, nil when it cannot tell, which is read as
    /// playing. Read while words are being said, so it must return at once.
    /// `isRequest` is the rule of the open window after a call by name. Needs `configureLiveSpeech`.
    /// `hintOverSound`: the line the pill shows for a moment when words were ignored only because something plays; nil for
    /// words that ask for nothing. `saidByName`: what follows the assistant's name, nil when the words do not open with it;
    /// an answer said so counts over sound too. `measure`: what the microphone says of the words of a final
    /// said over sound (`Transcript.measured`). Of somebody near, they need no name; of the loudspeaker, they ask for nothing.
    /// `measureBySound`: the same at once, for words that ask for nothing anyway. `passesWhenNobodyCanTell`: what is obeyed
    /// besides `isRequest` when it says nothing.
    public func configureConversation(
        window: Duration, soundPlaying: @escaping () -> Bool?,
        isRequest: @escaping (_ words: String, _ soundPlaying: Bool) -> Bool,
        hintOverSound: @escaping (_ words: String) -> String? = { _ in nil },
        saidByName: @escaping (_ words: String) -> String? = { _ in nil },
        passesWhenNobodyCanTell: @escaping (_ words: String) -> Bool = { _ in false },
        measure: @escaping (Transcript) async -> MeasuredVoice? = { _ in nil },
        measureBySound: @escaping (Transcript) -> MeasuredVoice? = { _ in nil }
    ) {
        conversation = Conversation(window: window, soundPlaying: soundPlaying, isRequest: isRequest, hintOverSound: hintOverSound,
                                    saidByName: saidByName, passesWhenNobodyCanTell: passesWhenNobodyCanTell,
                                    measure: measure, measureBySound: measureBySound)
    }

    /// `hold`: opened by pressing the shortcut, which is still down. The microphone opens now and listens until
    /// `endHold`; nothing typed counts meanwhile (a dictation app pasting into the field must not stop the
    /// microphone, as Sotto did on 20/12/2026).
    /// `words`: already on the pill this opening goes on from (``EarlyCallPill``); they stay on it.
    public func open(
        mode: InvocationMode = .unified,
        voiceSkippedInOnboarding: Bool = false,
        hold: Bool = false,
        words: String? = nil
    ) {
        guard !isOpen else { return }
        isOpen = true
        holding = hold && !voiceSkippedInOnboarding && mode != .textOnly
        holdReleased = false
        awaitsWords = false
        finishWhenListening = false
        microphoneListening = false
        finalVoiceTranscript = nil
        liveSpeechHadEarlyAction = false
        liveSpeechNeedsFinalTurn = false
        liveSpeechEndpointPending = false
        liveSpeechFinalHandled = false
        liveSpeechCreatedItem = nil
        liveSpeechActionFailed = false
        liveSpeechIgnoredClause = false
        liveSpeechIgnoredRequest = nil
        conversing = conversation != nil && liveSpeechGrammar != nil && !holding
            && !voiceSkippedInOnboarding && mode != .textOnly
        conversationHadRequest = false
        conversationTold = nil
        setAsideOverSound = nil
        utteranceHeardSound = false
        utteranceHasWords = false
        gaveSoundHint = false
        utteranceEnded = false
        closedConversation = false
        sessionStoppedBehindFailure = false
        listeningEndLogged = false
        voiceReleased = false
        model.resetComposer()
        let mode = holding ? InvocationMode.voiceOnly : mode
        model.listening = holding ? .held : conversing || (mode == .voiceOnly && !voiceSkippedInOnboarding) ? .open : nil
        model.update(phase: .ready, mode: mode, announcement: nil, audioLevel: 0)
        var invocation = InvocationSession(configuration: .init(
            mode: mode, voiceSkippedInOnboarding: voiceSkippedInOnboarding,
            idleTimeout: idleTimeout, typingTimeout: typingTimeout))
        let effects = invocation.start()
        _ = invocation.handle(.keyboardFocusChanged(hasKeyboardFocus()))
        // Keys down means talking: listening from the first instant, with no idle timeout while held.
        if holding { _ = invocation.handle(.userSpeechStarted) }
        execute(effects, synchronizeState: false)
        session = invocation
        ShortcutTrace.log("panel opened voice=\(!voiceSkippedInOnboarding && mode != .textOnly) hold=\(holding)")
        // Asked for before the pill shows, never waited for: the microphone is already opening.
        if !voiceSkippedInOnboarding, mode != .textOnly {
            beginSpeech(handsOverPartials: (holding || conversing) && liveSpeech != nil)
        }
        pillHasKeyboard = !(holding && presentForVoice != nil)
        if holding, let presentForVoice { presentForVoice() } else { present() }
        subscribeToVoice()
        synchronize()
        if let words { model.hear(words) }
        if conversing { armConversationWindow() }
    }

    private func beginSpeech(handsOverPartials: Bool, after prepare: (@MainActor () async -> Void)? = nil) {
        screenReadApp = frontmostApplication()
        speechBegan = Task { [coordinator, speechGivenUp] in
            await speechGivenUp?.value
            await prepare?()
            await coordinator.beginSpeech(handsOverPartials: handsOverPartials)
        }
    }

    /// Speech began in a conversation, or another app came to the front while it goes on: the screen is read now,
    /// beside the words, so the request finds it ready, as with the shortcut held. A pill with the keyboard gives it
    /// back first: words are being said, and what is in front is what they are about.
    private func readScreenForSpeech() {
        guard conversing, isOpen, failureTask == nil, liveSpeechQueueTask == nil else { return }
        let returnsKeyboard = pillHasKeyboard
        giveUpSpeech()
        guard returnsKeyboard else { return beginSpeech(handsOverPartials: true) }
        beginSpeech(handsOverPartials: true) { [weak self] in
            guard let self, isOpen, conversing else { return }
            await releaseFocus()
            guard isOpen, conversing else { return }
            pillHasKeyboard = false
            presentForVoice?()
            screenReadApp = frontmostApplication()
        }
    }

    /// The held shortcut came up. A tap turns the pill into the typing field and throws the audio away; a
    /// longer hold ends the speech and sends it.
    public func endHold(_ release: ShortcutHold.Release) {
        guard isOpen, holding, failureTask == nil else { return }
        holding = false
        switch release {
        case .tap:
            model.listening = nil
            logListeningEnd("tap")
            ShortcutTrace.log("hold ended as a tap: typing, audio discarded")
            // The speech is thrown away for typing: a clause of it still running stops too, as on Escape.
            interruptRunningLiveTurn(source: .shortcut, reason: "tap")
            giveUpSpeech()
            finalVoiceTranscript = nil
            resetLiveSpeech()
            stopMicrophone()
            releaseVoice("tap")
            execute(startTypingSession())
            // 20/12/2026: the field showed but the keys went elsewhere (a beep) until a click.
            focusForTyping()
        case .talk:
            logListeningEnd("release")
            holdReleased = true
            awaitsWords = true
            stopSpeculationFeed()
            liveSpeechStabilityTask?.cancel()
            liveSpeechStabilityTask = nil
            if liveSpeechHadEarlyAction { liveSpeechNeedsFinalTurn = true }
            liveSpeechEndpointPending = false
            synchronize()
            if microphoneListening {
                ShortcutTrace.log("hold ended as talk: finishing the speech")
                Task { [voice] in await voice.finishUtterance() }
            } else {
                // Released while the microphone was still opening (voice processing takes about a second).
                ShortcutTrace.log("hold ended as talk before the microphone opened; finishing once it does")
                finishWhenListening = true
            }
        }
    }

    /// The shortcut went down before the last words became text. The press opens nothing (`ShortcutHold`), and the pill
    /// says why: the first Parakeet load alone takes some 20 s.
    public func pressedWhileWaiting() {
        guard isWaitingForWords else { return }
        ShortcutTrace.log("hold pressed: still transcribing the words before")
        model.stillTranscribing(true)
    }

    /// A press of the shortcut while open. On a shown error it opens the typing field at once (decided on 21/12/2026:
    /// with the lid closed the pill says "Toque no atalho para digitar"), unless the session behind it stopped.
    public func shortcutPressed() {
        guard isOpen else { return }
        if failureTask != nil {
            if sessionStoppedBehindFailure { close() } else { typeAfterFailure() }
            return
        }
        logListeningEnd("shortcut")
        handle(.shortcutPressed)
    }

    /// The app stopped the session while the pill shows an error (it keeps the error on screen until it closes):
    /// nothing typed could be sent, so the shortcut closes the error instead of opening the typing field.
    public func sessionStopped() {
        guard isOpen else { return }
        sessionStoppedBehindFailure = true
    }

    /// From a shown error to the typing field, as a tap does while held (`endHold(.tap)`). The microphone stays
    /// closed; the error leaves the pill and does not close it later.
    private func typeAfterFailure() {
        failureTask?.cancel()
        failureTask = nil
        holding = false
        holdReleased = false
        finishWhenListening = false
        ShortcutTrace.log("shortcut on a shown error: typing")
        model.update(phase: model.phase, mode: model.mode, announcement: nil, audioLevel: 0)
        execute(startTypingSession())
        focusForTyping()
    }

    /// The session of a pill that became the typing field, whichever way it did.
    private func startTypingSession() -> [InvocationEffect] {
        var typing = InvocationSession(configuration: .init(
            mode: .textOnly, idleTimeout: idleTimeout, typingTimeout: typingTimeout))
        let effects = typing.start()
        _ = typing.handle(.keyboardFocusChanged(hasKeyboardFocus()))
        session = typing
        return effects
    }

    /// The pill's window got the keyboard or lost it: the empty typing field waits longer while it has it.
    public func keyboardMoved() {
        guard isOpen, failureTask == nil, var invocation = session else { return }
        _ = invocation.handle(.keyboardFocusChanged(hasKeyboardFocus()))
        session = invocation
        if invocation.state == .text { rescheduleTimer() }
    }

    public func prepareVoice() async {
        if let concrete = coordinator as? InvocationCoordinatorAdapter {
            await concrete.session.start(monitorVoice: false)
        }
    }

    public func keyPressed() {
        handle(.keyPressed)
    }

    public func cancel() {
        if failureTask != nil { close(); return }
        logListeningEnd("cancelled")
        handle(.escapePressed)
    }

    /// Handles the Escape key: dismisses an open `@` app list without closing the panel;
    /// otherwise closes the panel as usual.
    public func escapePressed() {
        if failureTask != nil { close(); return }
        if model.handleEscape() {
            handle(.keyPressed)
            return
        }
        logListeningEnd("escape")
        handle(.escapePressed)
    }

    public func shutdown() async {
        guard isOpen else { return }
        close()
        microphoneTask?.cancel()
        await voice.stopListening()
        liveSpeechQueueTask?.cancel()
        await liveSpeechQueueTask?.value
        await submissionTask?.value
    }

    /// What stopped the request when the panel closed during it: the shortcut pressed again closes it as
    /// `interrupted`; Escape and the close button stay Escape, as before (Field report, 21/12/2026: a tap on the
    /// shortcut was logged as `source=escapeKey`).
    /// Where the time between the Enter and the turn goes, before the coordinator's own `turn mark=thinking`:
    /// the submission task's start (the main thread) and the screen given back (`releaseFocus`, at most 600 ms).
    /// Field test 1.6, 21/12/2026: 3.0 s from the Enter to "thinking" once, 11 to 49 ms in 32 other sends.
    nonisolated static func submitTimingLine(
        entered: ContinuousClock.Instant, started: ContinuousClock.Instant, released: ContinuousClock.Instant,
        front: String?
    ) -> String {
        func milliseconds(_ from: ContinuousClock.Instant, _ to: ContinuousClock.Instant) -> Int64 {
            let parts = from.duration(to: to).components
            return parts.seconds * 1000 + parts.attoseconds / 1_000_000_000_000_000
        }
        return "submit: screen given back after=\(milliseconds(entered, released)) ms "
            + "(task start \(milliseconds(entered, started)) ms, release \(milliseconds(started, released)) ms) "
            + "front=\(front ?? "?")"
    }

    nonisolated static func interruptSource(closing state: InvocationState?) -> InterruptSource {
        if case .closed(.interrupted) = state { return .shortcut }
        return .escapeKey
    }

    private func textChanged(_ text: String) {
        handle(.textChanged(text))
    }

    private func handle(_ event: InvocationEvent) {
        guard failureTask == nil, var invocation = session else { return }
        let effects = invocation.handle(event)
        session = invocation
        execute(effects)
    }

    private func execute(_ effects: [InvocationEffect], synchronizeState: Bool = true) {
        for effect in effects {
            switch effect {
            case .openMicrophone:
                startMicrophone()
            case .closeMicrophone:
                stopMicrophone(afterARequestByName: effects.contains(.submitVoice) && finalVoiceTranscript?.origin == .wakePhrase)
            case .discardAudio:
                giveUpSpeech()
                finalVoiceTranscript = nil
            case let .submitText(text):
                submit(
                    makeTranscript(
                        text,
                        providerID: "keyboard",
                        mentionedApplications: model.mentionedApplications
                    ),
                    kind: .text
                )
            case .submitVoice:
                if liveSpeechFinalHandled {
                    if model.phase == .listening || model.phase == .submitting, liveSpeechHadEarlyAction { finishLiveSpeech() }
                } else if let finalVoiceTranscript {
                    submit(finalVoiceTranscript, kind: .voice)
                } else {
                    // The recognizer closed the utterance without text: say so instead of vanishing.
                    ShortcutTrace.log("voice endpoint without a final transcript")
                    fail(Self.notUnderstood)
                }
            case .cancelSubmission:
                submissionTask?.cancel()
                let source = Self.interruptSource(closing: session?.state)
                Task { [coordinator] in await coordinator.interrupt(source: source) }
            case let .announce(text):
                model.update(phase: model.phase, mode: model.mode, announcement: text, audioLevel: 0)
                announce(text)
            case .closePanel:
                close()
            }
        }
        if synchronizeState { synchronize() }
    }

    private func startMicrophone() {
        heardAudio = false
        microphoneListening = false
        let began = ContinuousClock.now
        let manualEndpointing = holding
        ShortcutTrace.log("microphone starting")
        microphoneOpening += 1
        let opening = microphoneOpening
        // `startListening` runs the audio engine setup on a background queue and cannot be cancelled.
        // If it never returns, the pill says so instead of waiting in "Pronto" with no microphone.
        microphoneWatchdog?.cancel()
        let watchdog = Task { [weak self, microphoneLimit, watchdogSleep] in
            do { try await watchdogSleep(microphoneLimit) } catch { return }
            guard !Task.isCancelled else { return }
            ShortcutTrace.log("microphone start did not return within \(microphoneLimit)", level: .error)
            self?.failWithoutMicrophone(appText("O microfone não respondeu. Tente de novo.", "The microphone didn't respond. Try again."))
        }
        microphoneWatchdog = watchdog
        microphoneTask = Task { [weak self, voice, audioLimit, watchdogSleep, microphoneCircumstances] in
            defer { watchdog.cancel() }
            await voice.setManualEndpointing(manualEndpointing)
            do {
                try await voice.startListening(
                    locale: SpeechLanguage.currentLocale(),
                    format: AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16))
            } catch is CancellationError {
                return
            } catch where Task.isCancelled {
                // Stopped while opening (a tap on the shortcut): not a failure to show.
                return
            } catch {
                ShortcutTrace.log("microphone start failed: \(ShortcutTrace.describe(error))", level: .error)
                // Only here, after the failure: whether the Mac can say why, off the main thread.
                let circumstances = await Task.detached { microphoneCircumstances() }.value
                ShortcutTrace.log(circumstances.logLine, level: .warning)
                // A tap during the reading turned the pill into the typing field: leave it.
                guard !Task.isCancelled else { return }
                self?.failWithoutMicrophone(circumstances.message())
                return
            }
            guard let self, !Task.isCancelled, isOpen, failureTask == nil else {
                // Given up while it opened. With another opening after it, the microphone is that one's.
                if self?.microphoneOpening ?? opening == opening { await voice.stopListening() }
                return
            }
            let elapsed = ContinuousClock.now - began
            let listens = await voice.isListeningNow
            // Given up during the question (a tap): it was told to stop, which is no failure.
            guard !Task.isCancelled else { return }
            guard listens else {
                ShortcutTrace.log("microphone start returned without listening", level: .error)
                failWithoutMicrophone(appText("O microfone não abriu. Tente de novo.", "The microphone didn't open. Try again."))
                return
            }
            ShortcutTrace.log("microphone started in \(elapsed)")
            microphoneListening = true
            if finishWhenListening {
                finishWhenListening = false
                ShortcutTrace.log("finishing the speech released while the microphone opened")
                await voice.finishUtterance()
                return
            }
            audioWatchdog?.cancel()
            audioWatchdog = Task { [weak self] in
                do { try await watchdogSleep(audioLimit) } catch { return }
                guard let self, isOpen, !heardAudio, !holdReleased, microphoneTask != nil else { return }
                ShortcutTrace.log("no audio level within \(audioLimit) of the microphone opening", level: .error)
                failWithoutMicrophone(appText("O microfone não está mandando som. Confira a entrada de áudio.", "No sound is coming from the microphone. Check the audio input."))
            }
        }
    }

    private func stopMicrophone(afterARequestByName: Bool = false) {
        microphoneTask?.cancel()
        microphoneTask = nil
        microphoneWatchdog?.cancel()
        microphoneWatchdog = nil
        microphoneListening = false
        finishWhenListening = false
        audioWatchdog?.cancel()
        audioWatchdog = nil
        voiceTask?.cancel()
        levelTask?.cancel()
        errorTask?.cancel()
        voiceTask = nil
        levelTask = nil
        errorTask = nil
        model.update(phase: model.phase, mode: model.mode, announcement: model.announcement, audioLevel: 0)
        Task { [voice] in
            if afterARequestByName { await voice.stopListeningAfterTheRequest() } else { await voice.stopListening() }
        }
    }

    private func subscribeToVoice() {
        voiceTask = Task { [weak self, voice] in
            for await event in voice.events {
                guard !Task.isCancelled else { break }
                // A "sim" for the running turn cannot wait behind that very turn in the queue.
                if case let .transcript(transcript) = event, transcript.isFinal, self?.conversing == true,
                   self?.liveSpeechTurnRunning == true,
                   let adapter = self?.coordinator as? InvocationCoordinatorAdapter,
                   let question = await adapter.session.pendingQuestion {
                    let answer = await self?.markedAsAnswer(transcript) ?? transcript
                    guard !Task.isCancelled else { break }
                    await adapter.session.handleAnswer(answer, to: question)
                    continue
                }
                if self?.setsAside(event) == true { continue }
                // Nothing else of this microphone is read meanwhile, so no utterance passes the one before it.
                let event = await self?.measured(event) ?? event
                guard !Task.isCancelled else { break }
                self?.handleVoiceEvent(event)
                self?.closeIfTheWindowEnded()
                if let concrete = self?.coordinator as? InvocationCoordinatorAdapter {
                    if case let .transcript(transcript) = event, transcript.isFinal {
                        await concrete.session.endUtterance()
                        continue
                    }
                    await concrete.session.handleVoiceEvent(event)
                }
            }
        }
        levelTask = Task { [weak self, voice] in
            for await level in voice.level {
                guard !Task.isCancelled else { break }
                if let self, !heardAudio {
                    heardAudio = true
                    ShortcutTrace.log("first audio level received")
                }
                guard let self, case .listening = model.phase else { continue }
                model.update(phase: model.phase, mode: model.mode,
                             announcement: model.announcement,
                             audioLevel: min(max(Double(level), 0), 1))
            }
        }
        errorTask = Task { [weak self, voice] in
            for await error in voice.errors {
                guard !Task.isCancelled else { break }
                ShortcutTrace.log("listening error: \(ShortcutTrace.describe(error))", level: .error)
                guard self?.isTyping != true else { continue }
                self?.fail(appText("A escuta foi interrompida por um erro.", "An error interrupted listening."))
            }
        }
    }

    /// Called by name, the first to speak was this Mac: its sentence and the end of it are nobody's, and the pill goes on
    /// listening for what was left of its time.
    private func setsAside(_ event: VoiceEvent) -> Bool {
        switch event {
        case let .transcript(transcript) where transcript.isFinal && transcript.measured == .loudspeaker && !conversing && !holding:
            hasSetAside = true
            model.forgetHeard()
            handle(.speechSetAside)
            return true
        case .endpointReached where hasSetAside:
            hasSetAside = false
            return true
        case .userSpeechStarted, .transcript:
            // Another sentence before the end of that one: the pill hears again.
            if hasSetAside { handle(.userSpeechStarted) }
            hasSetAside = false
            return false
        default: return false
        }
    }

    private func handleVoiceEvent(_ event: VoiceEvent) {
        guard isOpen else { return }
        switch event {
        case let .transcript(heard):
            if heard.isFinal { awaitsWords = false }
            let transcript = conversing ? markedAsConversation(heard) : heard
            // An empty final (released without speaking) is no request: "Não entendi" instead of an empty turn.
            if transcript.isFinal, !transcript.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                finalVoiceTranscript = transcript
            }
            // Only with `Versailles.debug.logTranscripts` on: the final words of the utterance, in the local log.
            if transcript.isFinal { transcripts.record(.final, transcript.text) }
            if transcript.isFinal, isInAnotherLanguage(transcript) {
                setAsideOtherLanguage(transcript)
                return
            }
            if transcript.isFinal, holdReleased, finalVoiceTranscript != nil { model.talkedWithTheShortcut() }
            handleLiveTranscript(transcript)
        case .userSpeechStarted:
            handle(.userSpeechStarted)
            if conversing {
                // A noise with no words after it is no utterance: what played then says nothing about the next one.
                if !utteranceHasWords { utteranceHeardSound = false }
                noticeSound()
            }
            // With the keyboard, the pill waits for words: a noise must not take the keys away from a typist.
            if !pillHasKeyboard { readScreenForSpeech() }
        case .endpointReached:
            awaitsWords = false
            // Held to talk, only the release ends the speech; in a conversation each final ends its own.
            guard !holding, !conversing else { return }
            if liveSpeechHadEarlyAction, liveSpeechQueueTask != nil {
                // The final arrived, but earlier queued turns still own the session. Finish after them.
                liveSpeechEndpointPending = true
                return
            }
            if liveSpeechHadEarlyAction || liveSpeechFinalHandled || liveSpeechQueueTask != nil { return }
            logListeningEnd("endpoint")
            handle(.endpointReached)
        case .bargeInDetected, .speechStarted, .speechFinished:
            break
        }
    }

    private func handleLiveTranscript(_ transcript: Transcript) {
        model.hear(transcript.text)
        // The next request is being said: its words take the place of the last answer.
        if answerHasThePlace { sessionPillYields(); answerLeft() }
        if conversing {
            beginUtteranceIfNeeded()
            if !transcript.isFinal, pillHasKeyboard || frontmostApplication() != screenReadApp { readScreenForSpeech() }
            if transcript.isFinal {
                handleConversationFinal(transcript)
                return
            }
        }
        guard holding || conversing || transcript.isFinal, liveSpeech != nil else { return }
        // Sizes and kinds only: never what the person said.
        if !transcript.isFinal { ShortcutTrace.log("live: partial chars=\(transcript.text.count) stable=false", level: .debug) }
        let requests = liveSpeech?.ingest(transcript) ?? []
        if transcript.isFinal { logFinal(requests, finalCharacters: transcript.text.count) }
        enqueueLiveRequests(conversing ? localClausesOnly(requests) : requests)
        if !transcript.isFinal, holding || conversing {
            let paused = transcript.endsSegment
            if paused {
                // The recognizer heard the person pause: these words are stable now, before any draft is paid for them.
                ShortcutTrace.log("live: partial chars=\(transcript.text.count) stable=true pause=true")
                enqueuePolled()
            }
            // The planner can start on these words while the key is still held; nothing runs before release. What a
            // loudspeaker may have said goes to no model, nor do words in a language the person does not use.
            if transcript.conversation == .playing {
                stopSpeculationFeed()
            } else if !HeardLanguage.isForeign(transcript.text) {
                feedSpeculation(transcript)
            }
            liveSpeechStabilityTask?.cancel()
            let characters = transcript.text.count
            liveSpeechStabilityTask = Task { [weak self, speechTime] in
                try? await speechTime.sleep(LiveSpeechSegmenter.stabilityDelay)
                guard !Task.isCancelled, let self, holding || conversing else { return }
                if !paused {
                    ShortcutTrace.log("live: partial chars=\(characters) stable=true")
                    enqueuePolled()
                }
                // Still nothing new: a pause. A creation said last ("crie uma nova nota") may run now.
                try? await speechTime.sleep(LiveSpeechSegmenter.pauseDelay - LiveSpeechSegmenter.stabilityDelay)
                guard !Task.isCancelled, holding || conversing else { return }
                enqueuePolled()
            }
        }
    }

    private func enqueuePolled() {
        let requests = liveSpeech?.poll() ?? []
        enqueueLiveRequests(conversing ? localClausesOnly(requests) : requests)
    }

    // MARK: Words in a language the person does not use

    /// The recognizer wrote another language, and nothing of it is a command here or already ran on its partial.
    private func isInAnotherLanguage(_ transcript: Transcript) -> Bool {
        guard (liveSpeech?.actedCount ?? 0) == 0, HeardLanguage.isForeign(transcript.text) else { return false }
        let local = liveSpeechGrammar?.fastPath.evaluate(
            transcript: transcript, sessionOpen: true, snapshot: nil, lastActionLine: liveSpeechGrammar?.recentLine?())
        return local?.route != .local
    }

    /// Nobody said these words: they reach no model, and the pill says it did not understand. A conversation goes on; any
    /// other opening ends as one with no words does (`submitVoice` without a final).
    private func setAsideOtherLanguage(_ transcript: Transcript) {
        ShortcutTrace.log("speech in another language, set aside chars=\(transcript.text.count)")
        transcripts.record(.discarded, transcript.text)
        finalVoiceTranscript = nil
        guard conversing else { return }
        model.forgetHeard()
        // What a loudspeaker says in its own language is not for the pill to answer.
        if transcript.conversation != .playing { showForAMoment(Self.notUnderstood) }
        startNextUtterance()
    }

    nonisolated static let notUnderstood = appText("Não entendi o pedido. Tente de novo.", "I didn't understand the request. Try again.")

    // MARK: Open conversation

    /// Only the pill's line of text changes, and it changes back: no request, no turn, and the window goes on running out.
    private func showSoundHint(for words: String) {
        // With a request running, the line says what is being done.
        guard !gaveSoundHint, canShowForAMoment, let hint = conversation?.hintOverSound(words) else { return }
        gaveSoundHint = true
        showForAMoment(hint)
    }

    private var canShowForAMoment: Bool {
        (model.phase == .listening || model.phase == .ready) && liveSpeechQueueTask == nil
    }

    private func showForAMoment(_ hint: String) {
        guard canShowForAMoment, model.announcement != hint else { return }
        soundHint?.cancel()
        var before = model.announcement
        if let passingLine, passingLine.shown == before { before = passingLine.before }
        passingLine = (hint, before)
        model.update(phase: model.phase, mode: model.mode, announcement: hint, audioLevel: model.audioLevel)
        soundHint = Task { [weak self, watchdogSleep] in
            try? await watchdogSleep(Self.soundHintDuration)
            guard !Task.isCancelled, let self else { return }
            passingLine = nil
            guard isOpen, model.announcement == hint else { return }
            model.update(phase: model.phase, mode: model.mode, announcement: before, audioLevel: model.audioLevel)
        }
    }

    /// Whether what another recognizer wrote of the utterance that just ended may stand for the chosen one's words. Not when
    /// part of it already ran, nor over a question, nor, with the microphone open, over sound: who spoke is then told by
    /// comparing with what the chosen recognizer makes of the sound, and other words pass for somebody's.
    func takesAnotherHearing() async -> Bool {
        // In a conversation that mark is of the sentence before: whether part of this one ran is told by its own count.
        guard isOpen, failureTask == nil, pendingQuestion == nil, conversing || !liveSpeechHadEarlyAction,
              (liveSpeech?.actedCount ?? 0) == 0 || utteranceEnded,
              liveSpeechQueueTask == nil, liveSpeechStopTask == nil else { return false }
        if conversing, utteranceHeardSound || conversation?.soundPlaying() != false { return false }
        return await !coordinator.isAsking
    }

    private func noticeSound() {
        if !utteranceHeardSound { utteranceHeardSound = conversation?.soundPlaying() != false }
    }

    /// No key was held for these words: the microphone was open, and the gate is told what else could be heard.
    private func markedAsConversation(_ heard: Transcript) -> Transcript {
        noticeSound()
        if !heard.text.isEmpty { utteranceHasWords = true }
        var transcript = heard
        transcript.origin = .openMicrophone
        transcript.conversation = utteranceHeardSound ? .playing : .silence
        return transcript
    }

    /// The answer to the question on the screen, or what sounds like a stop, says what it was heard over and what the microphone measured, as a request
    /// does, and whether it had the name.
    func markedAsAnswer(_ heard: Transcript) async -> Transcript {
        var answer = markedAsConversation(heard)
        utteranceHeardSound = false
        utteranceHasWords = false
        if let words = conversation?.saidByName(heard.text) {
            answer.text = words
            answer.origin = .wakePhrase
        }
        // Not the rest: whoever is in the room, talk over sound takes no question's place.
        if answer.conversation == .playing, !StopPhrases.stopsTheAssistant(answer.text), ConfirmationMatcher.isAnswer(answer.text)
            || StopPhrases.isStop(normalized: TextNormalizer.normalize(answer.text), config: .default, isAtWork: true) {
            answer.measured = await conversation?.measure(heard)
        }
        return answer
    }

    /// A final of a conversation said over sound, with what the microphone says of its words. Stopping waits for nothing.
    private func measured(_ event: VoiceEvent) async -> VoiceEvent {
        guard case let .transcript(heard) = event, heard.isFinal, conversing, isOpen, let conversation,
              !StopPhrases.stopsTheAssistant(heard.text), !Self.endsTheConversation(heard.text) else { return event }
        var transcript = markedAsConversation(heard)
        guard transcript.conversation == .playing else { return event }
        // "Espera que eu vou te mostrar" asks for nothing in silence, and reads as a stop over sound.
        guard conversation.isRequest(heard.text, false) || conversation.isRequest(heard.text, true)
            || conversation.passesWhenNobodyCanTell(heard.text) else {
            transcript.measured = conversation.measureBySound(transcript)
            return .transcript(transcript)
        }
        isMeasuring = true
        transcript.measured = await conversation.measure(transcript)
        isMeasuring = false
        return .transcript(transcript)
    }

    /// The window ended while the last words were being measured, and they asked for nothing.
    private func closeIfTheWindowEnded() {
        guard windowEndedMeanwhile else { return }
        windowEndedMeanwhile = false
        guard conversing, isOpen, liveSpeechQueueTask == nil else { return }
        logListeningEnd("timeout")
        close()
    }

    private static func endsTheConversation(_ text: String) -> Bool {
        endOfConversationPhrases.contains(TextNormalizer.words(TextNormalizer.normalize(text)).joined(separator: " "))
    }

    /// Whether a request cut from an utterance said over sound may run by itself.
    private func passesOverSound(_ request: LiveSpeechRequest) -> Bool {
        switch request.kind {
        case let .immediate(transcript), let .clauseTurn(transcript), let .finalTurn(transcript):
            transcript.conversation != .playing || transcript.measured != .loudspeaker && isRequestOverSound(transcript)
        // A longer one waits for the final: "para" may go on with "quem não me conhece".
        case let .stop(transcript):
            transcript.conversation != .playing || StopPhrases.stopsTheAssistant(transcript.text)
                || transcript.isFinal && isRequestOverSound(transcript)
        case .deferred, .finalHandled, .corrected: true
        }
    }

    /// By what the microphone said of the words: as in silence, never, or only what does no harm.
    private func isRequestOverSound(_ transcript: Transcript) -> Bool {
        guard let conversation else { return false }
        switch transcript.measured {
        case .room, .silence: return conversation.isRequest(transcript.text, false)
        case .loudspeaker: return false
        case .partly: return conversation.isRequest(transcript.text, true)
        case nil: return conversation.isRequest(transcript.text, true) || conversation.passesWhenNobodyCanTell(transcript.text)
        }
    }

    /// Nothing but local commands acts before the final in a conversation: talk must not become a turn halfway. Over sound
    /// only "pare" does: who spoke is told by the whole sentence.
    private func localClausesOnly(_ requests: [LiveSpeechRequest]) -> [LiveSpeechRequest] {
        var local: [LiveSpeechRequest] = []
        for request in requests {
            switch request.kind {
            case let .immediate(transcript) where transcript.conversation == .playing:
                _ = liveSpeech?.revoke(request)
                return local
            case .clauseTurn, .deferred:
                // Taken back, and with it everything after: the final turn carries these words.
                _ = liveSpeech?.revoke(request)
                return local
            default:
                guard passesOverSound(request) else {
                    _ = liveSpeech?.revoke(request)
                    return local
                }
                local.append(request)
            }
        }
        return local
    }

    nonisolated static let endOfConversationPhrases: Set<String> = [
        "pare de ouvir", "para de ouvir", "parar de ouvir", "pode parar de ouvir", "stop listening",
    ]

    private func handleConversationFinal(_ heard: Transcript) {
        var transcript = heard
        let normalized = TextNormalizer.normalize(transcript.text)
        let words = TextNormalizer.words(normalized).joined(separator: " ")
        guard !words.isEmpty else { return }
        if Self.endOfConversationPhrases.contains(words) {
            logListeningEnd("asked")
            close()
            return
        }
        // "para": stops what runs; with nothing running it does nothing, and the pill goes on listening.
        if StopPhrases.isBareAssistantStop(normalized: normalized, config: .default) {
            if liveSpeechTurnRunning || !liveSpeechQueue.isEmpty { stopLiveSpeech() }
            Task { [coordinator] in await coordinator.dropWhichOne() }
            startNextUtterance()
            return
        }
        // In silence, the first words are what the person opened the pill for; later ones pass the rule of the open
        // window. Over sound, so do the first ones.
        let acted = (liveSpeech?.actedCount ?? 0) > 0
        // An output left open that plays nothing, as a paused video's, is silence.
        if transcript.measured == .silence { transcript.conversation = .silence }
        let overSound = transcript.conversation == .playing
        // Somebody in the room said them: they are judged as in silence, here and by the safety gate.
        let isVoiceInTheRoom = overSound && transcript.measured == .room
        let isRequest = overSound ? isRequestOverSound(transcript) : conversation?.isRequest(transcript.text, false) != false
        if isVoiceInTheRoom, isRequest { transcript.isJudgedRequest = true }
        if !acted, conversationHadRequest || overSound, !isRequest {
            ShortcutTrace.log("conversation: not a request, ignored chars=\(transcript.text.count) sound=\(overSound)")
            transcripts.record(.discarded, transcript.text)
            model.forgetHeard()
            if overSound, !isVoiceInTheRoom, transcript.measured != .loudspeaker { showSoundHint(for: transcript.text) }
            startNextUtterance()
            return
        }
        conversationHadRequest = true
        var requests = liveSpeech?.ingest(transcript) ?? []
        // Part of it already ran on its partial: over sound, the rest is judged by itself.
        if acted, overSound, !isRequest { requests = requests.filter(passesOverSound) }
        logFinal(requests, finalCharacters: transcript.text.count)
        // Before the queue runs: what is said during this request is already the next one.
        startNextUtterance()
        enqueueLiveRequests(requests)
    }

    /// Replaced only when the next words come: until then a request still running may hand its clauses back.
    private func beginUtteranceIfNeeded() {
        guard utteranceEnded, let grammar = liveSpeechGrammar else { return }
        utteranceEnded = false
        liveSpeech = LiveSpeechCoordinator(fastPath: grammar.fastPath, applicationNames: grammar.names,
                                           recentLine: grammar.recentLine, now: speechTime.now)
    }

    private func startNextUtterance() {
        utteranceEnded = true
        utteranceHeardSound = false
        utteranceHasWords = false
        stopSpeculationFeed()
        liveSpeechStabilityTask?.cancel()
        liveSpeechStabilityTask = nil
        liveSpeechHadEarlyAction = false
        liveSpeechNeedsFinalTurn = false
        finalVoiceTranscript = nil
    }

    /// The queue is empty: the pill is back, the next request reads the screen anew, the window starts over, and a
    /// microphone the request closed (a continuous scroll) opens again.
    private func conversationRequestEnded() async {
        let ignored = liveSpeechIgnoredClause
        let told = conversationTold
        conversationTold = nil
        liveSpeechIgnoredClause = false
        liveSpeechFinalHandled = false
        liveSpeechEndpointPending = false
        // A partial may have created a note the rest of the same utterance writes into.
        if utteranceEnded { liveSpeechCreatedItem = nil }
        giveUpSpeech()
        beginSpeech(handsOverPartials: true)
        armConversationWindow()
        model.forgetHeard()
        // An answer keeps the place until it was read; the pill comes back after it (`answerLeft`).
        if !answerHasThePlace {
            sessionPillYields()
            presentForVoice?()
        }
        model.update(phase: model.phase, mode: model.mode,
                     announcement: ignored ? Self.ignoredClauseDetail : told ?? HeldAnswer.speakNow, audioLevel: model.audioLevel)
        if let words = setAsideOverSound {
            setAsideOverSound = nil
            showSoundHint(for: words)
        }
        let listens = await voice.isListeningNow
        if !listens, conversing, isOpen, !answering, failureTask == nil { startMicrophone() }
    }

    // MARK: The answer to a question, with the shortcut held

    /// The answer takes the microphone. Nothing of the request stops.
    public func answerBegan() {
        answering = true
        audioWatchdog?.cancel()
        audioWatchdog = nil
    }

    /// The answer's microphone is closed. A conversation listens again.
    public func answerEnded() {
        answering = false
        guard isOpen, conversing, failureTask == nil else { return }
        Task { [weak self, voice] in
            let listens = await voice.isListeningNow
            guard let self, !listens, isOpen, conversing, !answering, failureTask == nil else { return }
            startMicrophone()
        }
    }

    /// Words said over the question that do not answer it: a request in the place of the one that asked. False when this
    /// panel is over and somebody else has to run them.
    public func takeOver(with transcript: Transcript) -> Bool {
        guard isOpen, failureTask == nil else { return false }
        ShortcutTrace.log("answer: not an answer, running it as a request")
        if conversing {
            Task { [coordinator] in await coordinator.runTurn(transcript: transcript) }
            return true
        }
        submissionTask?.cancel()
        resetLiveSpeech()
        submissionTask = Task { [weak self, coordinator] in
            await coordinator.runTurn(transcript: transcript)
            guard !Task.isCancelled else { return }
            self?.close()
        }
        return true
    }

    /// The same timer as the idle timeout, with the open window's time.
    private func armConversationWindow() {
        idleTimer?.cancel()
        windowEndedMeanwhile = false
        guard let window = conversation?.window else { return }
        idleTimer = Task { [weak self, watchdogSleep] in
            do { try await watchdogSleep(window) } catch { return }
            // A request still running restarts the window when it ends.
            guard !Task.isCancelled, let self, conversing, isOpen, liveSpeechQueueTask == nil else { return }
            guard !isMeasuring else {
                windowEndedMeanwhile = true
                return
            }
            logListeningEnd("timeout")
            close()
        }
    }

    private func logFinal(_ requests: [LiveSpeechRequest], finalCharacters: Int) {
        for request in requests {
            switch request.kind {
            case let .finalTurn(transcript):
                ShortcutTrace.log("live: final dedup skipped=\(request.skippedClauses) remaining-chars=\(transcript.text.count)")
            case .finalHandled:
                ShortcutTrace.log("live: final dedup skipped=\(request.skippedClauses) remaining-chars=0")
            case .corrected:
                ShortcutTrace.log("live: final corrected an executed clause skipped=0 final-chars=\(finalCharacters)", level: .warning)
            case .immediate, .clauseTurn, .deferred, .stop:
                break
            }
        }
    }

    /// A new note/window/tab goes only to the app this request opened. Waits for it to come to the front.
    private func applicationIsInFront(for request: LiveSpeechRequest) async -> Bool {
        guard request.requiresFrontmostApplication else { return true }
        guard let bundleID = request.application?.bundleID else { return false }
        let deadline = ContinuousClock.now.advanced(by: frontmostLimit)
        while frontmostApplication() != bundleID {
            guard ContinuousClock.now < deadline, !Task.isCancelled else { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return true
    }

    private func enqueueLiveRequests(_ requests: [LiveSpeechRequest]) {
        guard !requests.isEmpty else { return }
        var incoming: [LiveSpeechRequest] = []
        for request in requests {
            switch request.kind {
            case .immediate, .clauseTurn, .deferred: ShortcutTrace.log("live: clause ready kind=\(request.clause.rawValue)")
            case .stop: ShortcutTrace.log("live: clause ready kind=stop")
            default: break
            }
            switch request.kind {
            case .stop:
                // Never queued: behind the turn running it would arrive when there is nothing left to stop.
                incoming.removeAll(where: Self.isEarlyClause)
                stopLiveSpeech()
            case .corrected:
                // The final rewrote a clause already run: nothing said after it may run before the person hears so.
                let dropped = liveSpeechQueue.count(where: Self.isPendingClause) + incoming.count(where: Self.isPendingClause)
                liveSpeechQueue.removeAll(where: Self.isPendingClause)
                incoming.removeAll(where: Self.isPendingClause)
                if dropped > 0 { ShortcutTrace.log("live: correction dropped queued=\(dropped)") }
                incoming.append(request)
            default:
                incoming.append(request)
            }
        }
        guard !incoming.isEmpty else { return }
        liveSpeechQueue.append(contentsOf: incoming)
        guard liveSpeechQueueTask == nil else { return }
        liveSpeechQueueTask = Task { [weak self] in
            guard let self else { return }
            while !liveSpeechQueue.isEmpty, !Task.isCancelled {
                if let stop = liveSpeechStopTask {
                    // A stop on its way reaches the session before the next clause does.
                    await stop.value
                    if liveSpeechStopTask == stop { liveSpeechStopTask = nil }
                    continue
                }
                let request = liveSpeechQueue.removeFirst()
                switch request.kind {
                case .finalHandled:
                    liveSpeechFinalHandled = true
                    if isOpen, !conversing { finishLiveSpeech() }
                case let .immediate(transcript), let .clauseTurn(transcript), let .finalTurn(transcript):
                    if let ignored = liveSpeechIgnoredRequest, request.dependsOnThePreviousClause,
                       let replacement = revokeIgnoredClause(ignored) {
                        // "Abro as notas…" was set aside and now comes "cria uma nova nota": alone it would run in
                        // the browser in front (field test of 21/12/2026, 15h25). The final turn reads both, whole.
                        ShortcutTrace.log("live: clause set aside; left for the final turn kind=\(request.clause.rawValue)")
                        liveSpeechIgnoredRequest = nil
                        liveSpeechIgnoredClause = false
                        liveSpeechQueue.append(contentsOf: replacement)
                        liveSpeechNeedsFinalTurn = true
                        continue
                    }
                    if case .finalTurn = request.kind { liveSpeechFinalHandled = true }
                    // A clause said while held runs now, as a turn of its own: a local one at once, any other one
                    // routed by the session with its safety gate. One at a time, each on the screen the previous
                    // one left (the session reads it again at the start of every turn).
                    let early: Bool = switch request.kind {
                    case .immediate, .clauseTurn: true
                    default: false
                    }
                    model.update(phase: model.phase, mode: model.mode, announcement: request.detail, audioLevel: model.audioLevel)
                    if liveSpeechHadEarlyAction { liveSpeechNeedsFinalTurn = true }
                    // Held, the pill only shows: it never took the keyboard, so it stays, listening, while the early
                    // clause runs (field feedback, 20/12/2026: it vanished at every action). The final turn, after the
                    // release, gives the screen back as before.
                    let keepsThePill = early && (holding || (conversing && !pillHasKeyboard))
                    conversationPillShowsTurn = keepsThePill && conversing
                    if !keepsThePill {
                        await releaseFocus()
                        pillHasKeyboard = false
                    }
                    guard !Task.isCancelled else { break }
                    if case .immediate = request.kind {
                        guard await applicationIsInFront(for: request) else {
                            // The app never came to the front: this and every early clause after it wait for
                            // the release, in order, with the normal turn.
                            ShortcutTrace.log("live: not dispatched action=\(request.clause.rawValue) reason=app-not-in-front", level: .warning)
                            let replacement = liveSpeech?.revoke(request)
                            // Every clause after it goes to the final turn now, the turns for the session too.
                            liveSpeechQueue.removeAll(where: Self.isEarlyClause)
                            if let replacement {
                                // The release came while waiting: the final was cut as if this clause had run.
                                liveSpeechQueue.removeAll {
                                    switch $0.kind {
                                    case .finalTurn, .finalHandled, .corrected: true
                                    case .immediate, .clauseTurn, .deferred, .stop: false
                                    }
                                }
                                logFinal(replacement, finalCharacters: finalVoiceTranscript?.text.count ?? 0)
                                liveSpeechQueue.append(contentsOf: replacement)
                            }
                            liveSpeechNeedsFinalTurn = true
                            continue
                        }
                        guard !Task.isCancelled else { break }
                        ShortcutTrace.log("live: dispatched action=\(request.clause.rawValue) app=\(request.application?.displayName ?? "-")")
                    } else if case .clauseTurn = request.kind {
                        ShortcutTrace.log("live: dispatched turn kind=\(request.clause.rawValue)")
                    }
                    if early { transcripts.record(.clause, transcript.text) }
                    let began = ContinuousClock.now
                    liveSpeechActionFailed = false
                    var ignored = false
                    let maybeTheVideos = conversing && transcript.conversation == .playing && transcript.measured == nil
                    liveSpeechTurnRunning = true
                    if case .finalTurn = request.kind, let created = liveSpeechCreatedItem {
                        // The session may write straight into the note this utterance created (the direct-writing
                        // direct writing), once it checks the app is still in front with an empty field.
                        ShortcutTrace.log("live: final turn created-item app=\(created.name)")
                        await coordinator.runTurn(transcript: transcript, createdItemApplication: created)
                    } else if case .clauseTurn = request.kind {
                        ignored = await coordinator.runClauseTurn(transcript: transcript) == .ignored
                        if ignored, maybeTheVideos { (ignored, setAsideOverSound) = (false, transcript.text) }
                    } else if maybeTheVideos {
                        if await coordinator.runSubmittedTurn(transcript: transcript) == .ignored { setAsideOverSound = transcript.text }
                    } else {
                        await coordinator.runTurn(transcript: transcript)
                    }
                    liveSpeechTurnRunning = false
                    conversationPillShowsTurn = false
                    liveSpeechIgnoredRequest = ignored ? request : nil
                    if ignored {
                        // "take me to X" taken for conversation: nothing ran, and the end must not say it was done.
                        liveSpeechIgnoredClause = true
                        liveSpeechActionFailed = true
                        ShortcutTrace.log("live: clause ignored kind=\(request.clause.rawValue)", level: .warning)
                        if holding, isOpen, failureTask == nil {
                            model.update(phase: model.phase, mode: model.mode, announcement: Self.ignoredClauseDetail,
                                         audioLevel: model.audioLevel)
                        }
                    }
                    if early {
                        let parts = began.duration(to: .now).components
                        let milliseconds = parts.seconds * 1000 + parts.attoseconds / 1_000_000_000_000_000
                        ShortcutTrace.log("live: clause done kind=\(request.clause.rawValue) ms=\(milliseconds)")
                    }
                    if early, holding, isOpen, failureTask == nil, !liveSpeechActionFailed {
                        // What was done, as a short line in the listening pill. Never "Pronto": the person still talks.
                        model.update(phase: model.phase, mode: model.mode, announcement: Self.doneDetail(for: request),
                                     audioLevel: model.audioLevel)
                    }
                    if case .immediate = request.kind {
                        switch request.clause {
                        case .newNote, .newWindow, .newTab, .newItem:
                            liveSpeechCreatedItem = request.application.map {
                                AppRef(bundleID: $0.bundleID, name: $0.displayName, pid: 0)
                            }
                        case .open, .search, .scroll, .screen, .navigation, .other:
                            liveSpeechCreatedItem = nil
                        }
                    } else if case .clauseTurn = request.kind {
                        // The session did something else in front: the final no longer writes into a new item.
                        liveSpeechCreatedItem = nil
                    }
                    liveSpeechHadEarlyAction = true
                    if !liveSpeechQueue.isEmpty { liveSpeechNeedsFinalTurn = true }
                case let .deferred(text):
                    liveSpeechNeedsFinalTurn = true
                    model.update(phase: model.phase, mode: model.mode, announcement: request.detail, audioLevel: model.audioLevel)
                    ShortcutTrace.log("live: deferred until release kind=\(request.clause.rawValue) chars=\(text.count)")
                case .stop:
                    // Handled when it arrives (`stopLiveSpeech`), never queued.
                    break
                case .corrected:
                    liveSpeechFinalHandled = true
                    liveSpeechHadEarlyAction = false
                    liveSpeechCreatedItem = nil
                    liveSpeechNeedsFinalTurn = false
                    liveSpeechQueue.removeAll()
                    finalVoiceTranscript = nil
                    fail(request.detail)
                    ShortcutTrace.log("live speech final corrected an executed clause", level: .warning)
                }
            }
            liveSpeechQueueTask = nil
            if conversing, !Task.isCancelled, isOpen, failureTask == nil {
                await conversationRequestEnded()
                return
            }
            // Opened without the key held, there is no release to wait for: the final that ran ends the request.
            guard !Task.isCancelled, isOpen, !holding, holdReleased || liveSpeechFinalHandled else { return }
            if liveSpeechFinalHandled {
                if model.phase == .listening || model.phase == .submitting { finishLiveSpeech() }
                return
            }
            if liveSpeechEndpointPending {
                liveSpeechEndpointPending = false
                handle(.endpointReached)
            } else if liveSpeechNeedsFinalTurn, finalVoiceTranscript != nil {
                liveSpeechNeedsFinalTurn = false
                handle(.endpointReached)
            }
        }
    }

    /// A clause that runs before the final and has not started yet.
    nonisolated static func isEarlyClause(_ request: LiveSpeechRequest) -> Bool {
        switch request.kind {
        case .immediate, .clauseTurn: true
        case .deferred, .finalTurn, .finalHandled, .corrected, .stop: false
        }
    }

    /// A clause not started yet, early or held for the release.
    nonisolated static func isPendingClause(_ request: LiveSpeechRequest) -> Bool {
        if case .deferred = request.kind { return true }
        return isEarlyClause(request)
    }

    /// What the pill says when the session ignored a clause said while holding.
    nonisolated static let ignoredClauseDetail = appText("Não entendi um trecho; ele não foi feito", "I didn't understand one part, so I didn't do it")
    /// What the end of the request says when a clause was ignored: never "Pedido concluído".
    nonisolated static let ignoredClauseFinal = appText("Não entendi parte do pedido; essa parte não foi feita. Tente de novo.", "I didn't understand part of the request, so that part wasn't done. Try again.")

    /// "para" said while holding: the turn running stops now, from the voice, and the clauses said before the stop
    /// that did not start yet never do. The microphone stays open: the person still talks, and what comes after the
    /// stop is a new request that runs in order.
    private func stopLiveSpeech() {
        let dropped = liveSpeechQueue.count(where: Self.isEarlyClause)
        liveSpeechQueue.removeAll(where: Self.isEarlyClause)
        ShortcutTrace.log("live: stop said running=\(liveSpeechTurnRunning) dropped=\(dropped)")
        liveSpeechHadEarlyAction = true
        liveSpeechNeedsFinalTurn = true
        liveSpeechCreatedItem = nil
        liveSpeechIgnoredRequest = nil
        if holding, isOpen, failureTask == nil {
            model.update(phase: model.phase, mode: model.mode, announcement: appText("Parei", "Stopped", chinese: "已停止"), audioLevel: model.audioLevel)
        }
        let previous = liveSpeechStopTask
        let keepsMicrophone = holding || conversing
        liveSpeechStopTask = Task { [coordinator] in
            await previous?.value
            if keepsMicrophone {
                await coordinator.interruptKeepingMicrophone(source: .voice)
            } else {
                await coordinator.interrupt(source: .voice)
            }
        }
    }

    /// The live speech is being thrown away (Escape, the close button, the shortcut, a tap to type) while one of its
    /// turns runs in the session: that turn stops too. Cancelling the queue alone would leave it running, since the
    /// session does not follow its caller's cancellation.
    private func interruptRunningLiveTurn(source: InterruptSource, reason: String) {
        guard liveSpeechTurnRunning else { return }
        ShortcutTrace.log("live: \(reason) during a turn; interrupting source=\(source.rawValue)")
        Task { [coordinator] in await coordinator.interrupt(source: source) }
    }

    /// A clause turn the session set aside, with the next one depending on it: revoked from what already ran, so
    /// the final turn carries its words.
    /// Returns the final's requests recomputed when the final already arrived (empty when it has not yet), or nil
    /// when the live speech could not take it back.
    private func revokeIgnoredClause(_ request: LiveSpeechRequest) -> [LiveSpeechRequest]? {
        guard liveSpeech != nil else { return nil }
        let replacement = liveSpeech?.revoke(request)
        // Every clause after it goes to the final turn now.
        liveSpeechQueue.removeAll(where: Self.isEarlyClause)
        guard let replacement else { return [] }
        // The final already came, cut as if this clause had run: its requests are replaced.
        liveSpeechQueue.removeAll {
            switch $0.kind {
            case .finalTurn, .finalHandled, .corrected: true
            case .immediate, .clauseTurn, .deferred, .stop: false
            }
        }
        logFinal(replacement, finalCharacters: finalVoiceTranscript?.text.count ?? 0)
        return replacement
    }

    /// The request said while holding ended with nothing left to run: the panel closes, unless the session ignored
    /// a clause, which is then said.
    private func finishLiveSpeech() {
        guard liveSpeechIgnoredClause else {
            close()
            return
        }
        liveSpeechIgnoredClause = false
        fail(Self.ignoredClauseFinal)
    }

    /// Hands a held partial to the session for speculation.
    ///
    /// - One queue, one partial at a time and in order: a later partial never lands before an earlier one, and
    ///   while one is handled only the newest waits (older ones would only start a draft to cancel it).
    /// - Nothing once a clause ran or was handed over to run: the final turn then carries only the rest of the
    ///   request, which a draft over the whole partial can never match, so the draft would be paid in vain.
    private func feedSpeculation(_ transcript: Transcript) {
        if liveSpeechHadEarlyAction || (liveSpeech?.actedCount ?? 0) > 0 {
            stopSpeculationFeed()
            return
        }
        if speculationFeed == nil {
            let (partials, feed) = AsyncStream<Transcript>.makeStream(bufferingPolicy: .bufferingNewest(1))
            speculationFeed = feed
            Task { [coordinator] in
                for await partial in partials { await coordinator.speculate(partial: partial) }
            }
        }
        speculationFeed?.yield(transcript)
    }

    /// Escape, another key, a tap that types, an error, or the panel closing: what the session started for the words
    /// being said ends now. After a turn there is nothing left of it, and this does nothing. In the order asked: never
    /// before `beginSpeech` arrived.
    private func giveUpSpeech() {
        guard let began = speechBegan else { return }
        speechBegan = nil
        stopSpeculationFeed()
        speechGivenUp = Task { [coordinator] in
            await began.value
            await coordinator.cancelSpeech()
        }
    }

    /// Ends the queue; the partial being handled, if any, still finishes. A draft left behind is dropped by the
    /// next routing in the session, which never takes it for another text.
    private func stopSpeculationFeed() {
        speculationFeed?.finish()
        speculationFeed = nil
    }

    private func resetLiveSpeech() {
        soundHint?.cancel()
        soundHint = nil
        passingLine = nil
        stopSpeculationFeed()
        liveSpeech = nil
        liveSpeechStabilityTask?.cancel()
        liveSpeechStabilityTask = nil
        liveSpeechQueueTask?.cancel()
        liveSpeechQueueTask = nil
        liveSpeechQueue.removeAll()
        liveSpeechHadEarlyAction = false
        liveSpeechNeedsFinalTurn = false
        liveSpeechEndpointPending = false
        liveSpeechFinalHandled = false
        liveSpeechCreatedItem = nil
        liveSpeechStopTask = nil
    }

    private func makeTranscript(
        _ text: String,
        providerID: String,
        mentionedApplications: [MentionedApplication] = []
    ) -> Transcript {
        let now = Date()
        return Transcript(
            id: UUID(),
            text: text,
            isFinal: true,
            locale: SpeechLanguage.currentLocale(),
            startedAt: now,
            updatedAt: now,
            providerID: providerID,
            mentionedApplications: mentionedApplications
        )
    }

    private func submit(_ transcript: Transcript, kind: InvocationInputKind) {
        finalVoiceTranscript = nil
        resetLiveSpeech()
        stopMicrophone(afterARequestByName: kind == .voice && transcript.origin == .wakePhrase)
        submissionMessage = nil
        if pendingQuestion != nil {
            pendingQuestion = nil
            model.showQuestion(nil)
        }
        let entered = ContinuousClock.now
        submissionTask = Task { [weak self, coordinator, releaseFocus] in
            let started = ContinuousClock.now
            await releaseFocus()
            ShortcutTrace.log(Self.submitTimingLine(
                entered: entered, started: started, released: .now,
                front: NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            ))
            guard !Task.isCancelled else { return }
            let ending = await coordinator.runSubmittedTurn(transcript: transcript)
            guard !Task.isCancelled else { return }
            self?.submissionFinished(ending, kind: kind)
        }
        model.update(phase: .submitting, mode: model.mode,
                     announcement: model.announcement, audioLevel: 0)
    }

    /// A typed request that ended asking the person something keeps the question on screen until the answer;
    /// any other end closes the panel, as before.
    private func submissionFinished(_ ending: InvocationTurnEnding, kind: InvocationInputKind) {
        let message = submissionMessage
        submissionMessage = nil
        guard ending == .asked, kind == .text, let question = message, isOpen, failureTask == nil,
              case .submitting = session?.state else {
            handle(.submissionFinished)
            return
        }
        waitForAnswer(question)
    }

    /// The typing field opens again under the question, with no idle timeout: the answer goes to the same session
    /// as a new request, and Escape or the close button end the invocation (field test M5, 21/12/2026: the question
    /// went away with the pill about 6 s later, before anyone could answer it).
    private func waitForAnswer(_ question: String) {
        ShortcutTrace.log("turn ended asking: the question waits in the typing field")
        pendingQuestion = question
        sessionPillYields()
        model.listening = nil
        model.resetComposer()
        model.showQuestion(question)
        _ = startTypingSession()
        present()
        synchronize()
        focusForTyping()
    }

    private func synchronize() {
        guard failureTask == nil, let invocation = session else { return }
        // Typing ends the conversation: the field has its own timeout.
        if invocation.state == .text { conversing = false }
        if invocation.state != lastLoggedState {
            lastLoggedState = invocation.state
            ShortcutTrace.log("panel state=\(String(describing: invocation.state))")
        }
        // While held, the person decides how long to talk; the limit counts from the release.
        armVoiceWatchdog(invocation.state == .voice && !holding && !conversing)
        if case .closed = invocation.state { return }
        let phase: InvocationPanelModel.Phase = switch invocation.state {
        case .idle, .ready: .ready
        // Let go, it already thinks, even with the last syllable still being heard.
        case .voice: holdReleased && !conversing ? .submitting : .listening
        case .text: .typing
        case .submitting: .submitting
        case .closed: .hidden
        }
        model.update(phase: phase, mode: invocation.configuration.mode,
                     announcement: model.announcement, audioLevel: model.audioLevel)
        rescheduleTimer()
    }

    /// Parakeet transcribes the whole utterance when it ends, loading the model first when it was unloaded
    /// (cold: up to ~18 s). Past `voiceLimit` the pill says so instead of listening forever.
    private func armVoiceWatchdog(_ listening: Bool) {
        guard listening else {
            voiceWatchdog?.cancel()
            voiceWatchdog = nil
            return
        }
        guard voiceWatchdog == nil else { return }
        voiceWatchdog = Task { [weak self, voiceLimit] in
            do { try await Task.sleep(for: voiceLimit) } catch { return }
            ShortcutTrace.log("voice watchdog: no end of speech or transcript in time", level: .error)
            self?.fail(appText("A transcrição não respondeu. Tente de novo.", "Transcription didn't respond. Try again."))
        }
    }

    private func rescheduleTimer() {
        // The conversation window is this timer, armed once per request and not by every change of state.
        if conversing, isOpen { return }
        idleTimer?.cancel()
        idleTimer = nil
        guard isOpen, pendingQuestion == nil, let remaining = session?.remainingTimeout else { return }
        idleTimer = Task { [weak self] in
            do { try await Task.sleep(for: remaining) } catch { return }
            guard let self, var invocation = session else { return }
            let wasListening = invocation.state == .ready && invocation.configuration.mode != .textOnly
                && !invocation.configuration.voiceSkippedInOnboarding
            let effects = invocation.checkTimeout()
            session = invocation
            guard wasListening, invocation.state == .closed(.timedOut) else {
                execute(effects)
                return
            }
            // Nothing was heard: say so in the pill instead of vanishing.
            logListeningEnd("timeout")
            ShortcutTrace.log("panel timed out without speech")
            // `fail` stops the microphone and closes after showing the message.
            execute(effects.filter { $0 != .closePanel && $0 != .closeMicrophone }, synchronizeState: false)
            fail(appText("Não ouvi nenhum pedido. Segure o atalho e fale de novo.", "I didn't hear a request. Hold the shortcut and speak again."))
        }
    }

    private func close() {
        guard isOpen else { return }
        logListeningEnd("closed")
        // Escape (or the shortcut) while a clause said while holding runs: the panel goes, and so does the turn.
        interruptRunningLiveTurn(source: Self.interruptSource(closing: session?.state), reason: "closed")
        giveUpSpeech()
        isOpen = false
        holding = false
        holdReleased = false
        closedConversation = conversing
        conversing = false
        utteranceEnded = false
        conversationPillShowsTurn = false
        finishWhenListening = false
        failureTask?.cancel()
        failureTask = nil
        voiceWatchdog?.cancel()
        voiceWatchdog = nil
        lastLoggedState = nil
        ShortcutTrace.log("panel closed state=\(session.map { String(describing: $0.state) } ?? "none")")
        idleTimer?.cancel()
        idleTimer = nil
        voiceTask?.cancel()
        levelTask?.cancel()
        errorTask?.cancel()
        voiceTask = nil
        levelTask = nil
        errorTask = nil
        finalVoiceTranscript = nil
        pendingQuestion = nil
        submissionMessage = nil
        resetLiveSpeech()
        answerHasThePlace = false
        model.resetComposer()
        model.showQuestion(nil)
        model.update(phase: .hidden, mode: model.mode, announcement: nil, audioLevel: 0)
        dismiss()
    }

    /// The session's own states while the person still holds the shortcut (`HeldSpeechOverlay`). True when the panel
    /// takes the state: the listening pill stays the only pill, without "Agindo" or "Pronto" next to it. An error or an
    /// interruption is written in it as information; the hold goes on, and only the release ends it. A confirmation
    /// is never taken: it must be seen.
    public func absorbSessionState(_ state: AgentState, detail: String?) -> Bool {
        if isOpen, case .submitting(.text) = session?.state, state == .error || state == .interrupted,
           let detail, !detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            submissionMessage = detail
        }
        if isOpen, conversing {
            switch state {
            case .error, .interrupted:
                conversationTold = detail.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            case .thinking, .acting, .awaitingConfirmation: conversationTold = nil
            case .idle, .listening: break
            }
        }
        guard isOpen, holding || conversationPillShowsTurn, failureTask == nil else { return false }
        switch state {
        case .awaitingConfirmation:
            return false
        case .error, .interrupted:
            liveSpeechActionFailed = true
            if let detail, !detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                model.update(phase: model.phase, mode: model.mode, announcement: detail, audioLevel: model.audioLevel)
            }
            ShortcutTrace.log("live: session state=\(state.rawValue) shown in the held pill")
            return true
        case .idle, .listening, .thinking, .acting:
            return true
        }
    }

    /// An answer begins. In an open conversation the listening pill gives it the place and goes on listening unseen;
    /// true then, and whenever this panel is not in the way.
    public func answerTakesThePlace() -> Bool {
        guard isOpen, !holding, conversing, failureTask == nil else { return false }
        if !answerHasThePlace {
            answerHasThePlace = true
            hideForAnswer()
        }
        return true
    }

    /// The answer left the screen: read, sent away, or followed by new words.
    public func answerLeft() {
        guard answerHasThePlace else { return }
        answerHasThePlace = false
        if isOpen, conversing, failureTask == nil { presentForVoice?() }
    }

    /// What an early clause did, for the listening pill: short, and never "Pronto", since the person still talks.
    static func doneDetail(for request: LiveSpeechRequest) -> String {
        if case .clauseTurn = request.kind { return appText("Trecho feito; pode continuar", "Part done; go on") }
        return LiveSpeechRequest.doneSummary(clause: request.clause, application: request.application) ?? request.detail
    }

    /// Why this opening's listening ended, once. Fixed words only, never what was said.
    private func logListeningEnd(_ reason: String) {
        guard isOpen, !listeningEndLogged, let session, session.configuration.mode != .textOnly else { return }
        listeningEndLogged = true
        ShortcutTrace.log("listening ended reason=\(reason)")
    }

    /// The microphone is not there for this opening (it did not open, answer or send sound; a closed lid): the
    /// error is written as any other, and the recognizer the press started loading gives back what it loaded.
    private func failWithoutMicrophone(_ message: String) {
        guard isOpen, failureTask == nil else { return }
        // Whoever is typing needs no microphone: the field, and what is in it, stay.
        guard !isTyping else {
            ShortcutTrace.log("microphone warning kept from the typing field", level: .warning)
            return
        }
        releaseVoice("microphone")
        fail(message)
    }

    /// The pill is the typing field, or a typed request is on its way.
    private var isTyping: Bool {
        guard let session else { return false }
        if session.configuration.mode == .textOnly { return true }
        switch session.state {
        case .text, .submitting(.text): return true
        default: return false
        }
    }

    /// Once per opening: this opening will not use the voice, so the press's recognizer load is not kept for it.
    private func releaseVoice(_ reason: String) {
        guard !voiceReleased else { return }
        voiceReleased = true
        voiceNotNeeded(reason)
    }

    /// Writes the error in the pill for `failureHold`, then closes. The panel never vanishes without saying why.
    private func fail(_ message: String) {
        guard isOpen, failureTask == nil else { return }
        logListeningEnd("failure")
        ShortcutTrace.log("panel failed; showing the error")
        giveUpSpeech()
        resetLiveSpeech()
        stopMicrophone()
        submissionTask?.cancel()
        idleTimer?.cancel()
        idleTimer = nil
        voiceWatchdog?.cancel()
        voiceWatchdog = nil
        model.update(phase: .failed, mode: model.mode, announcement: message, audioLevel: 0)
        announce(message)
        onFailure(message)
        failureTask = Task { [weak self, failureHold, failureSleep] in
            try? await failureSleep(failureHold)
            guard !Task.isCancelled else { return }
            self?.close()
        }
    }
}

/// The session's pill while the shortcut is held: the listening pill stays the only one, and the session's states
/// reach it through `InvocationPanelController.absorbSessionState` (field feedback, 20/12/2026: "o correto seria manter até eu
/// soltar o dedo"). What the panel does not take goes on to the session's own pill, as before; a confirmation, a
/// highlight, the pointer and hiding always do.
public struct HeldSpeechOverlay: Overlay {
    private let base: any Overlay
    private let absorb: @MainActor @Sendable (AgentState, String?) -> Bool
    private let answerTakesThePlace: @MainActor @Sendable () -> Bool

    public init(base: any Overlay, answerTakesThePlace: @escaping @MainActor @Sendable () -> Bool = { false },
                absorb: @escaping @MainActor @Sendable (AgentState, String?) -> Bool) {
        self.base = base
        self.answerTakesThePlace = answerTakesThePlace
        self.absorb = absorb
    }

    public func show(state: AgentState, detail: String?) async {
        if await absorb(state, detail) { return }
        await base.show(state: state, detail: detail)
    }

    public func highlight(_ rect: Rect, style: HighlightStyle) async {
        await base.highlight(rect, style: style)
    }

    public func showPointerIntent(at point: Point) async {
        await base.showPointerIntent(at: point)
    }

    public func requestConfirmation(_ request: ConfirmationRequest) async -> Bool {
        await base.requestConfirmation(request)
    }

    public func showConfirmationHint(_ text: String) async {
        await base.showConfirmationHint(text)
    }

    public func inviteSpokenAnswer(_ text: String?, to question: UUID) async {
        await base.inviteSpokenAnswer(text, to: question)
    }

    /// Held, the listening pill stays the only one: it shows the answer whole, as any other words of the session.
    public func showAnswer(_ text: String, isComplete: Bool) async {
        if await !answerTakesThePlace(), await absorb(.thinking, nil) {
            if isComplete { _ = await absorb(.interrupted, text) }
            return
        }
        await base.showAnswer(text, isComplete: isComplete)
    }

    public func showCourtesy(_ text: String) async {
        if await !answerTakesThePlace(), await absorb(.thinking, nil) {
            _ = await absorb(.interrupted, text)
            return
        }
        await base.showCourtesy(text)
    }

    public func hide() async {
        await base.hide()
    }
}
