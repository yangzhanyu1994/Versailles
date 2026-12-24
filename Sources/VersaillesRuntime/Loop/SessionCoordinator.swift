import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders

/// Configuration knobs for `SessionCoordinator`.
public struct SessionCoordinatorConfiguration: Hashable, Sendable {
    /// Maximum executed action steps per turn (`ciclo.md` §2.5).
    public var maxStepsPerTurn: Int
    /// Maximum wall/monotonic duration per turn (`ciclo.md` §2.5).
    public var turnTimeLimit: Duration
    /// Duration spent in `.interrupted` before returning to `.idle` (`ciclo.md` §3).
    public var interruptedDisplayDuration: Duration
    /// Fallback timeout for pending confirmations when `request.expiresAt` is later.
    public var confirmationTimeout: Duration
    /// Window for detecting Esc×2 presses.
    public var doubleEscapeWindow: Duration
    /// How long after its last step a "pare" still means the assistant.
    public var stopAfterStepWindow: TimeInterval = 2
    /// Whether real user mouse moves interrupt active turns.
    public var interruptOnMouseMove: Bool
    /// Whether real user mouse clicks interrupt active turns.
    public var interruptOnMouseClick: Bool
    /// Whether real user key presses interrupt active turns.
    public var interruptOnKeyPress: Bool
    /// Default locale used when reopening voice listening.
    public var defaultLocale: String
    /// Default audio format used when starting voice listening.
    public var defaultAudioFormat: AudioFormat
    /// Suppresses all spoken output when enabled.
    public var silentMode: Bool
    /// Whether short assistant replies and questions are spoken via `VoiceIO`.
    public var speakReplies: Bool
    /// Whether planner `ask` controls automatically reopen listening.
    public var reopenListeningOnAsk: Bool
    /// Highlight style sent to the overlay before executing element actions.
    public var highlightStyle: HighlightStyle
    /// Upper bound for terminal cleanup (observer teardown / spoken notice) once the turn
    /// watchdog has already published the final state. Cleanup that ignores cancellation is
    /// abandoned after this budget instead of delaying the next utterance (L-R4-2).
    public var terminalCleanupTimeout: Duration
    /// Longest wait, by event, for an application the turn just opened to come to the front before one of
    /// the turn's own shortcuts (Cmd+N) is sent to it. Past it, the shortcut is not sent.
    public var openedApplicationFrontTimeout: Duration
    /// How long a sentence that explains a stop (a safety refusal) stays on the pill in `.interrupted` before
    /// the session goes back to `.idle`: as long as the pill keeps an error readable. A plain interruption
    /// still uses `interruptedDisplayDuration`.
    public var explanationDisplayDuration: Duration
    /// The shortcut held to answer a question, as a person reads it ("Fn+Control"). Nil: only the button answers.
    public var answerShortcut: String?

    public init(
        maxStepsPerTurn: Int = 12,
        turnTimeLimit: Duration = .seconds(90),
        interruptedDisplayDuration: Duration = .milliseconds(1_500),
        confirmationTimeout: Duration = .seconds(15),
        doubleEscapeWindow: Duration = .seconds(1),
        interruptOnMouseMove: Bool = true,
        interruptOnMouseClick: Bool = true,
        interruptOnKeyPress: Bool = true,
        defaultLocale: String = SpeechLanguage.currentLocale(),
        defaultAudioFormat: AudioFormat = AudioFormat(
            sampleRate: 16_000,
            channelCount: 1,
            encoding: .pcmInt16
        ),
        silentMode: Bool = false,
        speakReplies: Bool = true,
        reopenListeningOnAsk: Bool = true,
        highlightStyle: HighlightStyle = .outline,
        terminalCleanupTimeout: Duration = .milliseconds(100),
        openedApplicationFrontTimeout: Duration = .seconds(3),
        explanationDisplayDuration: Duration = .seconds(3),
        answerShortcut: String? = nil
    ) {
        self.answerShortcut = answerShortcut
        self.maxStepsPerTurn = max(1, maxStepsPerTurn)
        self.turnTimeLimit = turnTimeLimit
        self.interruptedDisplayDuration = interruptedDisplayDuration
        self.confirmationTimeout = confirmationTimeout
        self.doubleEscapeWindow = doubleEscapeWindow
        self.interruptOnMouseMove = interruptOnMouseMove
        self.interruptOnMouseClick = interruptOnMouseClick
        self.interruptOnKeyPress = interruptOnKeyPress
        self.defaultLocale = defaultLocale
        self.defaultAudioFormat = defaultAudioFormat
        self.silentMode = silentMode
        self.speakReplies = speakReplies
        self.reopenListeningOnAsk = reopenListeningOnAsk
        self.highlightStyle = highlightStyle
        self.terminalCleanupTimeout = min(max(terminalCleanupTimeout, .zero), .milliseconds(100))
        self.openedApplicationFrontTimeout = max(openedApplicationFrontTimeout, .zero)
        self.explanationDisplayDuration = max(explanationDisplayDuration, .zero)
    }
}

/// Typed refusal recorded when `start()` is called on a coordinator that was
/// already stopped (L-R7-3). `SessionCoordinator` is single-use: the app builds a
/// fresh coordinator (and voice pipeline) per session via
/// `SessionAssembly.makeSession`, so after `stop()` the single-consumer `VoiceIO`
/// streams cannot be re-subscribed. Instead of trapping or silently going deaf to
/// voice failures, `start()` records this error in `startError` and refuses to
/// restart; create a new instance for a new session.
public enum SessionCoordinatorStartError: Error, Hashable, Sendable {
    case alreadyStopped
}

/// Coordinates the real-time agent cycle: state machine, structured turn task tree,
/// interruption, barge-in, validation, safety gate, serial execution, journaling,
/// re-observation, and planner observe → act iterations.
///
/// Lifecycle (single-use, L-R7-3): construct → `start()` → turns → `stop()`
/// (terminal). After `stop()`, `start()` refuses and records
/// `SessionCoordinatorStartError.alreadyStopped` in `startError` — it never traps
/// and never silently drops the voice streams.
public actor SessionCoordinator {
    /// All injected ports required by the coordinator.
    public struct Dependencies: Sendable {
        public var router: any TurnRouter
        public var gate: any StepGate
        public var executor: any StepExecutor
        public var observer: any Observer
        public var voice: any VoiceIO
        public var overlay: any Overlay
        public var journal: ActionJournal
        public var eventBus: EventBus
        /// Real (non-synthetic) user input stream used for Esc×2, mouse, and keyboard interrupts.
        public var userActivity: AsyncStream<UserInputEvent>?
        /// Optional source of session-scoped safety facts (clipboard, injection score and related hints).
        public var gateContextEnrichmentProvider: (any StepGateContextEnrichmentProvider)?
        /// One log line per diagnostic (`planner reply …`, `step blocked …`, `interrupted …`, timings):
        /// verbs, codes and numbers only, never the person's words nor the screen.
        public var diagnostics: (@Sendable (String) -> Void)?
        /// Event-driven wait for an application the turn opened to be in front (no fixed sleep).
        public var frontWaiter: (any FrontApplicationWaiting)?
        /// Optional probe reading the title of the Command-N menu item before pressing Command-N.
        public var newItemMenuProbe: (any NewItemMenuProbing)?
        /// The microphone that hears only stop phrases while a continuous action runs. Nil: such a loop still
        /// stops on Esc, the person's mouse or keyboard, the end of the page and its time limit.
        public var stopListener: (any StopOnlyListening)?
        /// Whether something is playing, for the system's play/pause key. Nil: that is never known.
        public var mediaPlayback: (any MediaPlaybackProbing)?
        /// What the request before left to go on with. The app gives every session the same one.
        public var recentRequest: RecentRequest
        /// What the microphone says of words heard while this Mac had an output open, by when each one was said
        /// (`Transcript.wordTimes`). Only asked of words nobody measured yet. Nil: nobody can tell.
        public var measureVoice: (@Sendable (_ words: String, _ times: [UInt64]) async -> MeasuredVoice?)?

        public init(
            router: any TurnRouter,
            gate: any StepGate,
            executor: any StepExecutor,
            observer: any Observer,
            voice: any VoiceIO,
            overlay: any Overlay,
            journal: ActionJournal,
            eventBus: EventBus,
            userActivity: AsyncStream<UserInputEvent>? = nil,
            gateContextEnrichmentProvider: (any StepGateContextEnrichmentProvider)? = nil,
            diagnostics: (@Sendable (String) -> Void)? = nil,
            frontWaiter: (any FrontApplicationWaiting)? = nil,
            newItemMenuProbe: (any NewItemMenuProbing)? = nil,
            stopListener: (any StopOnlyListening)? = nil,
            mediaPlayback: (any MediaPlaybackProbing)? = nil,
            recentRequest: RecentRequest = RecentRequest(),
            measureVoice: (@Sendable (_ words: String, _ times: [UInt64]) async -> MeasuredVoice?)? = nil
        ) {
            self.router = router
            self.recentRequest = recentRequest
            self.measureVoice = measureVoice
            self.mediaPlayback = mediaPlayback
            self.gate = gate
            self.executor = executor
            self.observer = observer
            self.voice = voice
            self.overlay = overlay
            self.journal = journal
            self.eventBus = eventBus
            self.userActivity = userActivity
            self.gateContextEnrichmentProvider = gateContextEnrichmentProvider
            self.diagnostics = diagnostics
            self.frontWaiter = frontWaiter
            self.newItemMenuProbe = newItemMenuProbe
            self.stopListener = stopListener
        }
    }

    private enum ConfirmationOutcome: Sendable {
        case approved
        case declined
        case expired
        case cancelled
    }

    private struct PendingConfirmation {
        var id: UUID
        var request: ConfirmationRequest
        var evaluation: SafetyEvaluation?
        var voiceAllowed: Bool
        var expectedTerms: [String]
        var continuation: AsyncStream<ConfirmationOutcome>.Continuation?
        /// Nil when nobody can tell whether this Mac plays sound.
        var quiet: QuietWatch?
        /// When it was asked.
        var since: ContinuousClock.Instant
        /// The pill already said how to answer.
        var gaveHint = false
        /// The question, when the assistant reads it out, and when it was over: the microphone hears it back.
        var aloud: String?
        var aloudUntil: ContinuousClock.Instant?
    }

    /// The person talking to a panel that has its own microphone (`beginPanelSpeech`).
    private struct PanelSpeech {
        let id = UUID()
        /// The panel hands its partials over itself (`speculate(partial:)`); those arriving as voice events are
        /// only published.
        let handsOverPartials: Bool
        /// Newest partial said before the screen was read, to be taken up when it is.
        var waiting: Transcript?
        /// `waiting` being taken up: partials after it wait their turn, so an older one never lands last.
        var resuming: Task<Void, Never>?
        var preparation: Task<Void, Never>?
        /// The screen of this opening is the current one. Until then the one kept is of an earlier opening, and
        /// nothing is planned on it. Opened over a running turn, that turn keeps the screen up to date.
        var hasScreen: Bool
        /// A stop said in this speech stopped something of the assistant: the final, the same word, is not then
        /// for a player.
        var stoppedWork = false
        /// Readings made during this phrase, the words of the last one, and the pause being waited for.
        var readings = 0
        var readText: String?
        var pause: Task<Void, Never>?
        var cpuAtStart = ProcessCPU.milliseconds()
    }
    /// The words stay the same for this long: the phrase may be over, and the screen is read for it.
    private static let speechPause = Duration.milliseconds(150)
    private static let readingsPerPhrase = 2

    private struct PendingPreparedRoute {
        var partialText: String
        var route: PreparedRoute
    }

    private enum StepFlowResult: Sendable {
        case continueTurn
        case stopTurnCleanly
        case stopTurnInterrupted
        case stopTurnLimitReached
        /// `targetChanged`: nothing was done because the approved element is no longer there, so the
        /// request can be decided again from the new observation.
        /// `refused`: the step was turned down before anyone was asked, and the person must hear why.
        case failure(reason: String, userMessage: String, targetChanged: Bool = false, refused: Bool = false)

        var isStopTurnLimitReached: Bool {
            if case .stopTurnLimitReached = self { return true }
            return false
        }
    }

    private struct TurnClock {
        let clock = ContinuousClock()
        let turnID: UUID
        let startedAt: ContinuousClock.Instant
        var speechEndedAt: ContinuousClock.Instant?
        var sawFirstPartial = false
        var sawSpeculation = false
        var sawFirstPlannerLine = false
        var sawSpeechEnded = false

        init(turnID: UUID, startedAt: ContinuousClock.Instant) {
            self.turnID = turnID
            self.startedAt = startedAt
        }

        func makeEvent(stage: LoopTimingStage, detail: String? = nil) -> LoopTimingEvent {
            let now = clock.now
            return LoopTimingEvent(
                turnID: turnID,
                stage: stage,
                timestamp: now,
                elapsedSinceTurnStart: startedAt.duration(to: now),
                elapsedSinceSpeechEnded: speechEndedAt.map { $0.duration(to: now) },
                detail: detail
            )
        }
    }

    private let dependencies: Dependencies
    private var configuration: SessionCoordinatorConfiguration
    private let timingBus = LoopTimingBus()
    private var interruptDetector: ExecutionInterruptDetector
    private let applicationResolver: (any FastPathApplicationResolving)?

    /// Current user-visible state mirrored on `EventBus` and `Overlay`.
    public private(set) var state: AgentState = .idle
    /// The continuous loop running now ("Rolando… diga pare"), for the pill and the app shell; nil otherwise.
    public private(set) var continuousRun: ContinuousRunStatus?
    /// The turn generation whose loop owns `continuousRun` and the stop-only microphone.
    private var continuousRunGeneration: UInt64?
    /// The area the running loop scrolls, chosen at its first step and kept while it exists.
    private var continuousScrollAnchor: ScrollAnchor?
    /// The glide of the loop running now (`ContinuousGlide`).
    private var continuousGlide: ContinuousGlide?
    /// Where the last click of a request landed: a narrow list it was in is the one to scroll.
    private var lastClickPoint: Point?
    /// What this turn's request is, when the grammar closes it on the screen, and the line it leaves (`FollowUpRequest`).
    private var turnIntent: ScreenIntent?
    /// The request is about the media, for `RecentRequest.wasMedia`.
    private var turnIsMedia = false
    private var turnFollowUpLine: String?
    /// What was said and answered before this turn, as it was when it began: every round of it is told the same.
    private var turnEarlier: [RecentConversation.Exchange] = []
    /// `RecentConversation.timesForgotten` when this turn began.
    private var turnTimesForgotten = 0
    /// The answer or the question back this turn showed, for `RecentConversation`.
    private var turnReply: RecentConversation.Exchange.Outcome?
    /// What that answer leaves to go on from, when the turn already knows.
    private var turnThread: RecentConversation.Thread?
    /// This turn only answered a "thank you" or the like, and is no exchange to go on from.
    private var turnIsSmallTalk = false
    /// Where the media was when this turn was routed, if better known than by the bar.
    private var turnMediaPosition: Int?
    private var stateSequence: UInt64 = 0

    private var activeTurnID: UUID?
    private var activeTurnGeneration: UInt64 = 0
    private var activeTurnTask: Task<Void, Never>?
    /// Finals received so far. A held partial still being speculated when one arrives is dropped.
    private var finalTranscriptsReceived = 0
    private var activeTurnClock: TurnClock?
    /// When a password manager or a terminal was last read in front.
    private var sensitiveApplicationSeenAt: ContinuousClock.Instant?
    private var currentObservation: ObservationUpdate? {
        didSet {
            observationIsPartial = false
            noteSensitiveApplication(currentObservation)
            observationIsGlance = false
            observationIsUnanswered = false
            observationIsControls = false
            observationIsAfterTyping = nil
            observationLacksPicture = false
            observationIsOutdated = false
            rememberPlannedScreen(currentObservation)
            readForSuspiciousPage(currentObservation)
        }
    }
    /// `currentObservation` is the short check between two local steps: window and focus, not the screen.
    private var observationIsPartial = false
    /// `currentObservation` is the glance a request that needs no screen started from (`glanceForNewRequest`): a step
    /// the gate does not allow on it is judged again on the whole screen.
    private var observationIsGlance = false
    /// `currentObservation` is the controls alone (`screenWithoutPicture`): a step the gate does not allow on it is
    /// decided again on the whole screen.
    private var observationIsControls = false
    /// `currentObservation` is the one the text was typed on, with the field as it was read back (`goOnInField`), after
    /// this action: a step the gate does not allow on it is judged again on the whole screen.
    private var observationIsAfterTyping: Action?
    /// `currentObservation` was read after a step of a request no model takes part in: whoever asks one of it takes the
    /// picture first (`takePictureIfMissing`).
    private var observationLacksPicture = false
    /// Something came over what a step was about to click: whatever was read before it is not used again.
    private var observationIsOutdated = false
    /// `currentObservation` is what the system knows of a browser that did not answer the glance: no element of it can be
    /// found again.
    private var observationIsUnanswered = false
    /// What the person would be told of the step that failed and had the request decided again, until something says it.
    private var turnUntoldFailure: String?
    /// The request is about the player's bar or button: what is read after a refusal is decided there, not by the step.
    private var turnIsAboutPlayer = false
    /// A time forward or back that a model took over: the request ends when the bar has gone that far.
    private var turnSkip: MediaSkip?
    /// The page in front found carrying instructions aimed at the agent (`SuspiciousPagePolicy`): read from
    /// every observation, kept while that document is in front, across turns.
    private var suspiciousPage = SuspiciousPageGuard()
    /// The longest the first step on a document waits for the reading of its whole tree.
    private static let fullPageReadingWait: Duration = .milliseconds(1_500)
    /// The last screens by generation: a planner step names elements of the screen it was planned on, and
    /// after a change the loop checks them against that screen (`PlannerRoundPolicy.carriedOver`). One answer
    /// can hold a whole turn of steps, each leaving a new screen, so the screen it was planned on is kept for a
    /// turn's worth of steps and a few more (the observation before the turn, a settle re-read).
    private var recentScreens: [(generation: UInt64, snapshot: AccessibilitySnapshot)] = []
    private var recentScreensKept: Int { configuration.maxStepsPerTurn + 4 }
    private var pendingConfirmation: PendingConfirmation?
    /// The last question that ended, and how: an answer that comes late is told from one that was already given.
    private var endedQuestion: (id: UUID, outcome: ConfirmationOutcome)?
    /// The listening for "pare" that an answer with the shortcut held closed, to open again after it.
    private var stopListeningPaused: (transcript: Transcript, generation: UInt64)?
    /// The shortcut is held over a question: its microphone is the only one.
    private var isAnsweringHeld = false
    /// The words the running turn began with.
    private var turnRequest: (transcript: Transcript, generation: UInt64)?
    /// A panel's own microphone is open for what the person is saying.
    private var isPanelListening = false
    /// The microphone of an answer that already came, on its way to being closed. The step does not wait for it.
    private var answerMicrophoneClosing: Task<Void, Never>?
    private var isExecutingStep = false
    /// The last of what is drawn for a step while it already runs (`drawBehind`).
    private var drawing: Task<Void, Never>?
    private var finishedTurnIDs: Set<UUID> = []
    private var expiredTurnGenerations: Set<UInt64> = []
    /// Generation already interrupted by `interrupt(source:)`. Set synchronously in the same
    /// segment that bumps the generation, so a concurrent duplicate interrupt observes the
    /// marker before the first interrupt reaches any `await` and publishes exactly once.
    private var lastInterruptedGeneration: UInt64?
    /// Monotonic token stamped on every detached terminal cleanup (L-R4-2). A delayed cleanup
    /// from an expired turn carries an old token and can never touch coordinator state owned by
    /// a newer turn; its only effects are on the injected observer/voice. Bumped whenever a
    /// new turn opens (`beginListening`/`processIncomingTranscript`) and on `interrupt`
    /// (L-R5-3), so a late cleanup from the previous turn drops its remaining steps instead of
    /// reaching the shared observer/voice ports.
    private var terminalCleanupToken: UInt64 = 0
    /// What every limit of the loop (turn time limit, interrupted display, confirmation timeout, cleanup
    /// budget) reads and sleeps on. Internal: tests move it by hand, so a limit passes when the test says
    /// so and not when a loaded machine happens to get there. Continuous by default.
    var timeSource: TextModelWaitClock = .continuous
    /// Detached terminal-cleanup tasks currently in flight. Kept so a new turn / interrupt can
    /// cancel them: abandoning the race only fires after their budget expires, so without this
    /// handle the delayed `voice.speak` would still run ~600 ms later (L-R5-3).
    private var pendingTerminalCleanups: [Task<Void, Never>] = []

    private var interruptedResetTask: Task<Void, Never>?
    /// The words the pill shows now, so the first-Esc hint can put them back when its window closes.
    private var lastOverlayDetail: String?
    private var escapeHintTask: Task<Void, Never>?
    private var voiceMonitorTask: Task<Void, Never>?
    private var voiceErrorMonitorTask: Task<Void, Never>?
    private var activityMonitorTask: Task<Void, Never>?
    private var warmUpTask: Task<Void, Never>?
    /// The read behind a request that already ended (`verifyBehind`).
    private var verification: Task<ObservationUpdate?, Never>?
    /// The turn whose observer teardown was already launched.
    private var tornDownGeneration: UInt64?
    /// Set while a panel listens for this session; nil with the panel closed, and then nothing below runs.
    private var panelSpeech: PanelSpeech?
    /// The speech on the session's own microphone: each final ends one (`RoutingContext.speech`).
    private var ownSpeech = UUID()
    /// The panel gave the speech up: partials still on their way start nothing.
    private var panelSpeechWasCancelled = false
    private var isStarted = false
    private var hasStopped = false
    /// Typed refusal from a `start()` call after `stop()` (L-R7-3); `nil` while unused.
    public private(set) var startError: SessionCoordinatorStartError?
    private var latestPartialText: String?
    /// Final text of the request being handled: the person's own words, used by the open-application rule.
    private var currentRequestText: String?
    /// Who may have said `currentRequestText`, for the gate. Settled when the turn starts.
    private var currentSpeaker = RequestSpeaker.person
    /// The stop-only microphone open for a request made without holding the shortcut, and the turn it serves.
    private var requestStop: (generation: UInt64, transcript: Transcript, activity: StopListeningActivity, task: Task<Void, Never>)?
    /// What the assistant is saying aloud now, so a stop word of its own is not taken for the person's.
    private var speakingNow: String?
    /// Applications explicitly tagged with `@` in the current turn (only the tagged ones, never the catalog).
    private var currentMentionedApplications: [MentionedApplication] = []
    /// The highest score of instructions aimed at the agent found in the screen text read during this
    /// turn (`ScreenInstructionDetector`). Reset when a new turn starts; filled lazily, once per observation.
    private var turnScreenInstructionScore: Double = 0
    /// The observation already scored this turn, so the same screen is never scanned twice.
    private var scoredObservationKey: ScoredObservationKey?
    private var pendingPreparedRoute: PendingPreparedRoute?
    /// The application the current turn opened locally, for the turn's own shortcuts that follow it.
    private var turnOpenedApplication: AppRef?
    /// When the words being heard now began.
    private var speechStart = SpeechStart()
    /// The item this turn's last step chose (clicked, typed into, filled, pressed by accessibility): the only one a
    /// deleting key may land on (`DeletingKeyGuard`).
    /// Where the person's own words ask to go in this turn, when the local grammar alone reads it (`PersonNavigation`).
    private var turnNavigation: PersonNavigation?
    private var turnSubject: ScreenElement?
    /// The application in which the current turn's own "new item" shortcut (Cmd+N) just ran.
    private var turnCreatedItemApplication: AppRef?
    /// What the planner is told when the app has no item of the requested kind (see `shouldHandOffCommandNToPlanner`).
    private var turnMissingItemNotice: String?
    /// Cached Command-N menu item titles keyed by application PID.
    private var commandNMenuTitleCache: [pid_t: String] = [:]
    /// What this turn typed into fields the planner sees only by their length; the planner is told.
    private var typedIntoHiddenFields = HiddenFieldTyping()
    /// Where each step of this turn was taken, by step, for the planner's next rounds. In memory, this turn only.
    private var turnScenes: [UUID: StepScene] = [:]
    /// The next round's answer, asked for before the screen settled, and the turn it belongs to.
    private var earlyRound: (call: EarlyPlannerRound, turn: UInt64)?
    /// The last step of this turn that ran, and whether the screen changed with it (`RepeatedStepGuard`).
    private var lastStepChangedScreen = true
    /// The last journal entry when the current turn began; nil when the journal was empty. What the planner is
    /// shown as done is only what came after it (`currentTurnHistory`).
    private var turnJournalBaseline: UUID?
    /// What the clause this request goes on with already did (`Transcript.continuesLastAction`).
    private var turnStepsDoneWhileSpeaking: [Action] = []
    /// The local steps this turn did.
    private var turnLocalSteps: [Action] = []
    /// M8: the kind of new item the turn's request asks for, when it asks for one (`NewItemRequest.requestedKind`).
    private var turnRequestedNewItem: NewItemKind?
    /// M8: a step of this turn sent Cmd+N (the request's own or the planner's) and it went through.
    private var turnPressedNewItemShortcut = false
    /// M8: the open item a step of this turn was kept from writing into; it never counts as the new one.
    private var turnRefusedOpenItem: ScreenElement?
    /// M16: what the request asked to fill in that is never typed ("Não preencho senha nem cartão."), until said.
    private var turnWithheldDataNotice: String?
    /// N2: the kinds of withheld data the turn's request asks to fill in; the model's question is kept from asking
    /// for them.
    private var turnWithheldKinds: [WithheldRequestData.Kind] = []
    /// M17: the request and the exchanges a turn continues, when it answers the model's question.
    private var turnConversation: OpenQuestion?
    /// M17: the model's question a turn ended with, waiting for the person's answer (the next request).
    private var openQuestion: OpenQuestion?
    /// The item this turn is about, when the person chose it at "Which one: …?" (`ItemQuestion`).
    private var turnChosenItem: ItemButtonFinder.Item?
    /// Where the mouse was when the turn's request was routed (`pointerForItem`).
    private var turnPointer: Point?

    /// M17: a turn that ended with the model's question. The next request is the answer to it: that turn goes on
    /// with the request that was asked, the question and the answer, instead of starting from the answer alone.
    struct OpenQuestion: Sendable {
        /// The request the question was about, in the person's words.
        var request: String
        /// Earlier questions of the same request and their answers, oldest first.
        var exchanges: [PlannerRoundPolicy.Exchange]
        /// The question still waiting for an answer.
        var question: String
        /// Who may have asked, or answered before, whoever of them is less trusted: an answer does not vouch for a request.
        var speaker: RequestSpeaker
        var expiresAt: ContinuousClock.Instant
    }

    /// What the person hears after refusing.
    static var declinedMessage: String { appText("Ok, não fiz isso.", "OK, I didn't do that.") }

    /// M17: how long a question waits for its answer; a request after that is a new one.
    static let openQuestionLifetime: Duration = .seconds(180)

    public init(
        dependencies: Dependencies,
        configuration: SessionCoordinatorConfiguration = SessionCoordinatorConfiguration(),
        applicationResolver: (any FastPathApplicationResolving)? = nil
    ) {
        self.init(
            dependencies: dependencies,
            configuration: configuration,
            applicationResolver: applicationResolver,
            timeSource: .continuous
        )
    }

    /// Internal: the same coordinator with every limit of the loop on `timeSource` from the start (tests).
    init(
        dependencies: Dependencies,
        configuration: SessionCoordinatorConfiguration = SessionCoordinatorConfiguration(),
        applicationResolver: (any FastPathApplicationResolving)? = nil,
        timeSource: TextModelWaitClock
    ) {
        self.timeSource = timeSource
        self.dependencies = dependencies
        self.configuration = configuration
        self.applicationResolver = applicationResolver
        self.interruptDetector = ExecutionInterruptDetector(
            doubleEscapeWindow: configuration.doubleEscapeWindow,
            interruptOnMouseMove: configuration.interruptOnMouseMove,
            interruptOnMouseClick: configuration.interruptOnMouseClick,
            interruptOnKeyPress: configuration.interruptOnKeyPress
        )
    }

    // MARK: - Public API

    /// The concrete pipeline used by the app-shell invocation bridge.
    public var invocationVoicePipeline: VoicePipeline? {
        dependencies.voice as? VoicePipeline
    }

    /// Subscribes to monotonic timing events for latency measurement.
    public func subscribeTiming() async -> AsyncStream<LoopTimingEvent> {
        await timingBus.subscribe()
    }

    /// Updates silent mode at runtime.
    public func setSilentMode(_ silent: Bool) async {
        configuration.silentMode = silent
        if silent {
            await dependencies.voice.stopSpeaking()
        }
    }

    /// Starts listening to `voice.events` and `userActivity` streams. Idempotent
    /// while running, but single-use across a stop (L-R7-3): once `stop()` ran,
    /// further `start()` calls refuse and record `.alreadyStopped` in `startError`
    /// (the `VoiceIO` streams are single-consumer and cannot be re-subscribed).
    public func start(monitorVoice: Bool = true) {
        if hasStopped {
            startError = .alreadyStopped
            return
        }
        guard !isStarted else { return }
        isStarted = true

        let voiceEvents = dependencies.voice.events
        if monitorVoice {
            voiceMonitorTask = Task { [weak self] in
                for await event in voiceEvents {
                    if Task.isCancelled { break }
                    await self?.handleVoiceEvent(event)
                }
            }
        }

        // Voice failures mid-listening ride the dedicated `errors` stream, not `events`:
        // without this subscription the coordinator would stay in `.listening` forever.
        let voiceErrors = dependencies.voice.errors
        voiceErrorMonitorTask = Task { [weak self] in
            for await error in voiceErrors {
                if Task.isCancelled { break }
                await self?.handleVoiceFailure(error)
            }
        }

        if let userActivity = dependencies.userActivity {
            activityMonitorTask = Task { [weak self] in
                for await event in userActivity {
                    if Task.isCancelled { break }
                    await self?.handleUserInputEvent(event)
                }
            }
        }
    }

    /// Stops background monitors, cancels any active turn, and hides the overlay. Idempotent
    /// and terminal (L-R7-3): after `stop()` this instance cannot be restarted — build a new
    /// coordinator for a new session (`SessionAssembly.makeSession` already does).
    public func stop() async {
        hasStopped = true
        isStarted = false
        // Fence and cancel in-flight detached terminal cleanups first (L-R6-3): stop()
        // must never let a late cleanup speak/teardown after shutdown.
        invalidateTerminalCleanups()
        voiceMonitorTask?.cancel()
        voiceMonitorTask = nil
        voiceErrorMonitorTask?.cancel()
        voiceErrorMonitorTask = nil
        activityMonitorTask?.cancel()
        activityMonitorTask = nil
        interruptedResetTask?.cancel()
        interruptedResetTask = nil
        escapeHintTask?.cancel()
        escapeHintTask = nil
        warmUpTask?.cancel()
        warmUpTask = nil
        endVerification()

        resolvePendingConfirmation(.cancelled)
        await cancelActiveTurnAndWait()
        await cancelPanelSpeech()
        await endListeningForStop()
        await dependencies.stopListener?.close()
        // The cancelled turn's body is abandoned, not awaited: its own clean-up may come after this returns.
        continuousRun = nil
        continuousRunGeneration = nil
        await dependencies.voice.stopSpeaking()
        await dependencies.voice.stopListening()
        launchDetachedObserverTeardown(token: nextTerminalCleanupToken())
        dependencies.executor.stopMonitoring()
        await transition(to: .idle, detail: nil)
        await dependencies.overlay.hide()
    }

    /// Triggers listening mode and runs parallel warm-up (observer + router) without blocking listening.
    public func beginListening(locale: String? = nil) async {
        // New turn opens: fence off any detached terminal cleanup still in flight from a
        // previous turn so its late steps never reach the shared ports (L-R5-3).
        invalidateTerminalCleanups()
        // L-R7-1: the fresh listening window owns a fresh generation. The previous
        // (possibly watchdog-expired) generation stays fenced in
        // `expiredTurnGenerations` for the abandoned body, while the new generation
        // is clean — so a voice failure during THIS listening window is handled
        // instead of being dropped as belonging to the expired turn, and a stale
        // `transition(expectedGeneration:)` from the old turn can no longer land.
        activeTurnGeneration &+= 1
        endVerification()
        lastInterruptedGeneration = nil
        interruptedResetTask?.cancel()
        interruptedResetTask = nil

        if activeTurnTask != nil {
            await cancelActiveTurnAndWait()
        }
        // A continuous loop's stop-only microphone is closed before the request microphone opens.
        if continuousRun != nil { await dependencies.stopListener?.close() }

        panelSpeechWasCancelled = false
        let turnID = UUID()
        let startedAt = ContinuousClock().now
        activeTurnID = turnID
        activeTurnClock = TurnClock(turnID: turnID, startedAt: startedAt)
        latestPartialText = nil

        let generation = activeTurnGeneration
        await transition(to: .listening, detail: nil, expectedGeneration: generation)
        await emitTiming(stage: .trigger, detail: "listen")

        // Parallel warm-up: never blocks listening.
        warmUpTask?.cancel()
        let observer = dependencies.observer
        let router = dependencies.router
        warmUpTask = Task { [weak self] in
            await withTaskGroup(of: Void.self) { group in
                group.addTask {
                    await observer.beginActiveObservation()
                }
                group.addTask {
                    await router.warmUp()
                }
                group.addTask {
                    if let obs = try? await observer.currentObservation() {
                        await self?.storeWarmUpObservation(obs, for: turnID)
                    }
                }
            }
        }

        let targetLocale = locale ?? configuration.defaultLocale
        do {
            try await dependencies.voice.startListening(
                locale: targetLocale,
                format: configuration.defaultAudioFormat
            )
        } catch is CancellationError {
            await transition(to: .idle, detail: nil, expectedGeneration: generation)
        } catch {
            guard canContinueGeneration(generation) else { return }
            await publishFailure(error, detail: appText("Não consegui iniciar a escuta.", "I couldn't start listening."), expectedGeneration: generation)
        }
    }

    /// The panel opened for speech with its own microphone, so `beginListening` never runs: reads the screen and
    /// warms the model connections now, beside the microphone, so a plan can start while the person still talks.
    ///
    /// Returns at once. `handsOverPartials`: the panel calls `speculate(partial:)` itself (held shortcut).
    public func beginPanelSpeech(handsOverPartials: Bool) {
        guard !hasStopped else { return }
        isPanelListening = true
        guard panelSpeech == nil else { return }
        panelSpeechWasCancelled = false
        endVerification()
        var speech = PanelSpeech(handsOverPartials: handsOverPartials, hasScreen: activeTurnTask != nil)
        let id = speech.id
        let router = dependencies.router
        let observer = dependencies.observer
        speech.preparation = Task { [weak self] in
            // On as the capsule opens, so it is ready by the time the person stops talking.
            await observer.beginActiveObservation()
            guard !Task.isCancelled else {
                await self?.endObservationIfIdle()
                return
            }
            async let connections: Void = router.warmUp()
            await self?.readScreenForPanelSpeech(id)
            await connections
        }
        panelSpeech = speech
    }

    /// The panel closed or turned into the typing field before the speech became a request: the screen reading and
    /// the model call started for it end now.
    public func cancelPanelSpeech() async {
        let speech = panelSpeech
        panelSpeech = nil
        isPanelListening = false
        panelSpeechWasCancelled = true
        speech?.preparation?.cancel()
        speech?.resuming?.cancel()
        speech?.pause?.cancel()
        pendingPreparedRoute = nil
        await dependencies.router.cancelSpeculation()
        await endObservationIfIdle()
    }

    private func endObservationIfIdle() async {
        guard activeTurnTask == nil, panelSpeech == nil else { return }
        await dependencies.observer.endActiveObservation()
    }

    /// The screen read as the panel opened is old by the end of the phrase. It is read again when the words stop changing,
    /// at most twice a phrase, so that the request finds it read instead of waiting for it.
    private func readScreenAtThePause(after transcript: Transcript) {
        guard let speech = panelSpeech, speech.hasScreen, activeTurnTask == nil, !transcript.isFinal else { return }
        speech.pause?.cancel()
        panelSpeech?.pause = nil
        guard speech.readings < Self.readingsPerPhrase, speech.readText != transcript.text else { return }
        let id = speech.id
        let ready = timeSource.now().advanced(by: transcript.endsSegment ? .zero : Self.speechPause)
        panelSpeech?.pause = Task { [weak self, timeSource] in
            if !transcript.endsSegment { guard (try? await timeSource.sleep(ready)) != nil else { return } }
            guard !Task.isCancelled else { return }
            await self?.readScreen(forSpeech: id, saying: transcript.text)
        }
    }

    private func readScreen(forSpeech id: UUID, saying text: String) async {
        guard panelSpeech?.id == id, activeTurnTask == nil, panelSpeech?.readText != text else { return }
        // Counted before the wait, so that a second one never starts beside it.
        panelSpeech?.readings += 1
        panelSpeech?.readText = text
        guard await !dependencies.observer.readWhileSpeaking(), panelSpeech?.id == id else { return }
        panelSpeech?.readings -= 1
    }

    /// The phrase became a request: the next one in the same panel counts from zero.
    private func endPhrase() {
        guard let speech = panelSpeech else { return }
        speech.pause?.cancel()
        let now = ProcessCPU.milliseconds()
        diagnose("speech readings=\(speech.readings) cpuMs=\(now - speech.cpuAtStart)")
        panelSpeech?.pause = nil
        panelSpeech?.readings = 0
        panelSpeech?.readText = nil
        panelSpeech?.cpuAtStart = now
    }

    private func readScreenForPanelSpeech(_ id: UUID) async {
        guard let observation = try? await currentObservationForLoop(), !Task.isCancelled,
              panelSpeech?.id == id, activeTurnTask == nil else { return }
        currentObservation = observation
        panelSpeech?.hasScreen = true
        guard let waiting = panelSpeech?.waiting else { return }
        let resuming = Task { await self.prepareRoute(forPartial: waiting) }
        panelSpeech?.resuming = resuming
        await resuming.value
        if panelSpeech?.id == id { panelSpeech?.resuming = nil }
    }

    /// Handles a partial or final transcript without blocking the caller for the whole turn.
    ///
    /// - Partials trigger router speculation only (never execute actions).
    /// - Finals during a pending confirmation are checked for yes/no before barge-in.
    /// - Finals during an active turn (without yes/no confirmation) barge in by cancelling the previous turn.
    public func handleTranscript(_ transcript: Transcript) async {
        if !transcript.isFinal, transcript.text.contains(where: \.isLetter) { speechStart.heardWords(at: timeSource.now()) }
        let saidSince = transcript.isFinal ? speechStart.end() : nil
        await processIncomingTranscript(transcript, awaitCompletion: false, saidSince: saidSince)
    }

    /// The words heard so far ended in a request that came here by another way (`runTurn`).
    public func endUtterance() {
        _ = speechStart.end()
        // The shortcut came up over a question a clause of it already raised: the answer gets a microphone now.
        isPanelListening = false
        listenForAnswer()
    }

    /// Runs a finalized transcript to completion as a managed root turn task.
    ///
    /// Convenient for text triggers and deterministic tests. `createdItemApplication`: the app in which a new
    /// note, window or tab of this same request was already created while the person spoke (live speech). The
    /// rest of the request may then be written straight into it, as when the turn's own Cmd+N ran.
    public func runTurn(transcript: Transcript, createdItemApplication: AppRef? = nil) async {
        await processIncomingTranscript(transcript, awaitCompletion: true, createdItemApplication: createdItemApplication)
    }

    /// A clause said while the shortcut is still held, as a turn of its own. A plan drafted from what was said so far is
    /// for the final alone: the clause makes its own, and the draft ends here.
    public func runClauseTurn(transcript: Transcript) async {
        pendingPreparedRoute = nil
        await processIncomingTranscript(transcript, awaitCompletion: true)
    }

    /// Immediately cancels the active turn root task, transitions to `.interrupted`,
    /// holds that state for `interruptedDisplayDuration` (~1.5 s), then transitions to `.idle`.
    ///
    /// `keepsMicrophone`: the person is still holding the shortcut and talking (a stop said in the middle of a held
    /// request). The microphone and the recognizer belong to that hold, so they stay open; only the turn stops.
    public func interrupt(source: InterruptSource, keepsMicrophone: Bool = false) async {
        endVerification()
        guard isInterruptibleState || activeTurnTask != nil else { return }
        // Idempotency under concurrency: the first interrupt marks the bumped generation
        // synchronously (below, before any await), so a duplicate that enters during the
        // first one's teardown awaits returns here instead of publishing a second event.
        guard lastInterruptedGeneration != activeTurnGeneration else { return }

        // Interrupt fences off detached terminal cleanups still in flight (L-R5-3).
        invalidateTerminalCleanups()

        if activeTurnTask != nil || state == .thinking || state == .acting || state == .awaitingConfirmation {
            panelSpeech?.stoppedWork = true
        }

        let wasActive = activeTurnTask != nil
            || state == .listening
            || state == .thinking
            || state == .acting
            || state == .awaitingConfirmation
        let closesStopListener = continuousRun != nil

        interruptedResetTask?.cancel()
        interruptedResetTask = nil
        warmUpTask?.cancel()
        warmUpTask = nil

        activeTurnGeneration &+= 1
        endVerification()
        lastInterruptedGeneration = activeTurnGeneration
        // A plan drafted for a request that stops here is never used; without waiting for its end.
        pendingPreparedRoute = nil
        Task { [router = dependencies.router] in await router.cancelSpeculation() }
        let capturedTurnID = activeTurnID
        let taskToCancel = activeTurnTask
        activeTurnTask = nil

        resolvePendingConfirmation(.cancelled)
        taskToCancel?.cancel()
        // The stop-only microphone closes with the loop, before anything else may open the microphone.
        if closesStopListener { await dependencies.stopListener?.close() }
        await endListeningForStop()

        // Detached observer teardown with the 100 ms budget: a non-cooperative observer must
        // not hold the interrupt path hostage after state is published (L-R5-3). The token is
        // the one minted by `invalidateTerminalCleanups` above, so this cleanup is the current
        // one until the next turn/interrupt fences it off.
        launchDetachedObserverTeardown(token: terminalCleanupToken)

        // Emit the terminal timing marker before the first teardown await. The cancelled child
        // may otherwise finish first and clear the active clock, which would drop turnFinished.
        if let capturedTurnID {
            await emitTiming(stage: .turnFinished, turnID: capturedTurnID, detail: "interrupted:\(source.rawValue)")
        }

        diagnose("interrupted source=\(source.rawValue) reason=\(wasActive ? "duringTurn" : "idle")")
        // Publish interruption and switch state before awaiting slow teardown so UI reflects it immediately.
        await dependencies.eventBus.publish(.interrupted(source))
        await transition(to: .interrupted, detail: Self.interruptDetail(for: source))

        let stopVoiceTask = Task {
            await self.dependencies.voice.stopSpeaking()
        }
        if !keepsMicrophone, state == .listening || wasActive {
            await dependencies.voice.stopListening()
        }
        if let taskToCancel {
            await taskToCancel.value
        }
        await stopVoiceTask.value

        if activeTurnID == capturedTurnID {
            activeTurnID = nil
            activeTurnClock = nil
        }

        scheduleInterruptedReset()
    }

    /// Exposed for `InputDriver.userActivity` consumers and unit tests.
    public func handleUserInputEvent(_ event: UserInputEvent) async {
        // Always track Escape presses so Esc×2 stays accurate across rapid transitions.
        if case .escapePressed = event {
            // A continuous loop stops on the first Esc: it only repeats a step the person asked for, and stopping
            // it is always safe.
            if continuousRun != nil, activeTurnTask != nil {
                _ = interruptDetector.consume(event)
                await interrupt(source: .escapeKey)
                return
            }
            guard let source = interruptDetector.consume(event) else {
                await showEscapeAgainHint()
                return
            }
            guard isInterruptibleState else { return }
            await interrupt(source: source)
            return
        }

        guard state == .acting, let source = interruptDetector.consume(event) else { return }
        await interrupt(source: source)
    }

    /// Handles a fatal listening failure from `VoiceIO.errors` (microphone/STT died
    /// mid-listen). Publishes `.failure` and moves to `.error` through the same
    /// `publishFailure` path as turn failures; stale errors arriving after a newer
    /// turn opened are dropped by the generation fence captured at delivery time.
    public func handleVoiceFailure(_ error: VersaillesError) async {
        let generation = activeTurnGeneration
        guard !expiredTurnGenerations.contains(generation) else { return }
        await publishFailure(error, detail: appText("A escuta foi interrompida.", "Listening was interrupted."), expectedGeneration: generation)
    }

    /// Handles a `VoiceEvent` produced by `VoiceIO`.
    public func handleVoiceEvent(_ event: VoiceEvent) async {
        switch event {
        case let .transcript(transcript):
            await handleTranscript(transcript)
        case .endpointReached:
            await emitSpeechEndedOnce(detail: "endpoint")
        case .bargeInDetected:
            // While confirmation is pending, do not cancel on energy alone: wait for the transcript
            // so "sim"/"não" can resolve the confirmation instead of aborting the turn.
            if pendingConfirmation != nil {
                await dependencies.voice.stopSpeaking()
                return
            }
            if activeTurnTask != nil || state == .acting || state == .thinking {
                await interrupt(source: .voice)
            } else {
                await dependencies.voice.stopSpeaking()
            }
        case .userSpeechStarted:
            speechStart.heardVoice(at: timeSource.now())
        case .speechStarted, .speechFinished:
            break
        }
    }

    /// Returns whether an action step is currently executing (useful for concurrency invariants).
    public var isCurrentlyExecutingStep: Bool {
        isExecutingStep
    }

    /// Returns whether a confirmation request is currently pending.
    public var hasPendingConfirmation: Bool {
        pendingConfirmation != nil
    }

    /// The question on the screen, for whoever takes a moment to read an answer to it (``handleAnswer(_:to:)``).
    public var pendingQuestion: UUID? { pendingConfirmation?.id }

    /// What is said now answers something: a confirmation, or the model's question that ended the turn before.
    public var isAsking: Bool {
        pendingConfirmation != nil || openQuestion.map { timeSource.now() < $0.expiresAt } == true
            || dependencies.recentRequest.question(now: timeSource.now()) != nil
    }

    /// Who the safety gate takes a request for. One that answers a question is made by two voices, who asked and who answers,
    /// and the less trusted counts: asking in two goes is never easier than asking at once.
    private static func whoCounts(_ speaker: RequestSpeaker, answering question: OpenQuestion?, _ whichOne: ItemAnswered?) -> RequestSpeaker {
        whichOne?.speaker(speaker) ?? question.map { speaker.lessTrusted($0.speaker) } ?? speaker
    }

    /// "Para" said where nothing of it reaches a turn: the question ends all the same.
    public func dropWhichOne() { _ = dependencies.recentRequest.takeQuestion(now: timeSource.now(), wasOpen: true) }

    /// What `transcript` says to "Which one: …?", when that is what it does. The question is over either way: what is not
    /// understood is a request like any other, and is not asked about again. Over sound, only words measured as somebody's
    /// in the room answer.
    private func answerToWhichOne(_ transcript: Transcript) -> ItemAnswered? {
        guard transcript.measured != .loudspeaker else { return nil }
        let isOpen = transcript.origin == .openMicrophone
        guard let question = dependencies.recentRequest.takeQuestion(now: timeSource.now(), wasOpen: isOpen), pendingConfirmation == nil,
              !isOpen || transcript.isDeliberate || transcript.measured?.isSomebodyNear == true
                || transcript.conversation == nil && transcript.soundWhileSaid == false,
              let reply = question.reply(to: transcript.text, isOpen: isOpen),
              // "Para tudo" takes the request back by stopping, as with no question.
              reply != .refuses || !Self.isImmediateStopCommand(normalized: TextNormalizer.normalize(transcript.text)) else { return nil }
        diagnose("which one answered refused=\(reply == .refuses)")
        return ItemAnswered(question: question, reply: reply, heard: transcript)
    }

    /// Words said to the question `id`. It may be gone when they get here: an answer is then nobody's, and no request.
    public func handleAnswer(_ transcript: Transcript, to id: UUID) async {
        guard pendingConfirmation?.id == id || !ConfirmationMatcher.isAnswer(transcript.text)
            || StopPhrases.stopsTheAssistant(transcript.text) else {
            return diagnose("confirmation answer ignored reason=theQuestionIsGone")
        }
        await handleTranscript(transcript)
    }

    /// Resolves the currently pending confirmation from a physical/UI action if one is active.
    public func resolveConfirmation(id: UUID, approved: Bool) {
        guard pendingConfirmation?.id == id else { return }
        resolvePendingConfirmation(approved ? .approved : .declined)
    }

    // MARK: - Turn Dispatch

    /// The first Esc while a request runs (thinking or acting): the pill says, for the Esc×2 window, that a second
    /// Esc stops it, then gets its own words back unless the state moved on meanwhile.
    private func showEscapeAgainHint() async {
        await drawing?.value
        guard activeTurnTask != nil, state == .thinking || state == .acting else { return }
        let hintState = state
        let sequence = stateSequence
        let previous = lastOverlayDetail
        diagnose("escape hint shown state=\(hintState.rawValue)")
        await dependencies.overlay.show(state: hintState, detail: SpokenMessages.pressEscapeAgainToStop())
        escapeHintTask?.cancel()
        let clock = timeSource
        let deadline = clock.now().advanced(by: configuration.doubleEscapeWindow)
        escapeHintTask = Task { [weak self] in
            do { try await clock.sleep(deadline) } catch { return }
            guard !Task.isCancelled else { return }
            await self?.endEscapeAgainHint(state: hintState, sequence: sequence, previous: previous)
        }
    }

    private func endEscapeAgainHint(state hintState: AgentState, sequence: UInt64, previous: String?) async {
        await drawing?.value
        guard state == hintState, stateSequence == sequence else { return }
        await dependencies.overlay.show(state: hintState, detail: previous)
    }

    private var isInterruptibleState: Bool {
        switch state {
        case .listening, .thinking, .acting, .awaitingConfirmation:
            return true
        case .idle, .interrupted, .error:
            return false
        }
    }

    /// Something of the assistant is under way, or was just stopped: a stop is for it, never for a player.
    private var isAtWork: Bool { hasWorkToStop || state == .interrupted }

    /// Something runs, a question waits, or this same speech just stopped something. Shown as stopped is not enough: a
    /// pause after "cancela" shows it with nothing stopped, and "a reunião das três" may still come.
    private var hasWorkToStop: Bool {
        activeTurnTask != nil || continuousRun != nil || pendingConfirmation != nil
            || state == .thinking || state == .acting || state == .awaitingConfirmation
            || openQuestion.map { timeSource.now() < $0.expiresAt } == true
            || panelSpeech?.stoppedWork == true
    }

    /// Read from the journal, which every session of the app writes: the "pare" usually comes in a new one.
    private func justActed() async -> Bool {
        guard let last = await dependencies.journal.entries().last else { return false }
        return Date().timeIntervalSince(last.recordedAt) <= configuration.stopAfterStepWindow
    }

    /// A request that starts no turn still ends: whoever waits for the session to come to rest is told (the test
    /// mode sat for 45 s on a "pausa" that published no state at all, 21/12/2026).
    private func endRequestWithNothingToDo() async {
        endVerification()
        guard state == .idle else {
            await transition(to: .idle, detail: nil)
            return
        }
        await dependencies.eventBus.publish(.stateChanged(.idle))
    }

    /// "pausa" alone with nothing of the assistant running: the player on screen, or the system's media key, when
    /// there is a sign that something plays; otherwise nothing at all. No model is asked.
    private func pausePlayer(
        turnID: UUID, turnDeadline: ContinuousClock.Instant, executedSteps: inout Int, generation: UInt64
    ) async {
        await dependencies.router.cancelSpeculation()
        await dependencies.voice.stopSpeaking()
        if state == .listening { await dependencies.voice.stopListening() }
        let observation = try? await screenForNewRequest().update
        let playing = await dependencies.mediaPlayback?.isAudioPlaying()
        guard canContinueGeneration(generation) else { return }
        if let observation { currentObservation = observation }
        var steps: [Action] = []
        if ScreenIntentResolver.somethingIsPlaying(on: observation?.snapshot, audioPlaying: playing),
           case let .actions(actions) = ScreenIntentResolver().resolve(
               .media(.pause), on: observation?.snapshot, audioPlaying: playing) {
            steps = actions
        }
        var detail = "stopped"
        if !steps.isEmpty {
            await transition(to: .thinking, detail: nil, expectedGeneration: generation)
            detail = "done"
        }
        for action in steps {
            var step = ActionStep(
                id: UUID(), action: action, origin: .fastPath,
                provenance: TurnRouterEngine.provenance(
                    for: action, snapshot: observation?.snapshot, snapshotGeneration: observation?.generation))
            step.movesThePlayer = ScreenIntentResolver.movesThePlayer(action, for: .media(.pause), on: observation?.snapshot)
            let result = await runSingleStep(
                step, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation)
            guard case .continueTurn = result else {
                detail = "stopped"
                if case let .failure(_, userMessage, _, _) = result {
                    detail = "failed"
                    await presentFailure(userMessage, generation: generation)
                }
                break
            }
        }
        guard canContinueGeneration(generation) else { return }
        launchDetachedTeardownIfActive(generation: generation)
        await emitTiming(stage: .turnFinished, turnID: turnID, detail: detail)
        if state == .idle {
            await endRequestWithNothingToDo()
        } else {
            await transition(to: .idle, detail: nil, expectedGeneration: generation)
        }
    }

    private func storeWarmUpObservation(_ observation: ObservationUpdate, for turnID: UUID) {
        guard activeTurnID == turnID, currentObservation == nil else { return }
        currentObservation = observation
    }

    private func processIncomingTranscript(
        _ transcript: Transcript, awaitCompletion: Bool, createdItemApplication: AppRef? = nil,
        saidSince: ContinuousClock.Instant? = nil
    ) async {
        if !transcript.isFinal {
            // The draft starts from the words the final will be read as.
            let isAnswer = pendingConfirmation != nil || openQuestion != nil
            await handlePartialTranscript(isAnswer ? transcript : FastPathEngine().restored(transcript))
            return
        }

        finalTranscriptsReceived += 1
        ownSpeech = UUID()
        currentMentionedApplications = transcript.mentionedApplications
        let pendingSpeculation = self.pendingPreparedRoute
        self.pendingPreparedRoute = nil

        // "Versailles recebeu dez milhões de visitantes": the name was only the subject, and nothing is asked.
        if transcript.origin == .wakePhrase, CalledByName.tellsAboutTheName(transcript.text) {
            diagnose("set aside reason=aboutTheName")
            await dependencies.router.cancelSpeculation()
            if activeTurnTask == nil, pendingConfirmation == nil { await endRequestWithNothingToDo() }
            return
        }

        let whichOne = answerToWhichOne(transcript)

        // Stop and exact confirmation replies are handled before turn startup. The transcript
        // event is published in these branches here; for a new turn it is published inside the
        // managed turn task, after `activeTurnTask` has already been registered.
        let normalized = TextNormalizer.normalize(transcript.text)

        // 0. A stop with nothing of the assistant running has nothing to stop: "pausa", "para" or "pare" alone
        // pause what is playing (a turn of its own, below), and any other ends right here.
        var pausesPlayer = false
        // Read once: with something running or a question on the screen, "cancela" stops whatever comes after it.
        let stops = StopPhrases.isStop(normalized: normalized, config: .default, isAtWork: hasWorkToStop)
        if stops, !isAtWork, whichOne == nil {
            var isBare = StopPhrases.isBarePause(normalized: normalized, config: .default)
            // "pare" just after the assistant's last step is for the assistant, which already finished: the key
            // toggles, and would start what the person wants stopped.
            if isBare, StopPhrases.isBareAssistantStop(normalized: normalized, config: .default),
               await justActed() {
                isBare = false
            }
            if state == .idle || state == .error {
                guard isBare else {
                    openQuestion = nil
                    await dependencies.eventBus.publish(.transcript(transcript))
                    await endRequestWithNothingToDo()
                    return
                }
                pausesPlayer = true
            } else if isBare, state == .listening {
                // Its own microphone heard the word: a player to pause, or else the listening is what stops.
                let playing = await dependencies.mediaPlayback?.isAudioPlaying()
                pausesPlayer = !isAtWork && ScreenIntentResolver.somethingIsPlaying(
                    on: currentObservation?.snapshot, audioPlaying: playing)
            }
        }

        // A sentence of a video that starts as a stop does ("espera que eu vou te mostrar") stops nothing.
        let isBareStop = StopPhrases.stopsTheAssistant(transcript.text)
        if transcript.measured == .loudspeaker, !isBareStop, stops {
            diagnose("stop ignored reason=loudspeaker")
            return
        }

        // 1. Unambiguous stop commands ("para", "pare", "interrompe", "stop", "halt", "abort")
        // always interrupt immediately, even while confirmation is pending: there, a longer one that a video may have said
        // does not.
        var stopsNow = !pausesPlayer && whichOne == nil && Self.isImmediateStopCommand(normalized: normalized)
        if stopsNow, !isBareStop, pendingConfirmation != nil { stopsNow = await !mayBeThisMacsOwnSound(transcript) }
        if stopsNow {
            openQuestion = nil
            await dependencies.eventBus.publish(.transcript(transcript))
            if isInterruptibleState || activeTurnTask != nil {
                await interrupt(source: .voice, keepsMicrophone: transcript.providerID == LiveSpeechCoordinator.clauseProviderID)
            } else if state == .idle {
                await endRequestWithNothingToDo()
            }
            return
        }

        // 2. Check pending confirmation rule ("sim"/"não") BEFORE treating a final utterance as barge-in.
        if let pending = pendingConfirmation {
            var transcript = transcript
            // Said with the name, in a microphone that heard the name too: the rest is the answer.
            if transcript.origin == .openMicrophone,
               let words = WakePhraseDetector(settings: .load()).wordsAfterTheName(in: transcript.text), ConfirmationMatcher.isAnswer(words) {
                transcript.text = words
                transcript.origin = .wakePhrase
            }
            let classification = ConfirmationMatcher.classify(
                transcript.text,
                evaluation: pending.evaluation,
                voiceAllowed: pending.voiceAllowed,
                expectedTerms: pending.expectedTerms
            )
            if classification == .approve || classification == .reject, transcript.origin != .shortcut, transcript.origin != .typed,
               isOwnVoice(transcript.text, began: saidSince, over: pending) {
                diagnose("confirmation answer ignored reason=ownVoice")
                return
            }
            // What this Mac said answers nothing, not even no.
            if transcript.measured == .loudspeaker {
                diagnose("confirmation answer ignored reason=loudspeaker")
                return
            }
            // A request that a video may have made does not take the place of the question.
            if classification == .bargeIn, await mayBeThisMacsOwnSound(transcript) {
                diagnose("confirmation answer ignored reason=soundPlaying")
                return
            }
            // With the shortcut held, the question is the one there was when it went down (`answer(_:to:)`).
            if classification == .approve, transcript.origin != .shortcut, transcript.origin != .typed,
               let saidSince, saidSince < pending.since {
                await sayHowToAnswer(pending.id, reason: "saidBeforeTheQuestion")
                return
            }
            if classification == .approve, let missing = await missing(transcript, pending) {
                await sayHowToAnswer(pending.id, reason: missing.rawValue)
                return
            }
            guard pendingConfirmation?.id == pending.id else { return }
            switch classification {
            case .approve:
                await dependencies.eventBus.publish(.transcript(transcript))
                resolvePendingConfirmation(.approved)
                return
            case .reject:
                await dependencies.eventBus.publish(.transcript(transcript))
                resolvePendingConfirmation(.declined)
                return
            case .nonAuthorizingAffirmative:
                // Never barge in on an affirmative that policy refuses to accept via voice.
                await dependencies.eventBus.publish(.transcript(transcript))
                await sayHowToAnswer(pending.id, reason: "notByVoice")
                return
            case .bargeIn:
                // Compound or unrelated text counts as "não" for the pending action and then
                // starts a fresh turn with that same sentence. Record the decline before the
                // generation bump below: once the new turn owns the generation, the old turn's
                // post-confirmation guard returns `.stopTurnInterrupted` ahead of the journal
                // record and the decline would be lost.
                let declinedStep = pending.request.step
                resolvePendingConfirmation(.declined)
                await dependencies.journal.record(
                    step: declinedStep,
                    outcome: .skipped(reason: "confirmation declined"),
                    duration: .zero,
                    effectApplied: false
                )
                await dependencies.eventBus.publish(
                    .stepFinished(declinedStep, .skipped(reason: "confirmation declined"))
                )
            }
        }

        // 3. Remaining stop phrases (e.g. "cancela", "pode parar") interrupt when no confirmation is pending.
        // Said to the model's question, "cancela" and "espera" drop the request: the turn says so and ends.
        let continuedQuestion = openQuestion.flatMap { timeSource.now() < $0.expiresAt ? $0 : nil }
        let refusesQuestion = continuedQuestion != nil && RequestRefusal.dropsRequest(transcript.text)
        if !pausesPlayer, !refusesQuestion, whichOne == nil, stops {
            openQuestion = nil
            await dependencies.eventBus.publish(.transcript(transcript))
            if isInterruptibleState || activeTurnTask != nil {
                await interrupt(source: .voice, keepsMicrophone: transcript.providerID == LiveSpeechCoordinator.clauseProviderID)
            } else if state == .idle {
                await endRequestWithNothingToDo()
            }
            return
        }

        // M17: a request right after the model's question is its answer; the turn goes on with what was asked.
        openQuestion = nil

        // "Resumo que está escrito aqui": from here on, the model and the safety gate read it as it was said. The answer to a
        // question stays as it was heard.
        let goesOn = continuedQuestion == nil && !pausesPlayer && whichOne == nil
            && dependencies.recentRequest.conversation.mayAnswer(transcript.text, locale: transcript.locale, now: timeSource.now())
        let heard = continuedQuestion == nil && !goesOn && whichOne == nil
            ? FastPathEngine().restored(transcript, inABrowser: applicationResolver?.isBrowserInFront()) : transcript
        // "mais 10" right after a skip: from here on, the request is the whole one it stands for.
        let transcript = whichOne?.transcript ?? (continuedQuestion != nil || pausesPlayer || goesOn ? heard : FastPathEngine().wholeRequest(
            heard, after: dependencies.recentRequest.line(now: timeSource.now())) ?? heard)

        // Only a new turn replaces the person's request: a "sim"/"não" to a confirmation, or a stop, is not a
        // request, and the turn's next steps keep being judged with the original words (rodada 4).
        // Every earlier answer goes with it: a "não" said two questions ago still takes the request back.
        currentRequestText = continuedQuestion.map { asked in
            ([asked.request] + asked.exchanges.map(\.answer) + [transcript.text]).joined(separator: "\n")
        } ?? transcript.text
        // Until the turn reads whether this Mac plays sound, a call by name is judged as if it did.
        currentSpeaker = Self.whoCounts(transcript.speaker(soundPlaying: nil), answering: continuedQuestion, whichOne)
        // A new request starts a new reading: the previous turn's page score does not carry over here (the
        // gate's taint tracker keeps the session-wide record).
        turnScreenInstructionScore = 0
        scoredObservationKey = nil

        // 4. Barge-in/new turn. Register `activeTurnTask` before the first await in this path.
        // The new root task itself cancels and waits for the previous root, preserving strict
        // serial execution without reopening the startup race. Opening the new turn fences off
        // any detached terminal cleanup still in flight from the previous turn (L-R5-3).
        invalidateTerminalCleanups()
        interruptedResetTask?.cancel()
        interruptedResetTask = nil
        warmUpTask?.cancel()
        warmUpTask = nil

        activeTurnGeneration &+= 1
        let generation = activeTurnGeneration
        let previousTurnTask = activeTurnTask
        // Reuse the speculative clock only when there is no prior root turn. During barge-in
        // the existing clock belongs to the turn being cancelled and must never be recycled.
        let reusesSpeculativeClock = previousTurnTask == nil
        let turnID = reusesSpeculativeClock ? (activeTurnID ?? UUID()) : UUID()
        let clock = reusesSpeculativeClock
            ? (activeTurnClock ?? TurnClock(turnID: turnID, startedAt: ContinuousClock().now))
            : TurnClock(turnID: turnID, startedAt: ContinuousClock().now)
        activeTurnID = turnID
        var updatedClock = clock
        if updatedClock.speechEndedAt == nil {
            updatedClock.speechEndedAt = ContinuousClock().now
        }
        activeTurnClock = updatedClock
        latestPartialText = nil

        // Reuse only on exact final identity (RT3b-aligned): a partial that is merely a
        // prefix of a longer final must re-route, so newly spoken words are never dropped.
        // A draft made before part of the request ran would do that part again.
        let preparedRoute = continuedQuestion != nil || whichOne != nil || transcript.continuesLastAction ? nil : pendingSpeculation.flatMap { pending in
            Self.preparedRoute(pending, appliesToFinalTranscript: transcript.text) ? pending.route : nil
        }
        let publishesBargeInInterruption = previousTurnTask != nil
        let turnTask = Task { [weak self] in
            guard let self else { return }
            await self.executeTurn(
                transcript: transcript,
                heard: heard,
                turnID: turnID,
                generation: generation,
                previousTurnTask: previousTurnTask,
                publishesBargeInInterruption: publishesBargeInInterruption,
                preparedRoute: preparedRoute,
                createdItemApplication: createdItemApplication,
                continuedQuestion: continuedQuestion,
                whichOne: whichOne,
                pausesPlayer: pausesPlayer
            )
        }
        activeTurnTask = turnTask

        if awaitCompletion {
            await turnTask.value
        }
    }

    /// What a yes that does not count is short of.
    private enum MissingProof: String {
        case notKnownToBeThePerson
        /// Said with the name before it, it would count.
        case theName
    }

    /// What a yes in `transcript` lacks to answer `pending` (`SpokenApproval`), if anything. The transcript knows what was
    /// heard while its words were said; when nobody watched, the question did.
    private func missing(_ transcript: Transcript, _ pending: PendingConfirmation) async -> MissingProof? {
        if transcript.origin == .shortcut || transcript.origin == .typed { return nil }
        // Who measured the words when they were heard knows best; only words nobody measured are measured here.
        var measured = transcript.measured
        if measured == nil {
            let quiet: Bool = switch (transcript.conversation, transcript.soundWhileSaid) {
            case (.silence, _), (nil, false): true
            case (.playing, _), (nil, true): false
            case (nil, nil): await pending.quiet?.wasQuiet() ?? false
            }
            measured = quiet ? .silence : await measure(transcript.text, transcript.wordTimes)
        }
        return missing(transcript.origin, transcript.text, measured: measured, pending)
    }

    private func missing(_ origin: RequestOrigin, _ words: String, measured: MeasuredVoice?, _ pending: PendingConfirmation) -> MissingProof? {
        func counts(_ origin: RequestOrigin) -> Bool {
            SpokenApproval.counts(origin, inSilence: measured == .silence, inTheRoom: measured == .room, requestedBy: currentSpeaker,
                                  evaluation: pending.evaluation, words: words)
        }
        if counts(origin) { return nil }
        return pending.evaluation?.voiceApproval == .byName && counts(.wakePhrase) ? .theName : .notKnownToBeThePerson
    }

    /// An output left open that plays nothing, as a paused video's, is silence.
    private func measure(_ words: String, _ times: [UInt64]?) async -> MeasuredVoice? {
        guard let times, !times.isEmpty else { return nil }
        return await dependencies.measureVoice?(words, times)
    }

    /// The loudspeaker's last word is still in the room this long after it.
    private static let echoTail: Duration = .milliseconds(500)

    /// Whether an answer may be the assistant's own voice: the question it reads out has these very words, and it was
    /// not over when they began.
    private func isOwnVoice(_ words: String, began: ContinuousClock.Instant?, over pending: PendingConfirmation) -> Bool {
        guard let aloud = pending.aloud else { return false }
        if let end = pending.aloudUntil, let began, began >= end + Self.echoTail { return false }
        func spaced(_ text: String) -> String { " " + WakeText.tokens(in: text).map(\.normalized).joined(separator: " ") + " " }
        return spaced(aloud).contains(spaced(words))
    }

    private func questionWasRead(_ id: UUID) {
        guard pendingConfirmation?.id == id else { return }
        pendingConfirmation?.aloudUntil = timeSource.now()
    }

    /// The question says what answers it by voice: the word, alone or after the name, once a microphone hears it and only if a
    /// yes could count; or the shortcut.
    private func inviteSpokenAnswer(to id: UUID) async {
        guard let pending = pendingConfirmation, pending.id == id, turnRequest?.transcript.origin != .typed else { return }
        let needed = SpokenApproval.needed(pending.evaluation, voiceAllowed: pending.voiceAllowed)
        guard needed >= .byName else { return await inviteTheShortcut(to: id) }
        let hears: Bool
        if turnRequest?.transcript.conversation != nil || voiceMonitorTask != nil {
            hears = true
        } else if requestStop != nil {
            hears = await dependencies.stopListener?.isListening == true
        } else {
            hears = false
        }
        guard hears else { return }
        // A request made over sound is not approved in silence (`SpokenApproval.counts`).
        if currentSpeaker == .loudspeaker, await dependencies.mediaPlayback?.isAnySoundPlaying() == false {
            return await inviteTheShortcut(to: id)
        }
        guard pendingConfirmation?.id == id else { return }
        await dependencies.overlay.inviteSpokenAnswer(SpokenMessages.answerByVoice(after: needed == .alone ? nil : calledName), to: id)
    }

    /// Nothing is said when no shortcut can be held, or when only the button answers.
    private func inviteTheShortcut(to id: UUID) async {
        guard pendingConfirmation?.id == id else { return }
        let text = configuration.answerShortcut.flatMap { shortcut in
            wordsWithTheShortcut().map { SpokenMessages.answerWithTheShortcut(shortcut, saying: $0) }
        }
        if let text { await dependencies.overlay.inviteSpokenAnswer(text, to: id) }
    }

    /// The name the person chose to call by.
    private var calledName: String { WakeSettings.load().phrases.first ?? "Versailles" }

    /// A yes that does not count leaves the question where it is; the pill says, once, what answers it.
    private func sayHowToAnswer(_ id: UUID, reason: String) async {
        diagnose("confirmation answer ignored reason=\(reason)")
        guard pendingConfirmation?.id == id, pendingConfirmation?.gaveHint == false else { return }
        pendingConfirmation?.gaveHint = true
        await dependencies.overlay.showConfirmationHint(
            reason == MissingProof.theName.rawValue ? SpokenMessages.howToConfirm(calling: calledName)
                : SpokenMessages.howToConfirm(shortcut: configuration.answerShortcut, saying: wordsWithTheShortcut()))
    }

    private func wordsWithTheShortcut() -> String? {
        pendingConfirmation.flatMap {
            SpokenApproval.example(evaluation: $0.evaluation, voiceAllowed: $0.voiceAllowed, terms: $0.expectedTerms,
                                   portuguese: SpokenMessages.isPortuguese(Locale.preferredLanguages))
        }
    }

    // MARK: - Answer with the shortcut held

    /// The shortcut went down over a question: every other microphone of the session closes, and the assistant stops
    /// reading the question aloud. Nothing is cancelled. Returns the question being answered, nil when none waits, or when
    /// it is not `expected`.
    public func beginHeldAnswer(for expected: UUID? = nil) async -> UUID? {
        guard let id = pendingConfirmation?.id, endedQuestion?.id != id, expected == nil || expected == id else { return nil }
        pendingConfirmation?.gaveHint = false
        isAnsweringHeld = true
        if let requestStop, requestStop.activity == .request { stopListeningPaused = (requestStop.transcript, requestStop.generation) }
        await dependencies.voice.stopSpeaking()
        await endListeningForStop(leavingItFor: .heldAnswer)
        await dependencies.voice.stopListening()
        return id
    }

    /// The words said with the shortcut held, for the question that was on the screen when it went down and for no other.
    /// Words that are no answer are left to whoever asked: the question stays until they run as a request.
    public func answer(_ transcript: Transcript, to id: UUID) async -> HeldAnswerEnding {
        let said = transcript.text.contains { $0.isLetter || $0.isNumber }
        let isAsked = pendingConfirmation?.id == id && endedQuestion?.id != id
        let stops = StopPhrases.isStop(normalized: TextNormalizer.normalize(transcript.text), config: .default, isAtWork: isAsked)
        if let pending = pendingConfirmation, isAsked {
            guard said else {
                await sayHowToAnswer(id, reason: "noWords")
                return .taken
            }
            let reading = ConfirmationMatcher.classify(transcript.text, evaluation: pending.evaluation,
                                                       voiceAllowed: pending.voiceAllowed, expectedTerms: pending.expectedTerms)
            guard stops || reading != .bargeIn else { return .request }
            await processIncomingTranscript(transcript, awaitCompletion: false)
            return .taken
        }
        guard questionExpired(id) else { return .closed }
        return !said || stops || ConfirmationMatcher.isAnswer(transcript.text) ? .expired : .request
    }

    /// Whether the question ended because nobody answered in time.
    public func questionExpired(_ id: UUID) -> Bool {
        guard let endedQuestion else { return false }
        return endedQuestion.id == id && endedQuestion.outcome == .expired
    }

    /// The microphone of the answer is closed: a request that goes on listens for "pare" again, and a question that is
    /// still there for its answer.
    public func endHeldAnswer() {
        isAnsweringHeld = false
        // What was said with it down and did not count then is not an answer said without it either.
        pendingConfirmation?.since = timeSource.now()
        defer { listenForAnswer() }
        guard let paused = stopListeningPaused else { return }
        stopListeningPaused = nil
        guard activeTurnGeneration == paused.generation, activeTurnTask != nil, requestStop == nil else { return }
        listenForStop(during: paused.transcript, generation: paused.generation)
    }

    /// Whether words said without the name, in an open microphone, may be what this Mac is playing. Only read when an
    /// answer arrives; a Mac that cannot tell counts as playing.
    private func mayBeThisMacsOwnSound(_ transcript: Transcript) async -> Bool {
        guard transcript.origin == .openMicrophone, transcript.measured?.isSomebodyNear != true else { return false }
        if let conversation = transcript.conversation { return conversation == .playing }
        if transcript.soundWhileSaid == true { return true }
        guard let playback = dependencies.mediaPlayback else { return false }
        return await playback.isAnySoundPlaying() != false
    }

    private static func preparedRoute(
        _ pending: PendingPreparedRoute,
        appliesToFinalTranscript finalText: String
    ) -> Bool {
        let partial = TextNormalizer.normalize(pending.partialText)
        let final = TextNormalizer.normalize(finalText)
        guard !partial.isEmpty, !final.isEmpty else { return false }
        return final == partial
    }

    /// Live speech (hold to talk) keeps its partials in the panel; this hands them over for speculation only
    /// (router payload and planner draft), without publishing them again. Never executes anything.
    ///
    /// Nothing is speculated while a turn runs (an early clause, or the final): the words would be drafted over a
    /// screen that turn is changing, and paid for in vain.
    public func speculate(partial transcript: Transcript) async {
        guard !transcript.isFinal, activeTurnTask == nil else { return }
        await handlePartialTranscript(transcript, publishes: false)
    }

    private func handlePartialTranscript(_ transcript: Transcript, publishes: Bool = true) async {
        let finalsAtStart = finalTranscriptsReceived
        latestPartialText = transcript.text
        if publishes { await dependencies.eventBus.publish(.transcript(transcript)) }

        if activeTurnClock == nil {
            let turnID = UUID()
            activeTurnID = turnID
            activeTurnClock = TurnClock(turnID: turnID, startedAt: ContinuousClock().now)
            await emitTiming(stage: .trigger, detail: "partial")
        }

        if activeTurnClock?.sawFirstPartial == false {
            activeTurnClock?.sawFirstPartial = true
            await emitTiming(stage: .firstPartial, detail: "len:\(transcript.text.count)")
        }

        // The session's own microphone is open: what a closed panel gave up says nothing about these words.
        if publishes, panelSpeech == nil, state == .listening { panelSpeechWasCancelled = false }
        // The panel hands this one over itself, or gave the speech up.
        if panelSpeechWasCancelled || (publishes && panelSpeech?.handsOverPartials == true) { return }
        readScreenAtThePause(after: transcript)
        // An earlier partial being taken up for the screen that just arrived goes first.
        if let resuming = panelSpeech?.resuming { await resuming.value }

        // Held partials only: a final or a turn that came in during the waits above makes this one stale, and a draft
        // started from it now would outlive the routing that should have used or dropped it.
        if !publishes, activeTurnTask != nil || finalTranscriptsReceived != finalsAtStart { return }
        await prepareRoute(forPartial: transcript)
    }

    /// Speculation never executes actions and never barges in during a pending confirmation.
    ///
    /// Before the panel's screen reading arrives there is nothing to plan on. The words may not change again after
    /// it does, so they are taken up then: here, when it arrives during the wait on the router, or by
    /// `readScreenForPanelSpeech`.
    private func prepareRoute(forPartial transcript: Transcript) async {
        // What is said now answers the model's question: it goes on with that request, in a call of its own. A plan
        // drafted from these words alone would never be used, and a "não" is not sent anywhere.
        let answersWhichOne = dependencies.recentRequest.question(now: timeSource.now())?
            .reply(to: transcript.text, isOpen: transcript.origin == .openMicrophone) != nil
        if answersWhichOne || openQuestion.map({ timeSource.now() < $0.expiresAt }) == true {
            pendingPreparedRoute = nil
            await dependencies.router.cancelSpeculation()
            return
        }
        // What this Mac answers by itself is worth no draft.
        if dependencies.recentRequest.conversation.mayAnswer(transcript.text, locale: transcript.locale, now: timeSource.now())
            || SmallTalk.read(transcript.text) != nil {
            pendingPreparedRoute = nil
            await dependencies.router.cancelSpeculation()
            return
        }
        let finalsAtStart = finalTranscriptsReceived
        var transcript = transcript
        // The same words again, still without a screen: the pause after them counts all the same.
        if let waiting = panelSpeech?.waiting, waiting.endsSegment, SpokenWords.same(waiting.text, transcript.text) {
            transcript.endsSegment = true
        }
        panelSpeech?.waiting = nil
        // Capture the observation ONCE, before any await (L-R5-1): snapshot, image, frame, metadata and
        // generation all come from this same capture, so an update landing during a suspension can never mix
        // one frame's pixels with another's geometry.
        var observation = observationToPlanOn
        var preparedRoute = await prepareRoute(forPartial: transcript, on: observation)
        if panelSpeech != nil, observation == nil, observationToPlanOn != nil,
           activeTurnTask == nil, finalTranscriptsReceived == finalsAtStart {
            observation = observationToPlanOn
            preparedRoute = await prepareRoute(forPartial: transcript, on: observation)
        }
        if panelSpeechWasCancelled {
            // Given up during the waits above: a draft armed by them must not outlive the panel.
            await dependencies.router.cancelSpeculation()
            return
        }
        guard finalTranscriptsReceived == finalsAtStart else {
            // The final came in meanwhile and has its own route: nothing armed from these words may start later.
            await dependencies.router.cancelSpeculation()
            return
        }
        pendingPreparedRoute = preparedRoute.map { PendingPreparedRoute(partialText: transcript.text, route: $0) }
        if observation == nil, observationToPlanOn == nil { panelSpeech?.waiting = transcript }
        if activeTurnClock?.sawSpeculation == false {
            activeTurnClock?.sawSpeculation = true
            await emitTiming(stage: .speculation, detail: "router")
        }
    }

    /// The screen in front as far as the words being said are concerned: none while a new opening is still reading it.
    private var observationToPlanOn: ObservationUpdate? {
        panelSpeech?.hasScreen == false ? nil : currentObservation
    }

    private func prepareRoute(forPartial transcript: Transcript, on observation: ObservationUpdate?) async -> PreparedRoute? {
        var context = RoutingContext(
            snapshot: observation?.snapshot,
            screenImage: observation?.image,
            // The request being said has not done anything yet, and what earlier ones did is not "done" here.
            history: [],
            iteration: 0,
            remainingSteps: configuration.maxStepsPerTurn,
            remainingTime: configuration.turnTimeLimit,
            isConfirmationPending: pendingConfirmation != nil,
            // Whoever opened the panel to talk is talking to the assistant.
            sessionOpen: state == .listening || activeTurnTask != nil || panelSpeech != nil,
            snapshotGeneration: observation?.generation,
            // Geometry and metadata travel with the image/snapshot from the same observation.
            screenImageFrameInPoints: observation?.imageFrameInPoints,
            observationMetadata: observation?.metadata
        )
        context.earlier = dependencies.recentRequest.conversation.exchanges(now: timeSource.now())
        context.pictureCheck = pictureCheck(for: observation)
        context.speech = panelSpeech?.id ?? ownSpeech
        return await dependencies.router.speculate(transcript: transcript, context: context)
    }

    // MARK: - Observation Integration

    private func currentObservationForLoop() async throws -> ObservationUpdate {
        if let detailed = dependencies.observer as? any DetailedObserver {
            let observation = try await detailed.currentDetailedObservation()
            if !observation.measurement.reusedSnapshot { diagnose(Self.readingLine(observation.measurement)) }
            return portableUpdate(from: observation)
        }
        return try await dependencies.observer.currentObservation()
    }

    /// Where the time of a whole reading went: the tree, and what was waited for after it (the picture and its checks).
    private static func readingLine(_ measurement: ObservationMeasurement) -> String {
        func milliseconds(_ duration: Duration?) -> String { duration.map { "\(Int($0 / .milliseconds(1)))" } ?? "-" }
        return "screen read ms=\(milliseconds(measurement.snapshotDuration)) tree=\(milliseconds(measurement.treeDuration))"
            + " after=\(milliseconds(measurement.pictureWait)) picture=\(measurement.imageIncluded ? "yes" : "no")"
    }

    /// The next step is already decided and needs no element: wait only for what it needs. Nil to re-observe in
    /// full (no application to wait for, one that did not get ready in time, or an observer that cannot tell).
    private func awaitReady(
        for next: Action, after action: Action, result: ActionExecutionResult, generation: UInt64
    ) async -> StepFlowResult? {
        let brought: AppRef? = if case let .activate(app) = action { app } else { result.openedApplication }
        guard let app = brought else { return nil }
        let typing = if case .typeText = next { true } else { false }
        let started = ContinuousClock().now
        guard let readiness = await dependencies.observer.readiness(of: app, forTyping: typing) else { return nil }
        guard !Task.isCancelled, activeTurnGeneration == generation else { return .stopTurnInterrupted }
        guard case let .ready(update) = readiness else {
            // Brought forward with no window, or still coming: the full wait and reading, as for any other step.
            diagnose("ready next=\(LoopDiagnostics.verb(of: next)) ready=no")
            return nil
        }
        var screen: ObservationUpdate?
        // Typing and opening an address are judged on the screen as it is (page instructions, payment fields): it is
        // read, without the wait. A shortcut is judged on the application, window and focus alone.
        var shortCheck = false
        if case let .press(combo) = next, SuspiciousPagePolicy.leavesThePage(combo) {
            screen = update
            shortCheck = true
        } else {
            screen = try? await currentObservationForLoop()
        }
        guard !Task.isCancelled, activeTurnGeneration == generation else { return .stopTurnInterrupted }
        currentObservation = screen
        observationIsPartial = shortCheck
        let spent = started.duration(to: ContinuousClock().now).components
        let milliseconds = Int(spent.seconds) * 1000 + Int(spent.attoseconds / 1_000_000_000_000_000)
        diagnose("ready next=\(LoopDiagnostics.verb(of: next)) ready=yes read=\(shortCheck ? "no" : "yes") ms=\(milliseconds)")
        await emitTiming(stage: .snapshotUpdated, detail: "ready")
        return screen == nil ? nil : .continueTurn
    }

    /// The last step of a local plan went out: the request ends now, and the screen is read behind it. Only a failure
    /// is said. A new request waits for this reading; Escape, a stop and the shortcut pressed again cancel it at once.
    private func verifyBehind(_ action: Action, generation: UInt64) {
        verification?.cancel()
        // The screen read before the action is not the screen any more.
        currentObservation = nil
        verification = Task { [weak self] in
            // Read for a request that ended: a picture of it is for nobody yet.
            await self?.verify(generation: generation) { try await self?.reobserveForLoop(after: action, picture: false) }
        }
    }

    /// The last step was a click. Ends the request at the first sign that it did something, and leaves the reading of the
    /// screen, already waiting with the usual ceiling, behind it (`verifyBehind`). With no sign until that reading comes,
    /// it is what the step ends with, as for any other. Nil when the request ends on the sign.
    private func changeOrReading(
        after action: Action, since watch: ScreenWatch, picture: Bool, generation: UInt64
    ) async throws -> ObservationUpdate? {
        let started = timeSource.now()
        let reading = Task { try await self.reobserveForLoop(after: action, picture: picture) }
        let first = ObserverValueWaiter<ScreenChangeSign?>()
        let watching = Task { [observer = dependencies.observer] in
            if let sign = await observer.firstChange(since: watch) { first.complete(sign) }
        }
        let read = Task {
            _ = await reading.result
            first.complete(nil)
        }
        let sign = await withTaskCancellationHandler { await first.wait() } onCancel: {
            reading.cancel()
            first.complete(nil)
        }
        watching.cancel()
        read.cancel()
        guard let sign, !Task.isCancelled, activeTurnGeneration == generation else {
            if Task.isCancelled || activeTurnGeneration != generation { reading.cancel() }
            return try await reading.value
        }
        diagnose(SettleListening.changeLine(action, sign, after: started.duration(to: timeSource.now())))
        verification?.cancel()
        currentObservation = nil
        verification = Task { [weak self] in
            await withTaskCancellationHandler {
                await self?.verify(generation: generation) { try await reading.value }
            } onCancel: { reading.cancel() }
        }
        return nil
    }

    private func verify(
        generation: UInt64, _ read: () async throws -> ObservationUpdate?
    ) async -> ObservationUpdate? {
        do {
            guard let updated = try await read() else { return nil }
            guard !Task.isCancelled else { return nil }
            // A new request took this reading over, and takes the screen from here.
            guard activeTurnGeneration == generation else { return updated }
            verification = nil
            currentObservation = updated
            observationLacksPicture = true
            return updated
        } catch is CancellationError {
            return nil
        } catch {
            guard !Task.isCancelled, activeTurnGeneration == generation else { return nil }
            verification = nil
            await presentFailure(appText("Não consegui observar a tela depois dessa ação.", "I couldn't read the screen after that action."), generation: generation)
            return nil
        }
    }

    /// The screen a new request starts from. Right behind another one it is the screen that one leaves: its reading,
    /// already waiting for the change with the usual ceiling, is waited for instead of reading what was there before it.
    /// That one came without a picture.
    private func screenForNewRequest() async throws -> (update: ObservationUpdate, lacksPicture: Bool) {
        if let pending = verification {
            let left = await withTaskCancellationHandler { await pending.value } onCancel: { pending.cancel() }
            if verification == pending { verification = nil }
            try Task.checkCancellation()
            if let left { return (left, true) }
        }
        return (try await currentObservationForLoop(), false)
    }

    /// A model is about to be asked about the screen in hand: it is read again, with its picture.
    private func takePictureIfMissing(generation: UInt64) async {
        guard observationLacksPicture,
              let whole = try? await (observationIsOutdated ? dependencies.observer.readNow() : currentObservationForLoop()),
              !Task.isCancelled, activeTurnGeneration == generation else { return }
        currentObservation = whole
    }

    /// The glance; for a request that loses nothing by it, what the system knows when the browser takes too long to answer.
    private func glance(for need: ScreenNeed) async -> (update: ObservationUpdate, isUnanswered: Bool)? {
        guard need.goesOnUnanswered else { return await dependencies.observer.glance().map { ($0, false) } }
        enum Answer: Sendable { case came(ObservationUpdate?), late }
        let first = ObserverValueWaiter<Answer>()
        let asking = Task { [observer = dependencies.observer] in
            let update = await observer.glance()
            first.complete(.came(update))
            return update
        }
        let limit = Task { [timeSource] in
            guard (try? await timeSource.sleep(timeSource.now().advanced(by: ScreenNeed.patience))) != nil else { return }
            first.complete(.late)
        }
        defer { limit.cancel() }
        let answer = await withTaskCancellationHandler { await first.wait() } onCancel: { first.complete(.came(nil)) }
        if case let .came(update) = answer { return update.map { ($0, false) } }
        // Nobody waits for it any more, and it holds nothing the next reading needs.
        if let front = await dependencies.observer.frontNow(), ScreenlessRequest.isEnoughUnanswered(front.snapshot, for: need) {
            asking.cancel()
            return (front, true)
        }
        // The system does not know enough: the application's answer is waited for after all.
        let update = await withTaskCancellationHandler { await asking.value } onCancel: { asking.cancel() }
        return update.map { ($0, false) }
    }

    /// Opening an application or an address, alone or as the first of two parts, the system's volume and media keys, a
    /// browser's own new tab and close tab, and going to another tab or part of the page: the application in front, its
    /// window and the focus are enough to judge them, and the tree is read only behind the step. Nil: the screen is read
    /// as usual.
    private func glanceForNewRequest(_ transcript: Transcript) async -> (update: ObservationUpdate, isUnanswered: Bool)? {
        guard let router = dependencies.router as? any ScreenlessRouting else { return nil }
        var context = RoutingContext(history: await currentTurnHistory(), sessionOpen: true)
        if PlayerControls.playsOrPauses(transcript) {
            context.audioPlaying = await dependencies.mediaPlayback?.isAudioPlaying()
        }
        let need = router.screenNeed(transcript, context: context)
        if case let .navigation(navigation) = need { turnNavigation = navigation }
        guard ![.wholeScreen, .controls, .tree].contains(need) else { return nil }
        let started = timeSource.now()
        guard let glance = await glance(for: need),
              glance.isUnanswered || ScreenlessRequest.isEnough(glance.update.snapshot, for: need),
              // A player in front is where the person listens: the screen is read, as for any other request.
              PlayByName.read(transcript, front: nil) == nil
              || PlayByName.read(transcript, front: glance.update.snapshot.app, windowTitle: glance.update.snapshot.windowTitle) != nil
        else {
            diagnose("glance used=no")
            return nil
        }
        // Where the request before this one leaves the screen changes nothing for this one.
        endVerification()
        diagnose("glance used=\(glance.isUnanswered ? "system" : "yes") ms=\(Int(started.duration(to: timeSource.now()) / .milliseconds(1)))")
        return glance
    }

    /// Whether the last word is written as a name and is, whole, that of an installed app.
    private static func endsWithAnAppsName(_ text: String, _ applications: (any FastPathApplicationResolving)?) -> Bool {
        guard let last = text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).last, last.first?.isUppercase == true else { return false }
        return applications?.resolveExactApplication(named: String(last)) != nil
    }

    /// Whether `transcript`, heard by the open microphone, is no request by itself: it came in only for what it sounds like.
    private static func isTalk(_ transcript: Transcript) -> Bool {
        guard transcript.origin == .openMicrophone else { return false }
        let decision = FastPathEngine().evaluate(transcript: transcript, sessionOpen: true, snapshot: nil, lastActionLine: nil)
        return !OpenMicrophoneFilter.isForTheAssistant(transcript.text, route: decision.route)
    }

    /// Whether the screen may make `asked` a request about its player; and the controls in front, when the player's bar is
    /// among them and nothing else has to be read. A place that a page has too ("vai pro final") is the media's only right
    /// after another request about the media, or in full screen: a page inside a window moves as fast as ever.
    private func readForAPlayer(_ asked: PlayerRequest?, followsMedia: Bool) async -> (mayBe: Bool, update: ObservationUpdate?) {
        guard let asked else { return (false, nil) }
        guard let router = dependencies.router as? any ScreenlessRouting else { return (true, nil) }
        let needsFullScreen = asked.needsUse && !followsMedia
        if needsFullScreen, let glance = await dependencies.observer.glance(), PlayerControls.isAPageInAWindow(glance.snapshot) {
            return (false, nil)
        }
        guard let read = await dependencies.observer.controls() else { return (true, nil) }
        if needsFullScreen, PlayerControls.isAPageInAWindow(read.snapshot) { return (false, nil) }
        guard PlayerControls.presence(in: read.snapshot) == .player,
              !needsFullScreen || PlayerControls.fillsTheWindow(read.snapshot),
              router.settles(asked.whole, on: read.snapshot, context: RoutingContext(sessionOpen: true)) else { return (true, nil) }
        endVerification()
        return (true, read)
    }

    /// The request goes on as `transcript`: what is judged, remembered and answered from here on is that.
    private func readRequest(as transcript: Transcript, generation: UInt64) {
        guard activeTurnGeneration == generation else { return }
        currentRequestText = transcript.text
        turnRequest = (transcript, generation)
        noteWhatIsAsked(transcript)
    }

    /// The player's button or bar, or a tab by its title: the controls in front are read first, and used when the one
    /// asked for is clearly among them (`ScreenlessRouting.settles`). Then, and for an item by its place, the whole tree with
    /// no picture, used when no model has to be asked. Nil: the screen is read whole, as usual.
    private func screenWithoutPicture(_ transcript: Transcript) async -> (update: ObservationUpdate, isControls: Bool)? {
        guard let router = dependencies.router as? any ScreenlessRouting else { return nil }
        var context = RoutingContext(history: await currentTurnHistory(), sessionOpen: true)
        if PlayerControls.playsOrPauses(transcript) {
            context.audioPlaying = await dependencies.mediaPlayback?.isAudioPlaying()
        }
        let need = router.screenNeed(transcript, context: context)
        guard need == .controls || need == .tree else { return nil }
        for isControls in need == .controls ? [true, false] : [false] {
            let started = timeSource.now()
            let read = isControls ? await dependencies.observer.controls() : await dependencies.observer.tree()
            guard let read else { return nil }
            let isEnough = isControls ? router.settles(transcript, on: read.snapshot, context: context)
                : router.needsNoModel(transcript, on: read.snapshot, context: context)
            diagnose("\(isControls ? "controls" : "tree") used=\(isEnough ? "yes" : "no")"
                + " ms=\(Int(started.duration(to: timeSource.now()) / .milliseconds(1)))")
            guard isEnough else { continue }
            endVerification()
            return (read, isControls)
        }
        return nil
    }

    private func endVerification() {
        verification?.cancel()
        verification = nil
    }

    private func reobserveForLoop(
        after action: Action, asking next: NextRoundAhead? = nil, picture: Bool = true, bringing app: AppRef? = nil
    ) async throws -> ObservationUpdate {
        if let next, let observer = dependencies.observer as? any EarlyReadingObserver {
            let (readings, handOut) = AsyncStream<EarlyReading>.makeStream()
            async let asking: Void = askAhead(next, readings)
            defer { handOut.finish() }
            let observation = try await observer.reobserveDetailed(after: action) { handOut.yield($0) }
            handOut.finish()
            await asking
            diagnose(SettleListening.logLine(action, observation.measurement))
            return portableUpdate(from: observation)
        }
        if let detailed = dependencies.observer as? any DetailedObserver {
            let observation = if let app {
                try await detailed.reobserveDetailed(after: action, picture: picture, bringing: app)
            } else {
                try await detailed.reobserveDetailed(after: action, picture: picture)
            }
            diagnose(SettleListening.logLine(action, observation.measurement))
            return portableUpdate(from: observation)
        }
        return try await dependencies.observer.reobserve(after: action, picture: picture)
    }

    /// Asks for the next round on the first screen seen after the step, when the answer being run has nothing after it.
    /// One call per round at most; a change announced after that screen ends it.
    private func askAhead(_ next: NextRoundAhead, _ readings: AsyncStream<EarlyReading>) async {
        guard let router = dependencies.router as? any EarlyRoundPlanning else { return }
        for await reading in readings {
            guard case let .screen(observation) = reading else {
                if earlyRound?.turn == next.generation { earlyRound?.call.drop(.changed) }
                continue
            }
            guard next.answer.endedAfter(next.taken), canAskAhead(next) else { continue }
            let update = portableUpdate(from: observation)
            var scene = turnScenes[next.step.id]
            let role = scene?.targetRole
            scene?.effect = Self.effect(
                of: next.step.action, on: role,
                changedScreen: ContinuousScreenChange.changed(before: currentObservation, after: update)
            )
            let (context, _) = await plannerRoundContext(
                iteration: next.round, replanReason: nil, note: nil, executedSteps: next.executedSteps,
                turnDeadline: next.turnDeadline, ahead: (update, next.step.id, scene)
            )
            guard canAskAhead(next) else { return }
            let asked = await router.earlyRound(transcript: next.transcript, context: context)
            guard canAskAhead(next) else {
                asked?.drop(.turnEnded)
                return
            }
            // One left by an abandoned turn is of no use to anyone.
            earlyRound?.call.drop(.turnEnded)
            earlyRound = asked.map { ($0, next.generation) }
        }
        // Interrupted: the call ends now, however long the observer takes to come back.
        if Task.isCancelled, earlyRound?.turn == next.generation { earlyRound?.call.drop(.turnEnded) }
    }

    private func canAskAhead(_ next: NextRoundAhead) -> Bool {
        !Task.isCancelled && activeTurnGeneration == next.generation
    }

    /// Lets go of the early call, used or not, and says in the log what came of it.
    private func closeEarlyRound(_ round: Int, turn: UInt64) {
        guard let early = earlyRound, early.turn == turn else { return }
        earlyRound = nil
        early.call.drop(.turnEnded)
        diagnose(early.call.logLine(round: round))
    }

    /// The picture was checked when it was taken; the request may leave a decision call later.
    private func pictureCheck(for observation: ObservationUpdate?) -> ScreenPictureCheck? {
        guard let observation, observation.image != nil else { return nil }
        return ScreenPictureCheck { [observer = dependencies.observer] in
            await observer.mayStillSendPicture(of: observation)
        }
    }

    private func portableUpdate(from observation: ScreenObservation) -> ObservationUpdate {
        var update = observation.update
        if update.generation == nil || update.generation == 0 {
            update.generation = observation.generation
        }
        if update.metadata == nil {
            update.metadata = observation.metadata
        }
        return update
    }

    // MARK: - Root Turn Execution

    private func executeTurn(
        transcript: Transcript,
        heard: Transcript,
        turnID: UUID,
        generation: UInt64,
        previousTurnTask: Task<Void, Never>?,
        publishesBargeInInterruption: Bool,
        preparedRoute: PreparedRoute?,
        createdItemApplication: AppRef? = nil,
        continuedQuestion: OpenQuestion? = nil,
        whichOne: ItemAnswered? = nil,
        pausesPlayer: Bool = false
    ) async {
        defer {
            if activeTurnGeneration == generation {
                activeTurnTask = nil
                activeTurnID = nil
                activeTurnClock = nil
            }
            // L-R6-1: keep an expired generation fenced while it is still the active
            // generation. Removing it here would let the abandoned body resume during
            // the next listening window (no generation bump yet) and launch a teardown
            // into the newer turn. Older generations are pruned at this point: any
            // newer turn's generation check already fences them.
            expiredTurnGenerations = expiredTurnGenerations.filter { $0 == activeTurnGeneration }
            finishedTurnIDs.remove(turnID)
        }

        // Read once, as the request arrives: what the request itself starts playing later does not count.
        if transcript.origin == .wakePhrase, let playback = dependencies.mediaPlayback {
            let playing = await playback.isAnySoundPlaying()
            if activeTurnGeneration == generation {
                currentSpeaker = Self.whoCounts(transcript.speaker(soundPlaying: playing), answering: continuedQuestion, whichOne)
            }
        }

        await dependencies.eventBus.publish(.transcript(heard))

        if let previousTurnTask {
            previousTurnTask.cancel()
            if publishesBargeInInterruption {
                diagnose("interrupted source=voice reason=newRequest")
                await dependencies.eventBus.publish(.interrupted(.voice))
            }
            await previousTurnTask.value
            await dependencies.voice.stopSpeaking()
        }

        await emitSpeechEndedOnce(detail: "final")
        turnRequest = (transcript, generation)
        listenForStop(during: transcript, generation: generation)

        // Every request listens to the screen, however it came in (the panel never goes through `beginListening`).
        // Starting returns at once: nothing waits for the notifications to be registered.
        // The words may say that a light reading is enough: the whole one, started now, would only hold it up.
        let needsWholeScreen: Bool
        if createdItemApplication == nil, continuedQuestion == nil, let router = dependencies.router as? any ScreenlessRouting {
            let context = RoutingContext(history: await currentTurnHistory(), sessionOpen: true)
            needsWholeScreen = router.screenNeed(transcript, context: context) == .wholeScreen
                && FastPathEngine().playerRequest(transcript) == nil
        } else {
            needsWholeScreen = true
        }
        await dependencies.observer.beginActiveObservation(readingAhead: needsWholeScreen)

        // Non-cooperative watchdog: the turn body races its own deadline through unstructured
        // tasks feeding a stream, so the first finisher wins and the loser is abandoned
        // (cancelled, never awaited). At the limit the root is cancelled and the final state
        // and timing marker are forced below, even if a child dependency ignores cancellation
        // indefinitely; every late guard in the abandoned body fails on `Task.isCancelled`
        // or the generation check, so nothing executes past the deadline.
        let (raceStream, raceContinuation) = AsyncStream.makeStream(of: Bool.self)
        let turnBody = Task { [weak self] in
            guard let self else {
                raceContinuation.yield(false)
                return
            }
            await self.performTurn(
                transcript: transcript,
                turnID: turnID,
                generation: generation,
                preparedRoute: preparedRoute,
                createdItemApplication: createdItemApplication,
                continuedQuestion: continuedQuestion,
                whichOne: whichOne,
                pausesPlayer: pausesPlayer
            )
            raceContinuation.yield(false)
        }
        let watchdogClock = timeSource
        let watchdogDeadline = watchdogClock.now().advanced(by: configuration.turnTimeLimit)
        let deadlineTask = Task { [weak self] in
            do {
                try await watchdogClock.sleep(watchdogDeadline)
                await self?.expireTurnForTimeLimit(turnID: turnID, generation: generation)
                raceContinuation.yield(true)
            } catch {
                // The sleep is cancelled when the body finishes first; nothing to expire.
            }
        }
        await withTaskCancellationHandler {
            for await _ in raceStream { break }
        } onCancel: {
            turnBody.cancel()
            deadlineTask.cancel()
        }
        turnBody.cancel()
        deadlineTask.cancel()
        raceContinuation.finish()
        // However the turn ended (done, cancelled, failed), the observation ends with it, once.
        defer {
            if tornDownGeneration != generation { launchDetachedTeardownIfActive(generation: generation) }
        }

        await endListeningForStop(of: generation, leavingItFor: .nextRequest)

        if expiredTurnGenerations.contains(generation), activeTurnGeneration == generation {
            activeTurnTask?.cancel()
            // Publish the final state and timing marker FIRST, without waiting for cleanup
            // (L-R4-2): a non-cooperative observer/voice must not hold the deadline hostage.
            // The terminal notice and observer teardown then run concurrently in a detached
            // task bounded by `terminalCleanupTimeout` (<= 100 ms); past the budget the task is
            // abandoned. The cleanup token fences any late completion from a newer turn.
            await dependencies.eventBus.publish(.assistantSpeech(appText("Atingi o limite de tempo deste turno.", "I reached the time limit for this request.")))
            if !finishedTurnIDs.contains(turnID) {
                await emitTiming(stage: .turnFinished, turnID: turnID, detail: "limit")
            }
            if state != .interrupted {
                await transition(to: .idle, detail: nil, expectedGeneration: generation)
            }
            // Detached cleanup (L-R5-3): observer teardown and the terminal notice run
            // CONCURRENTLY under the 100 ms budget, each abandoned after it. The token fences
            // late steps: a new turn / interrupt bumps it and cancels the cleanup task, so a
            // notice left pending behind a slow teardown never speaks into the next turn.
            let text = appText("Atingi o limite de tempo deste turno.", "I reached the time limit for this request.")
            let speak = configuration.speakReplies && !configuration.silentMode
            let locale = configuration.defaultLocale
            if speak {
                let token = nextTerminalCleanupToken()
                let observer = dependencies.observer
                let voice = dependencies.voice
                let budget = configuration.terminalCleanupTimeout
                trackTerminalCleanup(Task.detached(priority: .userInitiated) { [weak self] in
                    guard let self else { return }
                    await self.runBoundedTerminalCleanup(
                        token: token,
                        budget: budget,
                        teardown: { await observer.endActiveObservation() },
                        speaksNotice: (text, voice: voice, locale: locale)
                    )
                })
            } else {
                launchDetachedObserverTeardown(token: nextTerminalCleanupToken())
            }
            return
        }

        if !finishedTurnIDs.contains(turnID), activeTurnGeneration == generation {
            let detail = Task.isCancelled ? "cancelled" : "completed"
            await emitTiming(stage: .turnFinished, turnID: turnID, detail: detail)
        }
    }

    private func expireTurnForTimeLimit(turnID: UUID, generation: UInt64) {
        guard activeTurnID == turnID,
              activeTurnGeneration == generation,
              activeTurnTask != nil else { return }
        expiredTurnGenerations.insert(generation)
        activeTurnTask?.cancel()
    }

    private func cancellationFinishDetail(generation: UInt64) -> String {
        expiredTurnGenerations.contains(generation) ? "limit" : "cancelled"
    }

    private func performTurn(
        transcript: Transcript,
        turnID: UUID,
        generation: UInt64,
        preparedRoute: PreparedRoute?,
        createdItemApplication: AppRef? = nil,
        continuedQuestion: OpenQuestion? = nil,
        whichOne: ItemAnswered? = nil,
        pausesPlayer: Bool = false
    ) async {
        let turnDeadline = timeSource.now().advanced(by: configuration.turnTimeLimit)
        endPhrase()
        var executedSteps = 0
        turnOpenedApplication = nil
        turnSubject = nil
        turnNavigation = nil
        turnUntoldFailure = nil
        turnIsAboutPlayer = false
        turnSkip = nil
        noteWhatIsAsked(continuedQuestion == nil && !pausesPlayer ? transcript : nil)
        turnEarlier = dependencies.recentRequest.conversation.exchanges(now: timeSource.now())
        turnTimesForgotten = dependencies.recentRequest.conversation.timesForgotten
        turnReply = nil
        turnChosenItem = nil
        turnPointer = nil
        turnThread = nil
        turnIsSmallTalk = false
        turnCreatedItemApplication = createdItemApplication
        // M17: the request this turn serves is the one the question was about, answered now.
        let requestText = continuedQuestion?.request ?? transcript.text
        turnConversation = continuedQuestion.map { asked in
            var conversation = asked
            conversation.exchanges.append(PlannerRoundPolicy.Exchange(question: asked.question, answer: transcript.text))
            conversation.question = ""
            return conversation
        }
        let answeredText = continuedQuestion == nil ? transcript.text : requestText + "\n" + transcript.text
        turnRequestedNewItem = NewItemKind.requested(in: answeredText)
        turnPressedNewItemShortcut = false
        turnRefusedOpenItem = nil
        turnWithheldKinds = WithheldRequestData.kinds(in: answeredText)
        turnWithheldDataNotice = SpokenMessages.withheldData(turnWithheldKinds)
        if transcript.continuesLastAction {
            // What ran while these words were being said is a step of this request: it stays in its history.
            await dependencies.router.cancelSpeculation()
            turnStepsDoneWhileSpeaking = turnLocalSteps
        } else {
            turnJournalBaseline = await dependencies.journal.entries().last?.id
            turnStepsDoneWhileSpeaking = []
            turnLocalSteps = []
        }
        typedIntoHiddenFields.reset()
        turnScenes.removeAll()

        // "Cancela" or "deixa pra lá" to the model's question ends the request here; the model is not asked again. A bare
        // "não" goes to the model, and `currentRequestText` no longer releases what was asked before it.
        if whichOne?.reply == .refuses || continuedQuestion != nil && RequestRefusal.dropsRequest(transcript.text) {
            turnConversation = nil
            diagnose("request refused after a question")
            launchDetachedTeardownIfActive(generation: generation)
            await presentNotice(Self.declinedMessage, generation: generation)
            guard canContinueGeneration(generation) else { return }
            await emitTiming(stage: .turnFinished, turnID: turnID, detail: "declined")
            await transition(to: .idle, detail: nil, expectedGeneration: generation)
            return
        }

        if pausesPlayer {
            // "Pare" is no exchange either: the sum before it still goes on.
            turnIsSmallTalk = true
            await pausePlayer(turnID: turnID, turnDeadline: turnDeadline, executedSteps: &executedSteps,
                              generation: generation)
            return
        }

        if createdItemApplication == nil, continuedQuestion == nil, !transcript.continuesLastAction,
           await answerGoingOn(transcript, turnID: turnID, generation: generation) { return }
        if createdItemApplication == nil, continuedQuestion == nil, !transcript.continuesLastAction,
           await answerSmallTalk(transcript, turnID: turnID, generation: generation) { return }

        // "Vai pro meio", "pula 10": about the media only if a player is there, which the screen says.
        // "Vai para o Mail" said of the app stays the app's, even over a video in full screen.
        let asked = createdItemApplication == nil && turnConversation == nil
            ? FastPathEngine().playerRequest(transcript).flatMap { $0.isHeardWrong && Self.endsWithAnAppsName(transcript.text, applicationResolver) ? nil : $0 } : nil
        let asSaid = transcript
        var transcript = transcript

        await transition(to: .thinking, detail: nil, expectedGeneration: generation)
        // Logged from here, not from the main thread that logs "session state=thinking": the two apart show a busy
        // main thread (field test 1.6, 21/12/2026: 3.0 s from the Enter to "thinking").
        diagnoseMark("thinking")

        do {
            try Task.checkCancellation()

            // Ensure we have a current observation before routing.
            let initialObservation: ObservationUpdate
            let followsMedia = dependencies.recentRequest.wasMedia(now: timeSource.now())
            let (mayBeAPlayers, playersControls) = await readForAPlayer(asked, followsMedia: followsMedia)
            if let read = playersControls {
                try Task.checkCancellation()
                initialObservation = read
                currentObservation = read
                observationIsPartial = true
                observationIsControls = true
                await emitTiming(stage: .snapshotUpdated, detail: "controls")
            } else if !mayBeAPlayers, createdItemApplication == nil, turnConversation == nil,
               let glance = await glanceForNewRequest(transcript) {
                try Task.checkCancellation()
                initialObservation = glance.update
                currentObservation = glance.update
                observationIsPartial = true
                observationIsGlance = true
                observationIsUnanswered = glance.isUnanswered
                await emitTiming(stage: .snapshotUpdated, detail: "glance")
            } else if !mayBeAPlayers, createdItemApplication == nil, turnConversation == nil,
                      let read = await screenWithoutPicture(transcript) {
                try Task.checkCancellation()
                initialObservation = read.update
                currentObservation = read.update
                observationIsPartial = read.isControls
                observationIsControls = read.isControls
                await emitTiming(stage: .snapshotUpdated, detail: read.isControls ? "controls" : "tree")
            } else {
                let screen = try await screenForNewRequest()
                try Task.checkCancellation()
                initialObservation = screen.update
                currentObservation = screen.update
                observationLacksPicture = screen.lacksPicture
                await emitTiming(stage: .snapshotUpdated, detail: "initial")
            }

            if let whichOne, case let .picks(pick) = whichOne.reply {
                let screen = initialObservation.snapshot
                switch pick {
                case _ where !whichOne.question.isAbout(screen): break
                case let .item(item): turnChosenItem = item
                case .pointed: turnChosenItem = whichOne.question.pointed(at: await pointerForItem(), on: screen)
                }
                try Task.checkCancellation()
                if turnChosenItem == nil {
                    diagnose("which one: another page, or the mouse on none")
                    guard whichOne.heard.origin != .openMicrophone else {
                        // Without the question, the open microphone takes these words for a talk.
                        await dependencies.router.cancelSpeculation()
                        launchDetachedTeardownIfActive(generation: generation)
                        guard canContinueGeneration(generation) else { return }
                        await emitTiming(stage: .turnFinished, turnID: turnID, detail: "ignored")
                        await transition(to: .idle, detail: nil, expectedGeneration: generation)
                        return
                    }
                    transcript = whichOne.heard
                    readRequest(as: transcript, generation: generation)
                    turnWithheldKinds = WithheldRequestData.kinds(in: transcript.text)
                    turnWithheldDataNotice = SpokenMessages.withheldData(turnWithheldKinds)
                }
            }

            // Live speech already created the note this request writes into: the rest is written
            // straight into it, before any routing, when that app is still in front with an empty editable
            // field in focus. Otherwise the request is routed as usual.
            if createdItemApplication != nil,
               let outcome = await directWriteIfReady(
                   transcript: transcript, turnDeadline: turnDeadline,
                   executedSteps: &executedSteps, generation: generation, afterLiveSpeech: true
               ) {
                // Never routed, so nobody else drops a plan drafted from the partials.
                await dependencies.router.cancelSpeculation()
                switch outcome {
                case .stopped:
                    return
                case .finished:
                    guard canContinueGeneration(generation) else { return }
                    launchDetachedTeardownIfActive(generation: generation)
                    await emitTiming(stage: .turnFinished, turnID: turnID, detail: "done")
                    await transition(to: .idle, detail: nil, expectedGeneration: generation)
                    return
                }
            }

            // M17: the answer to the model's question goes on with the request that was asked, never as a request
            // of its own ("a de cima" means nothing without "apaga a nota …" and the question).
            if let conversation = turnConversation {
                await dependencies.router.cancelSpeculation()
                var asked = transcript
                asked.text = requestText
                diagnose("planner continues after a question exchanges=\(conversation.exchanges.count)")
                await handOffToPlanner(
                    transcript: asked, turnDeadline: turnDeadline, executedSteps: &executedSteps,
                    generation: generation, note: PlannerRoundPolicy.answeredQuestionNote(conversation.exchanges)
                )
                return
            }

            // A request about a position or a control of a player whose controls are hidden: the pointer brings
            // them back and the screen is read again, before anyone decides on it.
            var routingObservation = initialObservation
            var route = preparedRoute
            // A picture has the shape of a video too: the words are the media's for good once its controls show up.
            var isAGuess = false
            if let asked, mayBeAPlayers {
                let presence = PlayerControls.presence(in: initialObservation.snapshot)
                if presence != .none, !asked.needsUse || followsMedia || PlayerControls.fillsTheWindow(initialObservation.snapshot) {
                    diagnose("words of a player read whole; player=\(presence == .player ? "yes" : "maybe")")
                    isAGuess = presence == .shapeOfOne
                    transcript = asked.whole
                    readRequest(as: transcript, generation: generation)
                    // Drafted from the words as they were said.
                    route = nil
                    await dependencies.router.cancelSpeculation()
                    try Task.checkCancellation()
                } else if asked.isHeardWrong ? Self.isTalk(asSaid) : !asSaid.isDeliberate && asSaid.soundWhileSaid != false
                            && asSaid.measured == nil && !(asked.needsUse && scrollsByItself(asSaid)) {
                    // They passed the open microphone over this Mac's sound only as words for a player, and nobody measured
                    // that a person said them. "Vai pro final" that the grammar scrolls by itself passes as any scroll does.
                    diagnose("set aside reason=noPlayer")
                    await dependencies.router.cancelSpeculation()
                    launchDetachedTeardownIfActive(generation: generation)
                    guard canContinueGeneration(generation) else { return }
                    await emitTiming(stage: .turnFinished, turnID: turnID, detail: "ignored")
                    await transition(to: .idle, detail: nil, expectedGeneration: generation)
                    return
                }
            }
            turnIsAboutPlayer = PlayerControls.need(of: transcript) != nil
            if let need = PlayerControls.need(of: transcript),
               PlayerControls.isMissing(need, in: initialObservation.snapshot),
               need != .relativePosition || PlayerControls.player(in: initialObservation.snapshot) != nil {
                var revealed = false
                if let player = PlayerControls.player(in: initialObservation.snapshot) {
                    for action in PlayerControls.reveal(over: player, in: initialObservation.snapshot) {
                        let step = ActionStep(
                            id: UUID(), action: action, origin: .fastPath,
                            provenance: TurnRouterEngine.provenance(
                                for: action, snapshot: initialObservation.snapshot,
                                snapshotGeneration: initialObservation.generation))
                        let result = await runSingleStep(
                            step, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation,
                            picture: false)
                        switch result {
                        case .continueTurn:
                            revealed = true
                        case .stopTurnInterrupted:
                            launchDetachedTeardownIfActive(generation: generation)
                            return
                        case .stopTurnCleanly, .stopTurnLimitReached:
                            launchDetachedTeardownIfActive(generation: generation)
                            await emitTiming(stage: .turnFinished, turnID: turnID,
                                             detail: result.isStopTurnLimitReached ? "limit" : "stopped")
                            await transition(to: .idle, detail: nil, expectedGeneration: generation)
                            return
                        case let .failure(_, userMessage, _, _):
                            launchDetachedTeardownIfActive(generation: generation)
                            await presentFailure(userMessage, generation: generation)
                            guard canContinueGeneration(generation) else { return }
                            await emitTiming(stage: .turnFinished, turnID: turnID, detail: "failed")
                            await transition(to: .idle, detail: nil, expectedGeneration: generation)
                            return
                        }
                    }
                }
                try Task.checkCancellation()
                if revealed {
                    // A fresh reading, never one prefetched before the pointer moved.
                    routingObservation = try await reobserveForLoop(after: .wait(milliseconds: 0), picture: false)
                    currentObservation = routingObservation
                    observationLacksPicture = true
                    diagnose("player controls revealed found=\(!PlayerControls.isMissing(need, in: routingObservation.snapshot))")
                    // Drafted from the screen without the controls.
                    route = nil
                    await dependencies.router.cancelSpeculation()
                }
                if case .captions = need, revealed, PlayerControls.presence(in: routingObservation.snapshot) == .player,
                   PlayerControls.isMissing(need, in: routingObservation.snapshot) {
                    // The controls are up and none is the captions': the model looks for it, once.
                    await dependencies.router.cancelSpeculation()
                    await handOffToPlanner(transcript: transcript, turnDeadline: turnDeadline, executedSteps: &executedSteps,
                                           generation: generation, onlyAnswer: SpokenMessages.captionsButtonNotFound())
                    return
                }
                if isAGuess, need.isPosition, PlayerControls.isMissing(need, in: routingObservation.snapshot) {
                    // A picture after all: the words are what they were.
                    transcript = asSaid
                    readRequest(as: transcript, generation: generation)
                    turnIsAboutPlayer = false
                } else if need.isPosition, PlayerControls.isMissing(need, in: routingObservation.snapshot) {
                    // No bar to click on: the planner looks and acts; a decision among what is there is a guess.
                    await dependencies.router.cancelSpeculation()
                    await handOffToPlanner(transcript: transcript, turnDeadline: turnDeadline,
                                           executedSteps: &executedSteps, generation: generation)
                    return
                }
            }

            // A single-use second decision: when the first action of a batch was refused because its target
            // changed, nothing has been done yet, so the request is routed again from the new screen.
            let redecisionReason = try await routeAndExecute(
                transcript: transcript,
                turnID: turnID,
                observation: routingObservation,
                preparedRoute: route,
                turnDeadline: turnDeadline,
                executedSteps: &executedSteps,
                generation: generation
            )
            if let redecisionReason {
                await transition(to: .thinking, detail: nil, expectedGeneration: generation)
                if ActionExecutor.isUnderWindow(redecisionReason), turnIsAboutPlayer {
                    // Another window: the pointer over the player brings nothing back, and the bar's own steps were tried.
                    diagnose("player control under another window; asking the text model")
                    await handOffToPlanner(
                        transcript: transcript, turnDeadline: turnDeadline, executedSteps: &executedSteps,
                        generation: generation, note: PlayerControls.underWindowNote)
                    return
                }
                if ActionExecutor.isCovered(redecisionReason), turnIsAboutPlayer {
                    try await uncoverPlayer(for: transcript, turnDeadline: turnDeadline, executedSteps: &executedSteps,
                                            generation: generation)
                }
                guard let newObservation = currentObservation else {
                    guard canContinueGeneration(generation) else { return }
                    return await endWithUntoldFailure(generation: generation)
                }
                let stillRefused = try await routeAndExecute(
                    transcript: transcript,
                    turnID: turnID,
                    observation: newObservation,
                    preparedRoute: nil,
                    redecisionReason: redecisionReason,
                    turnDeadline: turnDeadline,
                    executedSteps: &executedSteps,
                    generation: generation
                )
                if stillRefused != nil {
                    diagnose("player control still covered; asking the text model")
                    await handOffToPlanner(
                        transcript: transcript, turnDeadline: turnDeadline, executedSteps: &executedSteps,
                        generation: generation, note: PlayerControls.coveredNote)
                }
            }
        } catch is CancellationError {
            launchDetachedTeardownIfActive(generation: generation)
            await emitTiming(stage: .turnFinished, turnID: turnID, detail: cancellationFinishDetail(generation: generation))
        } catch VersaillesError.cancelled {
            launchDetachedTeardownIfActive(generation: generation)
            await emitTiming(stage: .turnFinished, turnID: turnID, detail: cancellationFinishDetail(generation: generation))
        } catch {
            guard !Task.isCancelled, activeTurnGeneration == generation else { return }
            launchDetachedTeardownIfActive(generation: generation)
            await publishFailure(error, detail: appText("Não consegui concluir o pedido.", "I couldn't complete the request."), expectedGeneration: generation)
            await emitTiming(stage: .turnFinished, turnID: turnID, detail: "error")
        }
    }

    /// "E menos 200?", "e em Londres?": goes on with what this Mac has just answered, with no screen and no model. False:
    /// the request is decided as any other.
    private func answerGoingOn(_ transcript: Transcript, turnID: UUID, generation: UInt64) async -> Bool {
        let conversation = dependencies.recentRequest.conversation
        guard let told = await conversation.answer(transcript.text, locale: transcript.locale, now: timeSource.now()),
              canContinueGeneration(generation) else { return false }
        await dependencies.router.cancelSpeculation()
        diagnose("answered from the last answer")
        launchDetachedTeardownIfActive(generation: generation)
        if let shown = await showAnswer(PlannerAnswer(text: told.text, readsScreen: false), isComplete: true, generation: generation) {
            turnReply = .answered(shown)
            turnThread = told.thread
            await speakReply(shown, generation: generation)
        }
        guard canContinueGeneration(generation) else { return true }
        await emitTiming(stage: .turnFinished, turnID: turnID, detail: "answered")
        await transition(to: .idle, detail: nil, expectedGeneration: generation)
        return true
    }

    /// "Valeu", "quem é você?": a few words back, with no screen and no model. False: the request is decided as any other.
    private func answerSmallTalk(_ transcript: Transcript, turnID: UUID, generation: UInt64) async -> Bool {
        guard let talk = SmallTalk.read(transcript.text) else { return false }
        await dependencies.router.cancelSpeculation()
        diagnose("small talk")
        launchDetachedTeardownIfActive(generation: generation)
        let reply = dependencies.recentRequest.conversation.reply(to: talk)
        turnIsSmallTalk = true
        await drawing?.value
        guard canContinueGeneration(generation) else { return true }
        if talk.kind.isCourtesy {
            await dependencies.overlay.showCourtesy(reply)
        } else {
            await dependencies.overlay.showAnswer(reply, isComplete: true)
        }
        await speakReply(reply, generation: generation)
        guard canContinueGeneration(generation) else { return true }
        await emitTiming(stage: .turnFinished, turnID: turnID, detail: "answered")
        await transition(to: .idle, detail: nil, expectedGeneration: generation)
        return true
    }

    /// Keeps what this turn was for the next one to lean on, as it ends (`RecentConversation`).
    private func rememberTurn(ending detail: String?) async {
        guard !turnIsSmallTalk, let said = turnRequest?.transcript, turnRequest?.generation == activeTurnGeneration else { return }
        let conversation = dependencies.recentRequest.conversation, now = timeSource.now()
        // Talk nobody asked for, and what the person took back, say nothing about what comes next.
        if ["ignored", "declined"].contains(detail) || detail?.hasPrefix("interrupted") == true { return }
        let app = currentObservation?.snapshot.app
        if suspiciousPage.markedFront != nil || turnScreenInstructionScore >= SafetyPolicy.default.injectionTaintThreshold
            || SurfaceClassifier.isPasswordManagerSurface(app: app) || !turnWithheldKinds.isEmpty {
            conversation.forget()
            return
        }
        let wakeWords = Set(FastPathEngine().config.wakeWordVariants)
        let outcome: RecentConversation.Exchange.Outcome
        var thread = turnThread
        if thread == nil, case let .answered(text)? = turnReply {
            thread = conversation.thread(of: said.text, answered: text, locale: said.locale, wakeWords: wakeWords)
        }
        // A sum or the time comes from no page.
        if thread == nil, await isAboutMoney() {
            conversation.forget()
            return
        }
        if let turnReply {
            outcome = turnReply
            if case .answered = turnReply {
                // "Mais 10" is now of the answer, not of the skip before it.
                dependencies.recentRequest.forget()
            }
        } else {
            let steps = await currentTurnHistory().filter { $0.outcome == .success }.compactMap(shortLine)
            outcome = steps.isEmpty ? .notDone : .did(Array(steps.prefix(4)))
        }
        conversation.note(.init(said: said.text, outcome: outcome, thread: thread), at: now, begun: turnTimesForgotten)
        diagnose("conversation exchanges=\(conversation.exchanges(now: now).count)")
        if case let .clock(_, language)? = thread {
            // The next words may bring a place: its name has to be known before they are judged.
            let places = conversation.clock.places
            Task.detached(priority: .utility) { await places.prepare(language) }
        }
    }

    /// Whether what this turn told may come from a bank's page or a checkout.
    private func isAboutMoney() async -> Bool {
        guard turnReply != nil, let snapshot = currentObservation?.snapshot else { return false }
        // Only the page is asked about: the step is never run.
        let flows = await dependencies.gateContextEnrichmentProvider?.enrichment(
            for: ActionStep(id: UUID(), action: .wait(milliseconds: 0), origin: .fastPath), snapshot: snapshot).sensitiveFlows
        return flows?.isDisjoint(with: [.banking, .checkout]) == false
    }

    /// A step done, with the name of what it acted on in place of a reference that says nothing later.
    private func shortLine(_ entry: JournalEntry) -> String? {
        guard var line = entry.redactedLine else { return nil }
        if let reference = line.range(of: #"@[^\s"]+"#, options: .regularExpression) {
            line.replaceSubrange(reference, with: turnScenes[entry.stepID]?.targetName.map { "\"\($0.prefix(40))\"" } ?? "a control")
        }
        return String(line.prefix(80))
    }

    /// Routes the request from `observation` and runs the chosen route.
    ///
    /// Returns a reason when the caller should route once more: the first action of the batch was refused
    /// because its approved target changed. Later actions never ask for it, because routing the whole
    /// request again would repeat the ones already done.
    private func routeAndExecute(
        transcript: Transcript,
        turnID: UUID,
        observation: ObservationUpdate,
        preparedRoute: PreparedRoute?,
        redecisionReason: String? = nil,
        turnDeadline: ContinuousClock.Instant,
        executedSteps: inout Int,
        generation: UInt64
    ) async throws -> String? {
        try Task.checkCancellation()
        let history = await currentTurnHistory()
        var observation = observation
        if observationLacksPicture {
            var words = RoutingContext(history: history, sessionOpen: true)
            if PlayerControls.playsOrPauses(transcript) {
                words.audioPlaying = await dependencies.mediaPlayback?.isAudioPlaying()
            }
            words.pointer = await pointerForItem()
            words.chosenItem = turnChosenItem
            let needsNoModel = (dependencies.router as? any ScreenlessRouting)?
                .needsNoModel(transcript, on: observation.snapshot, context: words) == true
            if !needsNoModel {
                await takePictureIfMissing(generation: generation)
                try Task.checkCancellation()
                observation = currentObservation ?? observation
            }
        }
        let remainingTime = remainingDuration(until: turnDeadline)
        var routingContext = RoutingContext(
            snapshot: typedIntoHiddenFields.annotating(observation.snapshot),
            screenImage: observation.image,
            history: history,
            iteration: 0,
            remainingSteps: max(0, configuration.maxStepsPerTurn - executedSteps),
            remainingTime: remainingTime,
            isConfirmationPending: false,
            sessionOpen: state == .listening || state == .thinking || state == .acting || state == .awaitingConfirmation,
            snapshotGeneration: observation.generation,
            replanReason: redecisionReason,
            // Geometry and metadata travel with the image/snapshot from the same observation.
            screenImageFrameInPoints: observation.imageFrameInPoints,
            observationMetadata: observation.metadata
        )
        routingContext.earlier = turnEarlier
        routingContext.pictureCheck = pictureCheck(for: observation)
        if PlayerControls.playsOrPauses(transcript) {
            routingContext.audioPlaying = await dependencies.mediaPlayback?.isAudioPlaying()
        }
        turnPointer = await pointerForItem()
        routingContext.pointer = turnPointer
        routingContext.chosenItem = turnChosenItem
        // "mais" right after a scroll of an earlier turn scrolls again, for `RecentRequest.window` only.
        routingContext.recentRequestLine = dependencies.recentRequest.line(now: timeSource.now())
        turnMediaPosition = await mediaPosition(on: observation.snapshot)
        routingContext.mediaPosition = turnMediaPosition

        let route = try await dependencies.router.route(
            transcript: transcript,
            context: routingContext,
            preparedRoute: preparedRoute
        )
        try Task.checkCancellation()

        switch route {
        case .ignore:
            await emitTiming(stage: .routeDecided, detail: "ignore")
            // L-R7-2: recheck generation/expiry after the await before any effect.
            guard canContinueGeneration(generation) else { return nil }
            if turnUntoldFailure != nil {
                await endWithUntoldFailure(generation: generation)
                return nil
            }
            launchDetachedTeardownIfActive(generation: generation)
            await emitTiming(stage: .turnFinished, turnID: turnID, detail: "ignored")
            await transition(to: .idle, detail: nil, expectedGeneration: generation)

        case let .local(steps, spokenReply):
            await emitTiming(stage: .routeDecided, detail: "local")
            return await executeBatchRoute(
                transcript: transcript,
                steps: steps,
                spokenReply: spokenReply,
                turnDeadline: turnDeadline,
                executedSteps: &executedSteps,
                mayRedecide: redecisionReason == nil,
                handsOff: redecisionReason != nil && PlayerControls.need(of: transcript) != nil,
                generation: generation
            )

        case let .decision(steps, spokenReply):
            await emitTiming(stage: .routeDecided, detail: "decision")
            return await executeBatchRoute(
                transcript: transcript,
                steps: steps,
                spokenReply: spokenReply,
                turnDeadline: turnDeadline,
                executedSteps: &executedSteps,
                mayRedecide: redecisionReason == nil,
                handsOff: redecisionReason != nil && PlayerControls.need(of: transcript) != nil,
                generation: generation,
                // Decision batch: the model chose the target from screen content, so the
                // gate must see screen text/image in the prompt exactly like planner steps.
                screenTextInPrompt: observationCarriesScreenText(observation)
            )

        case let .planner(stream):
            await emitTiming(stage: .routeDecided, detail: "planner")
            await executePlannerLoop(
                transcript: transcript,
                initialStream: stream,
                initialScreenTextInPrompt: observationCarriesScreenText(observation),
                turnDeadline: turnDeadline,
                executedSteps: &executedSteps,
                // A second decision is the turn's one new attempt, whichever route it lands on.
                mayReplanAfterFailure: redecisionReason == nil,
                generation: generation
            )

        case let .continuous(request):
            await emitTiming(stage: .routeDecided, detail: "continuous")
            await runContinuously(request, transcript: transcript, turnID: turnID, turnDeadline: turnDeadline,
                                  generation: generation)
        }
        return nil
    }

    /// The request was to be decided again and cannot be: what failed is said, and the turn ends.
    private func endWithUntoldFailure(generation: UInt64) async {
        launchDetachedTeardownIfActive(generation: generation)
        await presentFailure(turnUntoldFailure ?? SpokenMessages.targetChanged(), generation: generation)
        guard canContinueGeneration(generation) else { return }
        await emitTiming(stage: .turnFinished, detail: "failed")
        await transition(to: .idle, detail: nil, expectedGeneration: generation)
    }

    /// Something was drawn over the control of the player (its video, a cover of hidden controls): the pointer goes over the
    /// player and down to its bar, and the controls alone are read again.
    private func uncoverPlayer(
        for transcript: Transcript, turnDeadline: ContinuousClock.Instant, executedSteps: inout Int, generation: UInt64
    ) async throws {
        guard let covered = currentObservation, let player = PlayerControls.player(around: covered.snapshot) else { return }
        for action in PlayerControls.reveal(over: player, in: covered.snapshot) {
            guard case .continueTurn = await runSingleStep(
                ActionStep(id: UUID(), action: action, origin: .fastPath,
                           provenance: TurnRouterEngine.provenance(
                               for: action, snapshot: covered.snapshot, snapshotGeneration: covered.generation)),
                turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation, reobserveAfter: false)
            else { return }
        }
        try Task.checkCancellation()
        if let router = dependencies.router as? any ScreenlessRouting, let controls = await dependencies.observer.controlsNow(),
           activeTurnGeneration == generation,
           router.settles(transcript, on: controls.snapshot, context: RoutingContext(sessionOpen: true)) {
            currentObservation = controls
            observationIsPartial = true
            observationIsControls = true
            diagnose("player uncovered reading=controls")
            return
        }
        let screen = try await reobserveForLoop(after: .wait(milliseconds: 0), picture: false)
        guard activeTurnGeneration == generation else { return }
        currentObservation = screen
        observationLacksPicture = true
        diagnose("player uncovered reading=tree")
    }

    /// Returns a reason when the request should be decided again (see `routeAndExecute`). `handsOff`: it already was, and
    /// what is refused once more goes to the text model instead of ending here.
    private func executeBatchRoute(
        transcript: Transcript,
        steps: [ActionStep],
        spokenReply: String?,
        turnDeadline: ContinuousClock.Instant,
        executedSteps: inout Int,
        mayRedecide: Bool,
        handsOff: Bool = false,
        generation: UInt64,
        screenTextInPrompt: Bool = false
    ) async -> String? {
        // No step and a reply: the router has something to tell the person instead of an action (a question
        // about which app was meant). It goes on the pill, not only to the speaker, which may be off.
        if steps.isEmpty, let reply = spokenReply?.trimmingCharacters(in: .whitespacesAndNewlines), !reply.isEmpty {
            guard !Task.isCancelled, activeTurnGeneration == generation else { return nil }
            keepTheQuestion(about: transcript)
            launchDetachedTeardownIfActive(generation: generation)
            await presentFailure(reply, generation: generation)
            guard canContinueGeneration(generation) else { return nil }
            await emitTiming(stage: .turnFinished, detail: "replied")
            await transition(to: .idle, detail: nil, expectedGeneration: generation)
            return nil
        }
        if let step = steps.first, step.rationale == PlayByName.rationale,
           let play = PlayByName.read(transcript, front: nil) {
            await playNamed(play, opening: step, transcript: transcript, turnDeadline: turnDeadline,
                            executedSteps: &executedSteps, generation: generation)
            return nil
        }
        if let step = steps.first, step.rationale == SearchThenOrder.rationale, case let .openURL(page) = step.action,
           let chain = SearchThenOrder(page: page, request: transcript.text) {
            await searchThenOrder(chain, opening: step, transcript: transcript, turnDeadline: turnDeadline,
                                  executedSteps: &executedSteps, generation: generation)
            return nil
        }
        if case let .item(request)? = turnIntent, let step = steps.first, step.rationale == ItemFlow.rationale {
            return await actOnItem(request, opening: step, turnDeadline: turnDeadline, executedSteps: &executedSteps,
                                   mayRedecide: mayRedecide, generation: generation)
        }
        // The tab a close by name is about, as it was on the screen the request was routed from.
        let tabToClose = steps.contains { $0.rationale == TabCommands.closeRationale }
            ? elementPressed(by: steps.first?.action) : nil
        for (index, step) in steps.enumerated() {
            guard !Task.isCancelled, activeTurnGeneration == generation else { return nil }
            if wasDoneWhileSpeaking(step) { continue }
            if [TabCommands.closeRationale, NamedClose.inFrontRationale].contains(step.rationale) {
                let confirmed = step.rationale == NamedClose.inFrontRationale
                    ? await confirmsPageStillInFront(generation: generation)
                    : await confirmsTabInFront(tabToClose, generation: generation)
                guard !Task.isCancelled, activeTurnGeneration == generation else { return nil }
                if !confirmed {
                    diagnose("step refused action=press reason=tabNotConfirmedInFront")
                    let outcome: ActionOutcome = .failed(reason: "Tab asked to close is not confirmed in front")
                    await dependencies.journal.record(step: step, outcome: outcome, duration: .zero, effectApplied: false)
                    await dependencies.eventBus.publish(.stepFinished(step, outcome))
                    launchDetachedTeardownIfActive(generation: generation)
                    await presentFailure(SpokenMessages.tabNotConfirmed(), generation: generation)
                    guard canContinueGeneration(generation) else { return nil }
                    await emitTiming(stage: .turnFinished, detail: "failed")
                    await transition(to: .idle, detail: nil, expectedGeneration: generation)
                    return nil
                }
            }
            if await shouldHandOffCommandNToPlanner(before: step, generation: generation) {
                guard !Task.isCancelled, activeTurnGeneration == generation else { return nil }
                // The planner is given a screen, waited for and read in full.
                if observationIsPartial, index > 0,
                   let updated = try? await reobserveForLoop(after: steps[index - 1].action) {
                    guard !Task.isCancelled, activeTurnGeneration == generation else { return nil }
                    currentObservation = updated
                }
                await handOffToPlanner(
                    transcript: transcript,
                    turnDeadline: turnDeadline,
                    executedSteps: &executedSteps,
                    generation: generation
                )
                return nil
            }
            if openItemWriteRefusal(for: step) != nil {
                // M8: a batch has no new round to make the item first; nothing is written into the one open.
                diagnose("step refused action=\(LoopDiagnostics.verb(of: step.action)) origin=\(step.origin.rawValue) reason=newItemNotCreated; batch stopped")
                let outcome: ActionOutcome = .failed(reason: Self.newItemNotCreatedReason)
                await dependencies.journal.record(step: step, outcome: outcome, duration: .zero, effectApplied: false)
                await dependencies.eventBus.publish(.stepFinished(step, outcome))
                launchDetachedTeardownIfActive(generation: generation)
                await presentFailure(SpokenMessages.newItemNotCreated(), generation: generation)
                guard canContinueGeneration(generation) else { return nil }
                await emitTiming(stage: .turnFinished, detail: "failed")
                await transition(to: .idle, detail: nil, expectedGeneration: generation)
                return nil
            }
            let afterwards = AfterStep(after: step, next: index + 1 < steps.count ? steps[index + 1] : nil)
            var result = await runSingleStep(
                step, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation,
                screenTextInPrompt: screenTextInPrompt, picture: false, afterwards: afterwards
            )
            // The application changed its window or focus after it looked ready: the executor saw it and sent nothing, and
            // the screen was read again after the whole wait. The step is judged and tried on that one, once.
            if case .failure(_, _, true, _) = result, index > 0, case .readOnceReady = AfterStep(after: steps[index - 1], next: step) {
                diagnose("step again action=\(LoopDiagnostics.verb(of: step.action)) reason=changedAfterReady")
                result = await runSingleStep(
                    step, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation,
                    screenTextInPrompt: screenTextInPrompt, picture: false, afterwards: afterwards
                )
            }
            switch result {
            case .continueTurn:
                continue
            case .stopTurnCleanly, .stopTurnLimitReached:
                launchDetachedTeardownIfActive(generation: generation)
                await emitTiming(stage: .turnFinished, detail: result.isStopTurnLimitReached ? "limit" : "stopped")
                await transition(to: .idle, detail: nil, expectedGeneration: generation)
                return nil
            case .stopTurnInterrupted:
                launchDetachedTeardownIfActive(generation: generation)
                return nil
            case let .failure(reason, userMessage, true, _) where (mayRedecide || handsOff) && index == 0:
                turnUntoldFailure = userMessage
                return reason
            case let .failure(_, userMessage, _, _):
                launchDetachedTeardownIfActive(generation: generation)
                await presentFailure(userMessage, generation: generation)
                guard canContinueGeneration(generation) else { return nil }
                await emitTiming(stage: .turnFinished, detail: "failed")
                await transition(to: .idle, detail: nil, expectedGeneration: generation)
                return nil
            }
        }

        guard !Task.isCancelled, activeTurnGeneration == generation else { return nil }
        if let spokenReply, !spokenReply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // On the pill as well as spoken: what was done ("Pesquisei no navegador"), never silence.
            await presentNotice(spokenReply, generation: generation, state: .acting)
        }
        // L-R7-2 (PROBE 2): `speakReply` above is a suspension point — a watchdog-expired
        // or superseded turn must not launch teardown nor drop the next turn's state.
        guard canContinueGeneration(generation) else { return nil }
        launchDetachedTeardownIfActive(generation: generation)
        await emitTiming(stage: .turnFinished, detail: "done")
        await transition(to: .idle, detail: nil, expectedGeneration: generation)
        return nil
    }

    // MARK: - Play by name

    /// Opens the video search, presses the result that carries the name, or else the first one, and waits for the sound (`PlayByName`), with
    /// no model. What is not clear goes to the planner with the page already open. Every wait ends with the turn.
    private func playNamed(
        _ play: PlayByName, opening: ActionStep, transcript: Transcript,
        turnDeadline: ContinuousClock.Instant, executedSteps: inout Int, generation: UInt64
    ) async {
        let soundBefore = await dependencies.mediaPlayback?.isAudioPlaying()
        if !wasDoneWhileSpeaking(opening) {
            let opened = await runSingleStep(
                opening, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation,
                reobserveAfter: false)
            guard await goesOn(after: opened, generation: generation) else { return }
        }

        var watch = PlayByName.Watch(play)
        var byName = true
        let ceiling = min(turnDeadline, timeSource.now().advanced(by: PlayByName.resultsWait))
        var chosen: ScreenElement?
        var readings = 0
        watching: while canContinueGeneration(generation) {
            if let update = try? await dependencies.observer.readNow(), canContinueGeneration(generation) {
                currentObservation = update
                readings += 1
                switch watch.read(update.snapshot) {
                case let .chosen(element):
                    chosen = element
                    break watching
                case let .first(element):
                    (chosen, byName) = (element, false)
                    break watching
                case .none:
                    break watching
                case .waiting:
                    break
                }
            }
            guard timeSource.now() < ceiling,
                  (try? await timeSource.sleep(timeSource.now().advanced(by: PlayByName.pollInterval))) != nil
            else { break }
        }
        guard canContinueGeneration(generation) else { return }
        let why = chosen == nil ? " reason=\(watch.miss.rawValue)" : ""
        diagnose("play by name chosen=\(chosen == nil ? "no" : byName ? "yes" : "first") readings=\(readings)\(why)")
        guard let chosen else {
            await handOffToPlanner(transcript: transcript, turnDeadline: turnDeadline, executedSteps: &executedSteps,
                                   generation: generation, note: PlayByName.resultsNote)
            return
        }

        let results = currentObservation?.snapshot
        let pressed = await runSingleStep(
            step(on: .click(target: .element(chosen.id), button: .left, count: 1), origin: .planner),
            turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation, reobserveAfter: false)
        // The press did not happen (the page moved under the choice, say) and nothing refused it: the screen as it
        // is now is the model's.
        if case .failure(_, _, _, false) = pressed {
            _ = await readScreenAnew(generation: generation)
            guard canContinueGeneration(generation) else { return }
            await handOffToPlanner(transcript: transcript, turnDeadline: turnDeadline, executedSteps: &executedSteps,
                                   generation: generation, note: PlayByName.resultsNote)
            return
        }
        guard await goesOn(after: pressed, generation: generation) else { return }
        // Nil: the system cannot say what sounds, and the press is taken as it is.
        if let soundBefore {
            var playing = await playbackStarted(
                soundBefore: soundBefore, screenBefore: results, acted: true, turnDeadline: turnDeadline,
                generation: generation, wait: PlayByName.startWait)
            if !playing, canContinueGeneration(generation), await readScreenAnew(generation: generation),
               let snapshot = currentObservation?.snapshot {
                // A video that did not start by itself: its own play button, once, and only on its own page.
                if let app = results?.app, let button = play.playButton(on: snapshot, pressed: chosen, in: app) {
                    let again = await runSingleStep(
                        step(on: .performElementAction(button.id, name: "AXPress"), origin: .planner),
                        turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation,
                        reobserveAfter: false)
                    guard await goesOn(after: again, generation: generation) else { return }
                }
                // A page still opening gets its time too.
                playing = await playbackStarted(
                    soundBefore: soundBefore, screenBefore: results, acted: true, turnDeadline: turnDeadline,
                    generation: generation)
            }
            guard canContinueGeneration(generation) else { return }
            if !playing {
                _ = await readScreenAnew(generation: generation)
                guard canContinueGeneration(generation) else { return }
                await handOffToPlanner(
                    transcript: transcript, turnDeadline: turnDeadline, executedSteps: &executedSteps,
                    generation: generation, note: PlaybackRequest.note)
                return
            }
        }
        guard canContinueGeneration(generation) else { return }
        // On the pill only, so that the person sees when it is not the one: no model and no voice gets the page's words.
        let title = PlayByName.shownTitle(chosen)
        if !title.isEmpty {
            await showActing(detail: SpokenMessages.playing(title: title), expectedGeneration: generation)
            guard canContinueGeneration(generation) else { return }
        }
        launchDetachedTeardownIfActive(generation: generation)
        await emitTiming(stage: .turnFinished, detail: "done")
        await transition(to: .idle, detail: nil, expectedGeneration: generation)
    }

    // MARK: - One item of the screen

    /// The step the person last said yes to.
    private var lastApprovedStep: UUID?

    /// Where the person points, for "esse": asked only for a request about an item.
    private func pointerForItem() async -> Point? {
        guard case .item? = turnIntent else { return nil }
        return await dependencies.executor.pointerSurroundings().pointer
    }

    /// The turn ends asking which item: a short answer goes on with it (`ItemQuestion`). An answer is not asked about again.
    private func keepTheQuestion(about transcript: Transcript) {
        guard turnChosenItem == nil, case let .item(request)? = turnIntent, !request.lacksText, let screen = currentObservation?.snapshot,
              case let .several(items) = ItemButtonFinder(screen).find(request, pointer: turnPointer) else { return }
        dependencies.recentRequest.ask(ItemQuestion(request, said: transcript.text, by: currentSpeaker, items: items, on: screen), at: timeSource.now())
    }

    /// Presses the button of an item and goes on with what it opens (`ItemFlow`), with no model. Each step has its own
    /// verdict, and those after the first are held to what the person asked, as the model's are. What does not show up
    /// ends the turn with words that say how far it went. Returns a reason when the request should be decided again.
    private func actOnItem(
        _ request: ItemRequest, opening: ActionStep, turnDeadline: ContinuousClock.Instant,
        executedSteps: inout Int, mayRedecide: Bool, generation: UInt64
    ) async -> String? {
        guard let before = currentObservation?.snapshot, let button = elementPressed(by: opening.action),
              var flow = ItemFlow(request, button: button.id, on: before) else {
            turnUntoldFailure = SpokenMessages.targetChanged()
            await endWithUntoldFailure(generation: generation)
            return nil
        }
        var next: ActionStep? = opening
        // A quick reading may leave a draft out: held on it, the press is decided again on the whole screen.
        if observationIsControls { next?.opensAReply = false }
        while let step = next {
            next = nil
            let result = await runSingleStep(
                step, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation,
                reobserveAfter: false, asking: flow.question())
            if step.id == opening.id, mayRedecide, case let .failure(reason, userMessage, true, _) = result {
                turnUntoldFailure = userMessage
                return reason
            }
            guard await goesOn(after: result, generation: generation) else { return nil }
            let ceiling = min(turnDeadline, timeSource.now().advanced(by: ItemFlow.wait))
            var end: ItemFlow.Move = .wait
            while canContinueGeneration(generation) {
                if let update = try? await dependencies.observer.readNow(), canContinueGeneration(generation) {
                    currentObservation = update
                    end = flow.read(update.snapshot)
                    guard end == .wait else { break }
                }
                guard timeSource.now() < ceiling,
                      (try? await timeSource.sleep(timeSource.now().advanced(by: ItemFlow.pollInterval))) != nil else { break }
            }
            guard canContinueGeneration(generation) else { return nil }
            diagnose("item action=\(request.action.rawValue) stage=\(flow.stage.rawValue) move=\(end.name)")
            switch end {
            case let .run(action):
                var following = self.step(on: action, origin: .planner)
                // The menu's "Repostar" is the act the person has just said yes to.
                following.finishesWhatWasApproved = flow.stage == .choosing && lastApprovedStep == opening.id
                next = following
            case .done:
                await presentNotice(flow.doneMessage(), generation: generation, state: .acting)
                guard canContinueGeneration(generation) else { return nil }
                launchDetachedTeardownIfActive(generation: generation)
                await emitTiming(stage: .turnFinished, detail: "done")
                await transition(to: .idle, detail: nil, expectedGeneration: generation)
            case .wait, .stop:
                turnUntoldFailure = flow.unfinishedMessage()
                await endWithUntoldFailure(generation: generation)
            }
        }
        return nil
    }

    /// Opens the search, presses the result asked by position and hands the model only what has no local way.
    private func searchThenOrder(
        _ chain: SearchThenOrder, opening: ActionStep, transcript: Transcript,
        turnDeadline: ContinuousClock.Instant, executedSteps: inout Int, generation: UInt64
    ) async {
        if !wasDoneWhileSpeaking(opening) {
            let opened = await runSingleStep(
                opening, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation,
                reobserveAfter: false)
            guard await goesOn(after: opened, generation: generation) else { return }
        }

        let pick = chain.pick
        var watch = pick.map { SearchThenOrder.Watch(chain, $0.reference) }
        let ceiling = min(turnDeadline, timeSource.now().advanced(by: SearchThenOrder.resultsWait))
        var chosen: ElementID?
        var readings = 0
        watching: while canContinueGeneration(generation) {
            if let update = try? await dependencies.observer.readNow(), canContinueGeneration(generation) {
                currentObservation = update
                readings += 1
                switch watch?.read(update.snapshot) {
                case let .chosen(element):
                    chosen = element
                    break watching
                case .none?:
                    break watching
                case .waiting:
                    break
                case nil:
                    // No position asked: the model only needs the page to be there.
                    if chain.showsResults(update.snapshot) { break watching }
                }
            }
            guard timeSource.now() < ceiling,
                  (try? await timeSource.sleep(timeSource.now().advanced(by: SearchThenOrder.pollInterval))) != nil
            else { break }
        }
        guard canContinueGeneration(generation) else { return }
        let why = chosen == nil ? " reason=\(watch?.miss ?? "noPosition")" : ""
        diagnose("search then order chosen=\(chosen == nil ? "no" : "yes") readings=\(readings)\(why)")

        var left = chain.orders
        if let chosen {
            let pressed = await runSingleStep(
                step(on: .click(target: .element(chosen), button: .left, count: 1), origin: .planner),
                turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation,
                reobserveAfter: false)
            if case .failure(_, _, _, false) = pressed {
                // The press did not happen and nothing refused it: the whole order is still to do.
            } else {
                guard await goesOn(after: pressed, generation: generation) else { return }
                guard let after = pick?.after else {
                    launchDetachedTeardownIfActive(generation: generation)
                    await emitTiming(stage: .turnFinished, detail: "done")
                    await transition(to: .idle, detail: nil, expectedGeneration: generation)
                    return
                }
                left = after
            }
            _ = await readScreenAnew(generation: generation)
            guard canContinueGeneration(generation) else { return }
        }
        var rest = transcript
        rest.text = left
        // What is left may have a local way of its own ("rola pra baixo", "em tela cheia").
        if let steps = await localSteps(for: rest) {
            _ = await executeBatchRoute(
                transcript: rest, steps: steps, spokenReply: nil, turnDeadline: turnDeadline,
                executedSteps: &executedSteps, mayRedecide: false, generation: generation)
            return
        }
        await handOffToPlanner(transcript: rest, turnDeadline: turnDeadline, executedSteps: &executedSteps,
                               generation: generation, note: SearchThenOrder.resultsNote)
    }

    /// The router's own steps for words that need no model, on the screen in hand; nil when they do.
    private func localSteps(for transcript: Transcript) async -> [ActionStep]? {
        guard let local = dependencies.router as? any LeftoverRouting, local.hasLocalPath(transcript) else { return nil }
        let observation = currentObservation
        let context = RoutingContext(
            snapshot: typedIntoHiddenFields.annotating(observation?.snapshot), screenImage: observation?.image,
            history: await currentTurnHistory(), sessionOpen: true, snapshotGeneration: observation?.generation,
            screenImageFrameInPoints: observation?.imageFrameInPoints, observationMetadata: observation?.metadata)
        guard case let .local(steps, _)? = try? await dependencies.router.route(
            transcript: transcript, context: context), !steps.isEmpty else { return nil }
        return steps
    }

    /// A step on the screen in hand.
    private func step(on action: Action, origin: ActionOrigin) -> ActionStep {
        ActionStep(
            id: UUID(), action: action, origin: origin,
            provenance: TurnRouterEngine.provenance(
                for: action, snapshot: currentObservation?.snapshot, snapshotGeneration: currentObservation?.generation))
    }

    /// Whether the request goes on after a step of its own; when not, the turn is ended here as the step asks.
    private func goesOn(after result: StepFlowResult, generation: UInt64) async -> Bool {
        switch result {
        case .continueTurn:
            return true
        case .stopTurnInterrupted:
            launchDetachedTeardownIfActive(generation: generation)
        case .stopTurnCleanly, .stopTurnLimitReached:
            launchDetachedTeardownIfActive(generation: generation)
            await emitTiming(stage: .turnFinished, detail: result.isStopTurnLimitReached ? "limit" : "stopped")
            await transition(to: .idle, detail: nil, expectedGeneration: generation)
        case let .failure(_, userMessage, _, _):
            launchDetachedTeardownIfActive(generation: generation)
            await presentFailure(userMessage, generation: generation)
            guard canContinueGeneration(generation) else { return false }
            await emitTiming(stage: .turnFinished, detail: "failed")
            await transition(to: .idle, detail: nil, expectedGeneration: generation)
        }
        return false
    }

    /// The element of the screen in hand that `action` presses.
    private func elementPressed(by action: Action?) -> ScreenElement? {
        guard case let .performElementAction(id, _)? = action else { return nil }
        return currentObservation?.snapshot.elements.first { $0.id == id }
    }

    /// Whether the tab pressed is the one in front, on a screen read now: what is in hand after the press may be old
    /// or partial. Read once more when the screen does not say so yet. Without that proof nothing is closed.
    private func confirmsTabInFront(_ tab: ScreenElement?, generation: UInt64) async -> Bool {
        guard let tab else { return false }
        for wait in [0, 150] {
            guard let updated = try? await reobserveForLoop(after: .wait(milliseconds: wait), picture: false),
                  activeTurnGeneration == generation else { return false }
            currentObservation = updated
            observationLacksPicture = true
            if TabStrip.isInFront(tab, in: updated.snapshot) { return true }
        }
        return false
    }

    /// Whether what was in front on the screen the request was routed from still is, on a screen read now: its tab, or
    /// the window's title when no strip was read.
    private func confirmsPageStillInFront(generation: UInt64) async -> Bool {
        guard let before = currentObservation?.snapshot else { return false }
        if let tab = TabStrip.strips(in: before).filter({ !$0.isInPage }).flatMap(\.tabs).first(where: TabStrip.isSelected) {
            return await confirmsTabInFront(tab, generation: generation)
        }
        guard let updated = try? await reobserveForLoop(after: .wait(milliseconds: 0), picture: false),
              activeTurnGeneration == generation else { return false }
        currentObservation = updated
        observationLacksPicture = true
        guard updated.snapshot.app.pid == before.app.pid, let was = before.windowTitle, let now = updated.snapshot.windowTitle else { return false }
        return TabSearch.comparable(was) == TabSearch.comparable(now)
    }

    private func executePlannerLoop(
        transcript: Transcript,
        initialStream: AsyncThrowingStream<PlannedStep, Error>,
        initialScreenTextInPrompt: Bool,
        turnDeadline: ContinuousClock.Instant,
        executedSteps: inout Int,
        mayReplanAfterFailure: Bool,
        // The model answers once; when that does not finish the request, this is what the person is told.
        onlyAnswer: String? = nil,
        generation: UInt64
    ) async {
        var iteration = 0
        defer { closeEarlyRound(iteration + 1, turn: generation) }
        let asksAhead = dependencies.observer is any EarlyReadingObserver && dependencies.router is any EarlyRoundPlanning
        var currentStream: AsyncThrowingStream<PlannedStep, Error>? = initialStream
        var streamScreenTextInPrompt = initialScreenTextInPrompt
        var failureReplanUsed = !mayReplanAfterFailure
        // A step of this request ran while the person still spoke: something was done, though no step runs now.
        var foundDoneWhileSpeaking = false
        var pendingFailureReplanReason: String?
        // Why a step was refused, until another step works or the person has been told.
        var untoldRefusal: String?
        // What the person was last told a failed step meant, for when no new plan follows.
        var lastFailureMessage: String?
        // Why the planner said the request cannot be done; shown on the pill.
        var cannotReason: String?
        // The whole answer to a question, once its line closed.
        var finalAnswer: PlannerAnswer?
        // Hard ceiling on `continuePlanner` calls per turn (brief R4): at most `maxSteps + 1`.
        // The clock alone is not a bound — an empty immediate stream spins the loop until the
        // deadline (probe S5: 277,826 calls in ~700 ms).
        var continueCalls = 0
        let maxContinueCalls = configuration.maxStepsPerTurn + 1
        // Executable actions seen in the current stream iteration; reset per iteration and
        // used to detect a planner that keeps answering without making any progress.
        var streamExecutableActions = 0
        var consecutiveNoProgress = 0
        // A planner step of THIS turn already wrote a long text (`PlannerRoundPolicy`): after it, a failed step
        // ends the turn instead of a new round, which would write the text again (field log 5.0, 21/12/2026).
        var wroteLongText = false
        // M8: a step of the plan could not be read. The steps after it in the same answer are kept, not run
        // blind, and ONE new round is asked for that step; the kept steps run after it (`answerThenKept`).
        var unreadableRepairUsed = false
        var pendingPlannerNote: String?
        var pendingKeptSteps: [PlannedStep]?
        var keptStepIDs: Set<UUID> = []
        // M1: one new try per round when a call writes nothing in time (`TextModelRetry`: the next text model, or
        // the same one on a new connection). The round whose new try is spent.
        var lateRetryRound: Int?
        // What the round now being read was asked with, to ask it again the same way.
        var roundReplanReason: String?
        var roundPlannerNote: String?
        var roundKeptSteps: [PlannedStep]?
        // M8: a step was kept from writing into the item already open; the one new round for it is spent.
        var newItemRepairUsed = false
        // M13: what the person was told a failed step meant, while no step after it has worked.
        // A step the request was decided again for already failed: `done` with nothing after it is no answer.
        var unrecoveredFailure = turnUntoldFailure
        // The first answer may be a plan drafted while the person spoke, on a screen read before this one. Its
        // steps carry that screen's generation, and none runs before it holds on the screen in front.
        let routedGeneration = currentObservation?.generation
        let routedScreen = currentObservation?.snapshot
        var draftMovedFocus = false
        var draftScreenScored = false
        // A request to play something is done when it plays (`PlaybackRequest`). Nil `soundBefore`: not such a
        // request, or the system cannot say, and `done` is taken as it is.
        let soundBefore = PlaybackRequest.mightAsk(transcript.text)
            ? await dependencies.mediaPlayback?.isAudioPlaying() : nil
        let screenBefore = currentObservation?.snapshot
        let stepsBefore = executedSteps
        // A click of this request landed on something that may start the media.
        var actedOnThePage = false
        // "Toca Queen e abre o Notas": the sound does not end this one, and one click left over from before it is forgiven.
        let restAfterPlaying = soundBefore == false ? PlaybackRequest.orderAfterPlaying(transcript.text) : nil
        let soundIsAllItAsks = PlaybackRequest.asksOnlyToPlay(transcript.text)
        var forgaveAClick = false
        var playbackRounds = 0
        var opened: [Action] = []
        /// The last step that acted; a wait does not count.
        var lastActed: Action?
        // The same step with where it was taken, so that a new round does not do it again.
        var worked: [RepeatedStepGuard.Worked] = []
        var repeatRefused = false
        // The screen before the last page was opened, and whether its results were already waited for.
        var screenBeforeOpening: AccessibilitySnapshot?
        var resultsAwaited = false
        var waits = WaitingAnswers(request: transcript.text)

        while let stream = currentStream, !Task.isCancelled, activeTurnGeneration == generation {
            if timeSource.now() >= turnDeadline {
                await handleTurnLimitReached(message: appText("Atingi o limite de tempo deste turno.", "I reached the time limit for this request."), generation: generation)
                return
            }
            if executedSteps >= configuration.maxStepsPerTurn {
                await handleTurnLimitReached(message: appText("Atingi o limite de passos deste turno.", "I reached the step limit for this request."), generation: generation)
                return
            }

            var sawTerminal = false
            var shouldAskAndListen = false
            // The model's question, for the pill: what is spoken is also written.
            var askedQuestion: String?
            var shouldReplan = false
            // A step of this answer changed the screen. The answer goes on (its `done`, the text it is writing,
            // the keys after a Cmd+N were planned for that new screen); only a step that points at the old
            // screen (an element or a point) ends it, and the next round plans from the new one.
            var screenChangedSinceAnswer = false
            var waitedThisAnswer = false
            var actedThisAnswer = false
            var clickedThePage = false
            let screenWhenAnswered = currentObservation?.snapshot
            waits.see(screenWhenAnswered)
            // Read ahead only where the next round can be asked for early.
            let answer = asksAhead ? PlannerAnswerAhead(stream) : nil
            var stepsTaken = 0
            // Lines of this answer that could not be read; with no step at all, no new round is asked for.
            var streamLineErrors = 0
            // Steps the model wrote in THIS answer that started on the screen (the request's own local steps do not
            // count: they are in the history the new try is asked with). While it is 0, a late answer can be asked
            // again without repeating anything that acted.
            var modelStepsRunThisAnswer = 0
            // What of this answer already ran, and the fields it typed into since a step that can move things.
            var ranThisAnswer: [Action] = []
            var writtenFields: [ScreenElement] = []
            // M8: the unreadable lines of this answer, and what came after the first one (held, not run).
            var unreadableLines: [PlannerLineError] = []
            var heldAfterUnreadable: [PlannedStep] = []
            // What the model answered in this round, for the log: verbs and a size, never the text.
            var replyVerbs: [String] = []
            var replyCharacters = 0
            var replyFromModel = false
            var growingReply: GrowingReply?
            defer {
                growingReply?.cancel()
                if growingReply != nil, activeTurnGeneration == generation { speakingNow = nil }
            }
            let replyRound = iteration
            defer {
                if replyFromModel {
                    diagnose(LoopDiagnostics.plannerReplyLine(round: replyRound, verbs: replyVerbs, characters: replyCharacters))
                }
            }

            do {
                reading: for try await plannedStep in answer?.steps ?? stream {
                    stepsTaken += 1
                    try Task.checkCancellation()
                    guard activeTurnGeneration == generation else { return }

                    if activeTurnClock?.sawFirstPlannerLine == false {
                        activeTurnClock?.sawFirstPlannerLine = true
                        await emitTiming(stage: .firstPlannerLine, detail: "iter:\(iteration)")
                    }

                    switch plannedStep {
                    case let .action(step) where keptStepIDs.contains(step.id):
                        // Kept from an earlier answer (M8): already counted in that answer's reply line.
                        break
                    case let .action(step) where step.origin == .planner:
                        replyFromModel = true
                        replyVerbs.append(LoopDiagnostics.verb(of: step.action))
                        replyCharacters += ((try? step.action.line)?.count ?? 0) + 1
                    case .control(.done):
                        replyFromModel = true
                        replyVerbs.append("done")
                        replyCharacters += 5
                    case .control(.ask):
                        replyFromModel = true
                        replyVerbs.append("ask")
                    case .control(.cannot):
                        replyFromModel = true
                        replyVerbs.append("cannot")
                    case let .control(.answer(answer)):
                        replyFromModel = true
                        replyVerbs.append("answer")
                        replyCharacters += answer.text.count
                    case .lineError:
                        replyFromModel = true
                        replyVerbs.append("invalid")
                    case .action, .answering:
                        break
                    }

                    if case let .answering(answer) = plannedStep {
                        // A step refused on the way is what the person will be told: no answer is begun over it.
                        guard untoldRefusal == nil, unreadableLines.isEmpty else { continue }
                        let visible = await showAnswer(answer, isComplete: false, generation: generation)
                        // Never start reading an unfinished screen interpretation, an action
                        // result or a retry. Wait for the approved final answer in those cases.
                        if !answer.readsScreen, !streamScreenTextInPrompt, !actedThisAnswer,
                           executedSteps == 0, iteration == 0, onlyAnswer == nil,
                           configuration.speakReplies, !configuration.silentMode,
                           let visible, let prefix = GrowingReply.settledPrefix(visible),
                           let pipeline = invocationVoicePipeline, canContinueGeneration(generation) {
                            if growingReply == nil {
                                growingReply = await pipeline.startReply(prefix)
                            } else {
                                growingReply?.extend(prefix)
                            }
                            if growingReply != nil, canContinueGeneration(generation) { speakingNow = prefix }
                        }
                        continue
                    }

                    if case let .lineError(lineError) = plannedStep {
                        streamLineErrors += 1
                        if unreadableRepairUsed {
                            // The one new round for an unreadable step is spent: stop here, before anything
                            // after this line runs.
                            diagnose("planner round=\(iteration) unreadable step again line=\(lineError.lineNumber); turn stopped")
                            launchDetachedTeardownIfActive(generation: generation)
                            await presentFailure(PlannerRoundPolicy.unreadableAgainMessage(), generation: generation)
                            guard canContinueGeneration(generation) else { return }
                            await emitTiming(stage: .turnFinished, detail: "failed")
                            await transition(to: .idle, detail: nil, expectedGeneration: generation)
                            return
                        }
                        // M8: the steps after an unreadable one may depend on it (a new document before the text
                        // written into it): from here on they are kept, not run, and decided at the answer's end.
                        unreadableLines.append(lineError)
                        continue
                    }
                    if !unreadableLines.isEmpty {
                        switch plannedStep {
                        case .action:
                            heldAfterUnreadable.append(plannedStep)
                            continue
                        case .control(.done):
                            heldAfterUnreadable.append(plannedStep)
                            break reading
                        case .control, .lineError, .answering:
                            // `ask`, `answer` and `cannot` end the turn with words of their own, as before.
                            heldAfterUnreadable.removeAll()
                            unreadableLines.removeAll()
                        }
                    }

                    switch plannedStep {
                    case .control(.done):
                        sawTerminal = true
                        break

                    case let .control(.ask(question)):
                        sawTerminal = true
                        shouldAskAndListen = true
                        // N2: never ask for what is never filled in; what is left of the question, or the notice.
                        let asked = withheldDataFiltered(question)
                        let shown = AnswerText.withoutPasswords(asked.map(withheldDataPrefixed) ?? withheldDataAlone())
                        askedQuestion = shown
                        turnReply = .asked(shown)
                        // M17: the next request is the answer to this question.
                        openQuestion = OpenQuestion(
                            request: turnConversation?.request ?? transcript.text,
                            exchanges: turnConversation?.exchanges ?? [],
                            question: asked ?? shown,
                            speaker: currentSpeaker,
                            expiresAt: timeSource.now().advanced(by: Self.openQuestionLifetime)
                        )
                        await speakReply(shown, generation: generation)
                        break

                    case let .control(.cannot(reason)):
                        sawTerminal = true
                        cannotReason = AnswerText.withoutPasswords(Self.visiblePlannerReason(reason))
                        break

                    case let .control(.answer(answer)):
                        sawTerminal = true
                        finalAnswer = answer
                        break

                    case .lineError, .answering:
                        // Handled above (M8); never reached.
                        continue

                    case let .action(step) where wasDoneWhileSpeaking(step):
                        foundDoneWhileSpeaking = true
                        continue

                    case .action(var step):
                        let isDraftStep = step.origin == .planner && Self.isPlanned(step, before: routedGeneration)
                        if isDraftStep {
                            if !draftScreenScored {
                                draftScreenScored = true
                                scoreScreenOfDraft(step)
                            }
                            guard let carried = draftStepCarriedOver(
                                step, routed: routedScreen, focusIsThePlanned: !draftMovedFocus
                            ) else {
                                diagnose("planner draft cut action=\(LoopDiagnostics.verb(of: step.action)): "
                                    + "it does not hold on the screen in front")
                                shouldReplan = true
                                break
                            }
                            step = carried
                        } else if screenChangedSinceAnswer || keptStepIDs.contains(step.id), step.origin != .fastPath,
                           PlannerRoundPolicy.pointsAtEarlierScreen(step.action) {
                            // M11: cut only when the change touched what the step points at (gone, moved, another
                            // role). A new value elsewhere (a calculator's display) leaves it as it was planned.
                            guard let carried = plannerStepCarriedOver(step, written: writtenFields) else {
                                diagnose("planner round=\(iteration) cut: step for the screen before the last change")
                                pendingPlannerNote = PlannerRoundPolicy.joinedNotes(
                                    pendingPlannerNote, PlannerRoundPolicy.cutAnswerNote(ran: ranThisAnswer)
                                )
                                shouldReplan = true
                                break
                            }
                            if carried.provenance?.snapshotGeneration != step.provenance?.snapshotGeneration {
                                diagnose("planner round=\(iteration) step kept after the screen change: its target did not change")
                            }
                            step = carried
                        }
                        if soundBefore != nil, step.origin == .planner, case .wait = step.action,
                           case let .openURL(url)? = lastActed {
                            // A guessed pause for a page to load: read it until its results are there.
                            if resultsAwaited {
                                _ = await readScreenAnew(generation: generation)
                            } else {
                                resultsAwaited = true
                                await awaitResults(of: url, before: screenBeforeOpening, turnDeadline: turnDeadline,
                                                   generation: generation)
                            }
                            guard activeTurnGeneration == generation else { return }
                            waitedThisAnswer = true
                            screenChangedSinceAnswer = true
                            streamExecutableActions += 1
                            continue
                        }
                        if let openItem = openItemWriteRefusal(for: step) {
                            // M8: the request asks for a new item and this step would write into the one already
                            // open, with text in it. It never runs; one new round is told to create the item first.
                            let verb = LoopDiagnostics.verb(of: step.action)
                            turnRefusedOpenItem = openItem
                            let outcome: ActionOutcome = .failed(reason: Self.newItemNotCreatedReason)
                            await dependencies.journal.record(step: step, outcome: outcome, duration: .zero, effectApplied: false)
                            await dependencies.eventBus.publish(.stepFinished(step, outcome))
                            guard activeTurnGeneration == generation else { return }
                            guard !newItemRepairUsed, let kind = turnRequestedNewItem else {
                                diagnose("step refused action=\(verb) reason=newItemNotCreated again; turn stopped")
                                launchDetachedTeardownIfActive(generation: generation)
                                await presentFailure(SpokenMessages.newItemNotCreated(), generation: generation)
                                guard canContinueGeneration(generation) else { return }
                                await emitTiming(stage: .turnFinished, detail: "failed")
                                await transition(to: .idle, detail: nil, expectedGeneration: generation)
                                return
                            }
                            newItemRepairUsed = true
                            diagnose("step refused action=\(verb) reason=newItemNotCreated kind=\(kind.rawValue); one new round")
                            pendingPlannerNote = PlannerRoundPolicy.joinedNotes(
                                pendingPlannerNote, PlannerRoundPolicy.newItemFirstNote(kind: kind, refusedVerb: verb)
                            )
                            shouldReplan = true
                            break
                        }
                        if step.origin == .planner, !keptStepIDs.contains(step.id), RepeatedStepGuard.refuses(
                            step.action, scene: scene(of: step.action, on: currentObservation),
                            focusTakesText: focusTakesText, after: worked.last, before: worked.dropLast(), round: iteration,
                            request: transcript.text
                        ) {
                            // Never run and never in the journal: the history already has the step, as done.
                            let verb = LoopDiagnostics.verb(of: step.action)
                            if repeatRefused {
                                // Asked once more, the model still sees nothing else to do: the request ends, and the person is told.
                                diagnose("step refused action=\(verb) reason=repeated again; turn finished")
                                await presentNotice(SpokenMessages.repeatedOnce(times: RepeatedStepGuard.timesAsked(transcript.text) ?? 1), generation: generation, state: .acting)
                                sawTerminal = true
                                break
                            }
                            repeatRefused = true
                            diagnose("step refused action=\(verb) reason=repeated; one new round")
                            pendingPlannerNote = PlannerRoundPolicy.joinedNotes(
                                pendingPlannerNote, RepeatedStepGuard.note(for: step.action, request: transcript.text)
                            )
                            shouldReplan = true
                            break
                        }
                        if await shouldHandOffCommandNToPlanner(before: step, generation: generation) {
                            guard activeTurnGeneration == generation else { return }
                            continue
                        }
                        streamExecutableActions += 1
                        if step.origin != .fastPath { modelStepsRunThisAnswer += 1 }
                        let writtenField = fieldWritten(by: step.action)
                        if case .openURL = step.action {
                            screenBeforeOpening = currentObservation?.snapshot
                            resultsAwaited = false
                        }
                        let doneBefore = executedSteps
                        // Silent before a request to play: from the first step that acts on, sound is the proof that it is done.
                        let asksToPlay = soundBefore == false && step.origin == .planner
                            && PlaybackRequest.asks(transcript.text, opened: opened)
                        let waitsForSound = asksToPlay && soundIsAllItAsks
                        if waitsForSound, actedOnThePage, await dependencies.mediaPlayback?.isAudioPlaying() == true {
                            await finishPlaying(round: iteration, generation: generation)
                            return
                        }
                        let mayStartTheMedia = mayStartTheMedia(step.action)
                        // A local step of a compound request came from no prompt at all: no screen text
                        // went into it, exactly as for the same step on the `.local` route.
                        let flow = await runSingleStep(
                            step,
                            turnDeadline: turnDeadline,
                            executedSteps: &executedSteps,
                            generation: generation,
                            // A draft read the earlier screen, whatever this one carries.
                            screenTextInPrompt: step.origin == .fastPath ? false : streamScreenTextInPrompt || isDraftStep,
                            next: answer.flatMap { answer in
                                // After a click of a request to play, the answer is held until the wait for the sound is over,
                                // and dropped with the request if it plays.
                                mayAskAhead(after: step, continueCalls: continueCalls) && onlyAnswer == nil ? NextRoundAhead(
                                    transcript: transcript, step: step, round: iteration + 1,
                                    executedSteps: doneBefore + 1, turnDeadline: turnDeadline, generation: generation,
                                    answer: answer, taken: stepsTaken
                                ) : nil
                            }
                        )
                        switch flow {
                        case .continueTurn:
                            untoldRefusal = nil
                            // A wait does nothing on the screen: it does not make up for a step that failed (M13).
                            if case .wait = step.action {} else { unrecoveredFailure = nil }
                            if isDraftStep, PlannerRoundPolicy.movesFocus(step.action) { draftMovedFocus = true }
                            if step.origin != .fastPath, PlannerRoundPolicy.writesLongText(step.action) {
                                wroteLongText = true
                            }
                            ranThisAnswer.append(step.action)
                            switch step.action {
                            case .openURL, .openApplication: opened.append(step.action)
                            default: break
                            }
                            if case .wait = step.action {
                                waitedThisAnswer = true
                            } else {
                                lastActed = step.action
                                worked.append(RepeatedStepGuard.Worked(
                                    action: step.action, scene: turnScenes[step.id] ?? StepScene(),
                                    changedScreen: lastStepChangedScreen, round: iteration, byModel: step.origin != .fastPath
                                ))
                                actedThisAnswer = true
                            }
                            if asksToPlay, mayStartTheMedia {
                                actedOnThePage = true
                                clickedThePage = true
                                if waitsForSound, await playbackStarted(
                                    soundBefore: false, screenBefore: screenBefore, acted: true, turnDeadline: turnDeadline,
                                    generation: generation, wait: PlaybackRequest.clickWait
                                ) {
                                    await finishPlaying(round: iteration, generation: generation)
                                    return
                                }
                                guard canContinueGeneration(generation) else { return }
                            }
                            if let turnSkip, step.origin != .fastPath,
                               turnSkip.isDone(on: currentObservation?.snapshot, at: timeSource.now()) {
                                diagnose("planner round=\(iteration) the media went as far as asked; turn finished")
                                launchDetachedTeardownIfActive(generation: generation)
                                await emitTiming(stage: .turnFinished, detail: "done")
                                await transition(to: .idle, detail: nil, expectedGeneration: generation)
                                return
                            }
                            switch step.action {
                            case .typeText: if let writtenField { writtenFields.append(writtenField) }
                            case .wait, .moveMouse: break
                            default: writtenFields.removeAll()
                            }
                            // The request's own local steps cite no element, so a new screen does not
                            // make the ones after them stale: they run in order (open, then Cmd+N).
                            if currentObservation?.elementsInvalidated == true, step.origin != .fastPath {
                                screenChangedSinceAnswer = true
                            }
                        case .stopTurnCleanly, .stopTurnLimitReached:
                            launchDetachedTeardownIfActive(generation: generation)
                            await emitTiming(
                                stage: .turnFinished,
                                detail: flow.isStopTurnLimitReached ? "limit" : "stopped"
                            )
                            await transition(to: .idle, detail: nil, expectedGeneration: generation)
                            return
                        case .stopTurnInterrupted:
                            launchDetachedTeardownIfActive(generation: generation)
                            return
                        case let .failure(reason, userMessage, _, refused):
                            // The click before this one may have been the one: a page that opens takes away what was planned on it.
                            if waitsForSound, actedOnThePage, await playbackStarted(
                                soundBefore: false, screenBefore: screenBefore, acted: true, turnDeadline: turnDeadline,
                                generation: generation, wait: PlaybackRequest.clickWait
                            ) {
                                await finishPlaying(round: iteration, generation: generation)
                                return
                            }
                            if let restAfterPlaying, asksToPlay, clickedThePage, !forgaveAClick, !refused,
                               PlaybackRequest.isAClick(step.action), await playbackStarted(
                                   soundBefore: false, screenBefore: screenBefore, acted: true, turnDeadline: turnDeadline,
                                   generation: generation, wait: PlaybackRequest.clickWait
                               ) {
                                // Not a failure to tell: the media opened over what this click was planned on. On to the rest.
                                diagnose("planner round=\(iteration) it plays; on to the rest of the request")
                                forgaveAClick = true
                                pendingFailureReplanReason = reason
                                pendingPlannerNote = PlannerRoundPolicy.joinedNotes(
                                    pendingPlannerNote, PlaybackRequest.playsNote(rest: restAfterPlaying))
                                shouldReplan = true
                                break
                            }
                            guard canContinueGeneration(generation) else { return }
                            if wroteLongText, !refused {
                                // The text asked for is already on the screen. A new round would plan the
                                // request again from the start and write it a second time (5.0): end here,
                                // and say what is done and that the step after it did not work.
                                diagnose("planner round=\(iteration) failed after the long text; no new round")
                                launchDetachedTeardownIfActive(generation: generation)
                                await presentFailure(PlannerRoundPolicy.failedAfterWritingMessage(), generation: generation)
                                guard canContinueGeneration(generation) else { return }
                                await emitTiming(stage: .turnFinished, detail: "failed")
                                await transition(to: .idle, detail: nil, expectedGeneration: generation)
                                return
                            }
                            guard !failureReplanUsed else {
                                launchDetachedTeardownIfActive(generation: generation)
                                await presentFailure(userMessage, generation: generation)
                                guard canContinueGeneration(generation) else { return }
                                await emitTiming(stage: .turnFinished, detail: "failed")
                                await transition(to: .idle, detail: nil, expectedGeneration: generation)
                                return
                            }
                            failureReplanUsed = true
                            if refused { untoldRefusal = userMessage }
                            lastFailureMessage = userMessage
                            unrecoveredFailure = userMessage
                            pendingFailureReplanReason = reason
                            shouldReplan = true
                        }
                    }

                    if sawTerminal || shouldReplan {
                        break
                    }
                }
            } catch is CancellationError {
                launchDetachedTeardownIfActive(generation: generation)
                await emitTiming(stage: .turnFinished, detail: cancellationFinishDetail(generation: generation))
                return
            } catch VersaillesError.cancelled {
                launchDetachedTeardownIfActive(generation: generation)
                await emitTiming(stage: .turnFinished, detail: cancellationFinishDetail(generation: generation))
                return
            } catch {
                guard !Task.isCancelled, activeTurnGeneration == generation else { return }
                var message = SpokenMessages.textModelFailure(error)
                if TextModelRetry.isLate(error) {
                    if lateRetryRound == replyRound {
                        diagnose("planner round=\(replyRound) first text late attempt=2; no new try")
                        message = TextModelRetry.lateAgainMessage()
                    } else if modelStepsRunThisAnswer == 0 {
                        // M1, widened: nothing of this answer acted, so asking the same round
                        // again repeats nothing; the steps done before it are in the history the round is asked
                        // with. One new try per round, on the next text model in the list, or on the same one on a
                        // connection of its own (`TextModelRetry`). The pill says so meanwhile; the turn's own time
                        // limit still bounds the whole.
                        lateRetryRound = replyRound
                        let (context, textInPrompt) = await plannerRoundContext(
                            iteration: replyRound, replanReason: roundReplanReason, note: roundPlannerNote,
                            executedSteps: executedSteps, turnDeadline: turnDeadline
                        )
                        guard canContinueGeneration(generation) else { return }
                        await showThinking(detail: TextModelRetry.retryingMessage(), expectedGeneration: generation)
                        let router = dependencies.router
                        let retried = try? await TextModelRetry.$isSecondAttempt.withValue(true) {
                            try await router.continuePlanner(transcript: transcript, context: context)
                        }
                        guard !Task.isCancelled, activeTurnGeneration == generation else { return }
                        if let retried {
                            diagnose("planner round=\(replyRound) first text late attempt=1; new try attempt=2 "
                                + "kind=\(TextModelRetry.kind(of: error)) steps-before=\(executedSteps)")
                            currentStream = roundKeptSteps.map { PlannerRoundPolicy.answerThenKept(retried, kept: $0) }
                                ?? retried
                            streamScreenTextInPrompt = textInPrompt
                            continue
                        }
                        diagnose("planner round=\(replyRound) new try attempt=2 not started")
                    } else {
                        diagnose("planner round=\(replyRound) late after \(modelStepsRunThisAnswer) step(s) of this answer; no new try")
                    }
                }
                launchDetachedTeardownIfActive(generation: generation)
                // The text model's own reason (too slow, down, refused key, unreadable answer), never "thinking"
                // without end nor a generic sentence.
                await publishFailure(
                    error, detail: appText("Não consegui preparar as ações.", "I couldn't prepare the actions."),
                    message: message, expectedGeneration: generation
                )
                await emitTiming(stage: .turnFinished, detail: "error")
                return
            }

            // Release the consumed stream promptly before starting the next iteration.
            currentStream = nil
            answer?.stop()

            // The same key over and over: what was asked is done, and the model does not see it. Nothing to tell the person.
            if !sawTerminal, !shouldReplan, unreadableLines.isEmpty,
               RepeatedStepGuard.onlyRepeatsAKey(worked, round: iteration, request: transcript.text) {
                diagnose("planner round=\(iteration) the same key alone again; turn finished")
                sawTerminal = true
            }

            if !unreadableLines.isEmpty, !sawTerminal, !shouldReplan {
                let heldActions = heldAfterUnreadable.filter { if case .action = $0 { true } else { false } }
                if heldActions.isEmpty, streamExecutableActions == 0 {
                    // Nothing readable at all in this answer: it ends as before (no new round for unreadable
                    // lines only, `done` after them is a `done` with nothing done).
                    if heldAfterUnreadable.contains(.control(.done)) { sawTerminal = true }
                } else {
                    unreadableRepairUsed = true
                    pendingPlannerNote = PlannerRoundPolicy.unreadableStepNote(lines: unreadableLines, kept: heldAfterUnreadable)
                    pendingKeptSteps = heldAfterUnreadable
                    shouldReplan = true
                    let keptVerbs = heldAfterUnreadable.map { step -> String in
                        switch step {
                        case let .action(action): LoopDiagnostics.verb(of: action.action)
                        case .control(.done): "done"
                        default: "other"
                        }
                    }
                    diagnose(
                        "planner round=\(iteration) unreadable step line=\(unreadableLines[0].lineNumber); "
                            + "kept=[\(keptVerbs.joined(separator: ","))]; one new round"
                    )
                }
            }

            // The request's own local steps are done and only "write …" is left: write it straight into
            // the note they created instead of planning the screen.
            if !sawTerminal, !shouldReplan, iteration == 0, streamExecutableActions > 0,
               pendingFailureReplanReason == nil,
               let outcome = await directWriteIfReady(
                   transcript: transcript, turnDeadline: turnDeadline,
                   executedSteps: &executedSteps, generation: generation
               ) {
                switch outcome {
                case .stopped:
                    return
                case .finished:
                    guard canContinueGeneration(generation) else { return }
                    launchDetachedTeardownIfActive(generation: generation)
                    await emitTiming(stage: .turnFinished, detail: "done")
                    await transition(to: .idle, detail: nil, expectedGeneration: generation)
                    return
                }
            }

            if !sawTerminal, !shouldReplan, streamExecutableActions == 0, streamLineErrors > 0 {
                // An answer of unreadable lines only (`[invalid,invalid,…]`): asking again would pay a whole
                // new answer, often the same long text broken the same way (5.0, 5.1). End the turn instead.
                diagnose("planner round=\(iteration) unreadable answer lines=\(streamLineErrors); no new round")
                launchDetachedTeardownIfActive(generation: generation)
                await presentFailure(
                    executedSteps == 0 ? SpokenMessages.plannerGaveNoAction() : PlannerRoundPolicy.unreadableAfterStepsMessage(),
                    generation: generation
                )
                guard canContinueGeneration(generation) else { return }
                await emitTiming(stage: .turnFinished, detail: "nothing-done")
                await transition(to: .idle, detail: nil, expectedGeneration: generation)
                return
            }

            if !sawTerminal {
                // No-progress detection: a stream that produced no executable action and
                // does not end with a terminal control made no forward progress. Two in a
                // row end the turn with "nothing done" instead of replanning forever.
                if streamExecutableActions == 0 {
                    consecutiveNoProgress += 1
                } else {
                    consecutiveNoProgress = 0
                }
                streamExecutableActions = 0
                if consecutiveNoProgress >= 2 {
                    launchDetachedTeardownIfActive(generation: generation)
                    // On the pill too: a spoken-only reply is lost in silent mode.
                    await presentFailure(SpokenMessages.plannerGaveNoAction(), generation: generation)
                    guard canContinueGeneration(generation) else { return }
                    await emitTiming(stage: .turnFinished, detail: "nothing-done")
                    await transition(to: .idle, detail: nil, expectedGeneration: generation)
                    return
                }
            } else {
                streamExecutableActions = 0
            }

            if shouldAskAndListen {
                guard !Task.isCancelled, activeTurnGeneration == generation else { return }
                await emitTiming(stage: .turnFinished, detail: "ask")
                // L-R7-2: recheck after the timing await before reopening listening.
                guard canContinueGeneration(generation) else { return }
                if configuration.reopenListeningOnAsk {
                    // The question stays in the listening pill until the person answers or closes it.
                    await transition(to: .listening, detail: askedQuestion, expectedGeneration: generation)
                    guard canContinueGeneration(generation) else { return }
                    do {
                        try await dependencies.voice.startListening(
                            locale: configuration.defaultLocale,
                            format: configuration.defaultAudioFormat
                        )
                    } catch {
                        guard canContinueGeneration(generation) else { return }
                        await publishFailure(error, detail: appText("Não consegui retomar a escuta.", "I couldn't start listening again."), expectedGeneration: generation)
                    }
                } else {
                    launchDetachedTeardownIfActive(generation: generation)
                    // No microphone to reopen (text mode, voice off): the question is written on the pill, which
                    // holds it readable before it goes back to idle. A question is no failure: no error icon and
                    // nothing to try again.
                    // (It was already spoken when it was asked.)
                    if let askedQuestion {
                        await presentNotice(askedQuestion, generation: generation, state: .interrupted, speak: false)
                    }
                    guard canContinueGeneration(generation) else { return }
                    await transition(to: .idle, detail: nil, expectedGeneration: generation)
                }
                return
            }

            if sawTerminal, let cannotReason {
                launchDetachedTeardownIfActive(generation: generation)
                // A step refused on the way is the more specific reason.
                await presentFailure(untoldRefusal ?? onlyAnswer ?? cannotReason, generation: generation)
                guard canContinueGeneration(generation) else { return }
                await emitTiming(stage: .turnFinished, detail: "cannot")
                await transition(to: .idle, detail: nil, expectedGeneration: generation)
                return
            }

            if sawTerminal, let finalAnswer {
                launchDetachedTeardownIfActive(generation: generation)
                var answered = false
                if let untoldRefusal {
                    await presentFailure(untoldRefusal, generation: generation)
                } else if let shown = await showAnswer(finalAnswer, isComplete: true, generation: generation) {
                    answered = true
                    turnReply = .answered(shown)
                    if var reply = growingReply {
                        guard canContinueGeneration(generation) else { return }
                        reply.extend(shown)
                        speakingNow = shown
                        await dependencies.eventBus.publish(.assistantSpeech(shown))
                        await reply.finish()
                    } else {
                        await speakReply(shown, generation: generation)
                    }
                } else {
                    // Nothing in it could be shown.
                    await presentFailure(SpokenMessages.plannerGaveNoAction(), generation: generation)
                }
                guard canContinueGeneration(generation) else { return }
                await emitTiming(stage: .turnFinished, detail: answered ? "answered" : "failed")
                await transition(to: .idle, detail: nil, expectedGeneration: generation)
                return
            }

            // The one answer of a request that gets only one: a question or an answer to the person ended above.
            if let onlyAnswer, !sawTerminal || cannotReason != nil || executedSteps == stepsBefore || unrecoveredFailure != nil {
                diagnose("planner had one answer and did not finish; told the person")
                launchDetachedTeardownIfActive(generation: generation)
                await presentFailure(untoldRefusal ?? onlyAnswer, generation: generation)
                guard canContinueGeneration(generation) else { return }
                await emitTiming(stage: .turnFinished, detail: "failed")
                await transition(to: .idle, detail: nil, expectedGeneration: generation)
                return
            }

            if sawTerminal, let soundBefore, untoldRefusal == nil, unrecoveredFailure == nil,
               PlaybackRequest.asks(transcript.text, opened: opened) {
                // The first `done` right after only opening a search is wrong on its face: on to the results.
                // Not when what was opened came after the playing: "toca Queen e abre o Notas".
                let looking = playbackRounds == 0 && PlaybackRequest.onlyLooked(lastActed)
                    && !(restAfterPlaying != nil && actedOnThePage)
                var playing = false
                if !looking {
                    playing = await playbackStarted(
                        soundBefore: soundBefore, screenBefore: screenBefore, acted: executedSteps > 0,
                        turnDeadline: turnDeadline, generation: generation
                    )
                }
                guard canContinueGeneration(generation) else { return }
                if !playing, playbackRounds < PlaybackRequest.extraRounds {
                    // The model's `done` is not believed: one more round, from the screen as it is now.
                    playbackRounds += 1
                    diagnose("planner done with nothing playing; new round \(playbackRounds)")
                    if !looking {
                        pendingPlannerNote = PlannerRoundPolicy.joinedNotes(pendingPlannerNote, PlaybackRequest.note)
                    }
                    consecutiveNoProgress = 0
                    sawTerminal = false
                } else if !playing {
                    diagnose("planner done with nothing playing; told the person")
                    launchDetachedTeardownIfActive(generation: generation)
                    await presentFailure(
                        PlaybackRequest.notPlayingMessage(opened: executedSteps > 0), generation: generation)
                    guard canContinueGeneration(generation) else { return }
                    await emitTiming(stage: .turnFinished, detail: "failed")
                    await transition(to: .idle, detail: nil, expectedGeneration: generation)
                    return
                }
            }

            if sawTerminal {
                launchDetachedTeardownIfActive(generation: generation)
                if let untoldRefusal {
                    await presentFailure(untoldRefusal, generation: generation)
                    guard canContinueGeneration(generation) else { return }
                } else if let unrecoveredFailure {
                    // M13: `done` after a failed step and nothing that worked since (`[wait, done]`): never "Pronto".
                    diagnose("planner done after a failed step; told the person")
                    await presentFailure(
                        withheldDataPrefixed(SpokenMessages.requestNotFinished(reason: unrecoveredFailure)),
                        generation: generation
                    )
                    guard canContinueGeneration(generation) else { return }
                    let finished = "failed"
                    await emitTiming(stage: .turnFinished, detail: finished)
                    await transition(to: .idle, detail: nil, expectedGeneration: generation)
                    return
                } else if executedSteps == 0, !foundDoneWhileSpeaking {
                    // `done` before a single step was tried: the request is not served, and the pill never
                    // closes in silence over that (the field log, 20/12/2026). It says what was heard: a mishearing
                    // is the usual reason (22/12/2026).
                    await presentFailure(SpokenMessages.requestNotUnderstood(heard: transcript.text), generation: generation)
                    guard canContinueGeneration(generation) else { return }
                }
                if untoldRefusal == nil, executedSteps > 0, let withheld = takeWithheldDataNotice() {
                    // M16: the steps done left out what is never typed; the person reads it instead of "Pronto".
                    await presentNotice(withheld, generation: generation, state: .error)
                    guard canContinueGeneration(generation) else { return }
                }
                let finished = untoldRefusal != nil ? "failed" : executedSteps == 0 && !foundDoneWhileSpeaking ? "nothing-done" : "done"
                await emitTiming(stage: .turnFinished, detail: finished)
                await transition(to: .idle, detail: nil, expectedGeneration: generation)
                return
            }

            guard !Task.isCancelled, activeTurnGeneration == generation else { return }

            if executedSteps >= configuration.maxStepsPerTurn {
                await handleTurnLimitReached(message: appText("Atingi o limite de passos deste turno.", "I reached the step limit for this request."), generation: generation)
                return
            }
            if timeSource.now() >= turnDeadline {
                await handleTurnLimitReached(message: appText("Atingi o limite de tempo deste turno.", "I reached the time limit for this request."), generation: generation)
                return
            }

            // Waiting and waiting is no plan (`WaitingAnswers`): the turn ends and says so.
            var waitedEnough = false
            if waitedThisAnswer, !actedThisAnswer {
                waitedEnough = waits.waited(before: screenWhenAnswered, after: currentObservation?.snapshot)
            } else {
                waits.acted()
            }
            if waitedEnough {
                diagnose("planner round=\(iteration) only waits answers=\(waits.inARow); turn stopped")
                launchDetachedTeardownIfActive(generation: generation)
                let asked = soundBefore != nil && PlaybackRequest.asks(transcript.text, opened: opened)
                await presentFailure(
                    asked ? PlaybackRequest.notPlayingMessage(opened: !opened.isEmpty)
                        : PlannerRoundPolicy.waitedForNothingMessage(),
                    generation: generation
                )
                guard canContinueGeneration(generation) else { return }
                await emitTiming(stage: .turnFinished, detail: "nothing-done")
                await transition(to: .idle, detail: nil, expectedGeneration: generation)
                return
            }

            guard continueCalls < maxContinueCalls else {
                launchDetachedTeardownIfActive(generation: generation)
                await presentFailure(
                    pendingFailureReplanReason != nil
                        ? appText("Não consegui recuperar o plano depois dessa falha.", "I couldn't recover the plan after that failure.")
                        : SpokenMessages.plannerGaveNoAction(),
                    generation: generation
                )
                guard canContinueGeneration(generation) else { return }
                await emitTiming(stage: .turnFinished, detail: "nothing-done")
                await transition(to: .idle, detail: nil, expectedGeneration: generation)
                return
            }
            continueCalls += 1

            let nextIteration = iteration + 1
            let replanReason = pendingFailureReplanReason
            pendingFailureReplanReason = nil
            let plannerNote = pendingPlannerNote
            pendingPlannerNote = nil
            let keptSteps = pendingKeptSteps
            pendingKeptSteps = nil
            // The next round sees the results, not a page still loading (and need not ask to wait for it).
            if soundBefore != nil, !resultsAwaited, case let .openURL(url)? = lastActed {
                resultsAwaited = true
                await awaitResults(of: url, before: screenBeforeOpening, turnDeadline: turnDeadline,
                                   generation: generation)
                guard canContinueGeneration(generation) else { return }
            }
            var (nextContext, nextStreamScreenTextInPrompt) = await plannerRoundContext(
                iteration: nextIteration, replanReason: replanReason, note: plannerNote,
                executedSteps: executedSteps, turnDeadline: turnDeadline
            )
            if earlyRound?.turn == generation { nextContext.earlyRound = earlyRound?.call }
            defer { closeEarlyRound(nextIteration, turn: generation) }

            do {
                guard let nextStream = try await dependencies.router.continuePlanner(
                    transcript: transcript,
                    context: nextContext
                ) else {
                    if keptSteps != nil {
                        // No model to ask for the unreadable step: the kept steps do not run without it.
                        launchDetachedTeardownIfActive(generation: generation)
                        await presentFailure(
                            executedSteps == 0
                                ? SpokenMessages.plannerGaveNoAction() : PlannerRoundPolicy.unreadableAfterStepsMessage(),
                            generation: generation
                        )
                        guard canContinueGeneration(generation) else { return }
                        await emitTiming(stage: .turnFinished, detail: "nothing-done")
                        await transition(to: .idle, detail: nil, expectedGeneration: generation)
                        return
                    }
                    if replanReason != nil {
                        launchDetachedTeardownIfActive(generation: generation)
                        // No model to plan again: the failed step's own message says what went wrong.
                        await presentFailure(
                            lastFailureMessage ?? appText("Não consegui recuperar o plano depois dessa falha.", "I couldn't recover the plan after that failure."),
                            generation: generation
                        )
                        guard canContinueGeneration(generation) else { return }
                        await emitTiming(stage: .turnFinished, detail: "failed")
                        await transition(to: .idle, detail: nil, expectedGeneration: generation)
                        return
                    }
                    break
                }
                iteration = nextIteration
                roundReplanReason = replanReason
                roundPlannerNote = plannerNote
                roundKeptSteps = keptSteps
                if let keptSteps {
                    keptStepIDs = Set(keptSteps.compactMap { step in
                        if case let .action(action) = step { action.id } else { nil }
                    })
                    currentStream = PlannerRoundPolicy.answerThenKept(nextStream, kept: keptSteps)
                } else {
                    currentStream = nextStream
                }
                streamScreenTextInPrompt = nextStreamScreenTextInPrompt
                await transition(to: .thinking, detail: nil, expectedGeneration: generation)
            } catch is CancellationError {
                launchDetachedTeardownIfActive(generation: generation)
                return
            } catch {
                guard !Task.isCancelled, activeTurnGeneration == generation else { return }
                launchDetachedTeardownIfActive(generation: generation)
                if replanReason != nil {
                    await presentFailure(appText("Não consegui recuperar o plano depois dessa falha.", "I couldn't recover the plan after that failure."), generation: generation)
                }
                guard canContinueGeneration(generation) else { return }
                await publishFailure(
                    error, detail: appText("Não consegui continuar o pedido.", "I couldn't continue the request."),
                    message: SpokenMessages.textModelFailure(error), expectedGeneration: generation
                )
                await emitTiming(stage: .turnFinished, detail: "error")
                return
            }
        }

        guard !Task.isCancelled, activeTurnGeneration == generation else { return }
        if let unrecoveredFailure {
            turnUntoldFailure = unrecoveredFailure
            return await endWithUntoldFailure(generation: generation)
        }
        launchDetachedTeardownIfActive(generation: generation)
        await emitTiming(stage: .turnFinished, detail: "done")
        await transition(to: .idle, detail: nil, expectedGeneration: generation)
    }

    /// Reads the screen again, now. `currentObservation()` answers with what was last read while it is recent, so
    /// a wait for a page goes through the reading that follows an action.
    private func readScreenAnew(generation: UInt64) async -> Bool {
        guard let next = try? await reobserveForLoop(after: .wait(milliseconds: 0)),
              canContinueGeneration(generation) else { return false }
        currentObservation = next
        await emitTiming(stage: .snapshotUpdated, detail: "reobserve")
        return true
    }

    /// Reads the screen until the results of the page opened for `url` are there and stop growing between two
    /// readings, whether or not they hold the words searched (`PlaybackRequest.newList`), or `PlaybackRequest.pageWait` passes.
    private func awaitResults(
        of url: URL, before: AccessibilitySnapshot?, turnDeadline: ContinuousClock.Instant, generation: UInt64
    ) async {
        let ceiling = min(turnDeadline, timeSource.now().advanced(by: PlaybackRequest.pageWait))
        var previous = 0
        var listed: [String] = []
        // Read as it is each time: the wait for the screen to settle, on a page that goes on loading, is most of a second.
        while let update = try? await dependencies.observer.readNow(), canContinueGeneration(generation) {
            currentObservation = update
            await emitTiming(stage: .snapshotUpdated, detail: "reobserve")
            let count = PlaybackRequest.newResults(in: update.snapshot, before: before, openedFor: url)
            let list = PlaybackRequest.newList(in: update.snapshot, before: before)
            let arrived = count > 0 && count <= previous || !list.isEmpty && list == listed
            previous = max(count, arrived ? list.count : 0)
            listed = list
            guard !arrived, timeSource.now() < ceiling,
                  (try? await timeSource.sleep(timeSource.now().advanced(by: PlaybackRequest.pollInterval))) != nil
            else { break }
        }
        diagnose("page results=\(previous)")
    }

    /// A request to play is over the moment it plays: no other step, no other question to the model, no error.
    private func finishPlaying(round: Int, generation: UInt64) async {
        guard canContinueGeneration(generation) else { return }
        diagnose("planner round=\(round) it plays; turn finished")
        launchDetachedTeardownIfActive(generation: generation)
        await emitTiming(stage: .turnFinished, detail: "done")
        await transition(to: .idle, detail: nil, expectedGeneration: generation)
    }

    /// Whether the grammar alone takes the words, for something the open microphone obeys over sound.
    private func scrollsByItself(_ said: Transcript) -> Bool {
        FastPathEngine().evaluate(transcript: said, sessionOpen: true, snapshot: nil, lastActionLine: nil).onlyMovesTheScreen(saying: said.text)
    }

    /// Whether `action` clicks what plays when it is clicked: a link, an item of a list or a play button. A sound that comes after
    /// any other click, as the one that closes a notice of cookies, may be the page's own.
    private func mayStartTheMedia(_ action: Action) -> Bool {
        let id: ElementID? = switch action {
        case let .click(.element(id), _, _), let .performElementAction(id, _): id
        default: nil
        }
        guard let id, let element = currentObservation?.snapshot.elements.first(where: { $0.id == id }) else { return false }
        if [.link, .row, .cell].contains(element.role) { return true }
        return [.button, .checkbox].contains(element.role) && ScreenIntentResolver.names(of: element).contains { name in
            !ScreenControlVocabulary.play.union(["assistir", "ouvir", "watch", "listen"]).isDisjoint(with: TextNormalizer.words(name))
        }
    }

    /// Whether what was asked plays, giving it `wait` to start.
    private func playbackStarted(
        soundBefore: Bool, screenBefore: AccessibilitySnapshot?, acted: Bool,
        turnDeadline: ContinuousClock.Instant, generation: UInt64, wait: Duration = PlaybackRequest.soundWait
    ) async -> Bool {
        let ceiling = min(turnDeadline, timeSource.now().advanced(by: wait))
        while canContinueGeneration(generation) {
            let soundNow = await dependencies.mediaPlayback?.isAudioPlaying()
            if soundBefore { _ = await readScreenAnew(generation: generation) }
            if PlaybackRequest.isPlaying(soundBefore: soundBefore, soundNow: soundNow, acted: acted,
                                         screenBefore: screenBefore, screen: currentObservation?.snapshot) {
                return true
            }
            guard timeSource.now() < ceiling,
                  (try? await timeSource.sleep(timeSource.now().advanced(by: PlaybackRequest.pollInterval))) != nil
            else { return false }
        }
        return false
    }

    /// Whether the round after `step` may be asked for before the screen settles. Not after what takes far longer than the
    /// wait to show (a page, an application), nor where the loop has its own way on: results to wait for, a text to write
    /// into the item just created, a limit reached.
    private func mayAskAhead(after step: ActionStep, continueCalls: Int) -> Bool {
        guard turnCreatedItemApplication == nil, continueCalls < configuration.maxStepsPerTurn else {
            return false
        }
        switch step.action {
        case .openURL, .openApplication, .activate: return false
        default: return true
        }
    }

    /// What a planner round is asked with: the screen as it is now (captured ONCE before the suspension,
    /// L-R6-3: snapshot, image, generation, frame and metadata all from the same observation), the turn's
    /// history and limits; and whether screen text went into the prompt.
    private func plannerRoundContext(
        iteration: Int,
        replanReason: String?,
        note: String?,
        executedSteps: Int,
        turnDeadline: ContinuousClock.Instant,
        ahead: (screen: ObservationUpdate, step: UUID, scene: StepScene?)? = nil
    ) async -> (RoutingContext, Bool) {
        let observation = ahead?.screen ?? currentObservation
        let history = await currentTurnHistory().map { entry in
            var entry = entry
            entry.scene = entry.stepID == ahead?.step ? ahead?.scene : turnScenes[entry.stepID]
            return entry
        }
        // The names of earlier screens are screen text too.
        let screenTextInPrompt = observation.map(observationCarriesScreenText) ?? false
            || history.contains { $0.scene?.targetName != nil || $0.scene?.windowTitle != nil }
        var context = RoutingContext(
            snapshot: typedIntoHiddenFields.annotating(observation?.snapshot),
            screenImage: observation?.image,
            history: history,
            iteration: iteration,
            remainingSteps: max(0, configuration.maxStepsPerTurn - executedSteps),
            remainingTime: remainingDuration(until: turnDeadline),
            isConfirmationPending: false,
            sessionOpen: state == .listening || state == .thinking || state == .acting || state == .awaitingConfirmation,
            snapshotGeneration: observation?.generation,
            replanReason: replanReason,
            // Geometry and metadata travel with the image/snapshot from the same observation.
            screenImageFrameInPoints: observation?.imageFrameInPoints,
            observationMetadata: observation?.metadata
        )
        context.earlier = turnEarlier
        context.pictureCheck = pictureCheck(for: observation)
        // The loop's note and the M2 fact (the app has no such item) share the one `<runtime>` block, once.
        context.plannerNote = [note, turnMissingItemNotice].compactMap { $0 }.joined(separator: "\n")
        if context.plannerNote?.isEmpty == true { context.plannerNote = nil }
        if ahead == nil { turnMissingItemNotice = nil }
        return (context, screenTextInPrompt)
    }

    /// Where a step is taken: the name of what it acts on, the window, and what it types. Never of a password field, and
    /// never the text of a request that names data which is not typed here. The planner redacts it like the screen.
    private func scene(
        of action: Action, element: ScreenElement? = nil, on observation: ObservationUpdate?
    ) -> StepScene {
        let snapshot = observation?.snapshot
        let id = Self.elementReferences(in: action).first
        let element = element ?? snapshot?.elements.first { $0.id == id }
        var scene = StepScene(windowTitle: snapshot?.windowTitle)
        guard let element, !SurfaceClassifier.isSecureTextField(element),
              observation?.metadata?.secureElementIDs.contains(element.id) != true else { return scene }
        scene.targetRole = element.role
        scene.isInDialog = snapshot.map { DialogText.holds(element, in: $0) } ?? false
        scene.targetName = [element.label, element.title, element.placeholder, element.role == .staticText ? element.value : nil]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
        switch action {
        case let .typeText(text, _) where turnWithheldKinds.isEmpty: scene.typedText = Self.typedInScene(text)
        case let .setValue(_, value) where turnWithheldKinds.isEmpty: scene.typedText = Self.typedInScene(value)
        default: break
        }
        return scene
    }

    /// Hidden first, then cut: half of a key or of a document number is no longer recognized as one.
    private static func typedInScene(_ text: String) -> String {
        String(PrivacyRedactor().redactText(text).text.prefix(80))
    }

    private var focusTakesText: Bool {
        guard let snapshot = currentObservation?.snapshot, let id = snapshot.focusedElement,
              let focused = snapshot.elements.first(where: { $0.id == id }) else { return false }
        return [.textField, .textArea, .comboBox].contains(focused.role)
    }

    /// What the next rounds are told came of a step that worked. Only a box and the keys that move or dismiss show at once
    /// whether they had an effect. A link, a tab or a button that left the screen as it was may still be opening
    /// something, and told as lost it would be clicked again. A copy, a shortcut or a text says nothing here.
    private static func effect(of action: Action, on role: ElementRole?, changedScreen: Bool) -> StepScene.Effect? {
        let showsAtOnce: Bool
        switch action {
        case .click, .performElementAction:
            showsAtOnce = role == .checkbox || role == .radio
        case let .press(combo) where combo.modifiers.isEmpty:
            showsAtOnce = ["escape", "tab", "up", "down", "left", "right", "page-up", "page-down", "home", "end"].contains(combo.key)
            if !showsAtOnce { return changedScreen ? .screenChanged : nil }
        case .press, .openApplication, .openURL, .activate:
            return changedScreen ? .screenChanged : nil
        default:
            return nil
        }
        return changedScreen ? .screenChanged : showsAtOnce ? .noEffect : .notYet
    }

    // Provenance is read from `ActionStep.provenance` (Core `StepProvenance`), filled by the
    // producer (streaming planner / router). Element-referencing steps with nil provenance are
    // rejected fail-closed in `validateElementReferenceGeneration`; the coordinator never
    // invents a parallel provenance type.

    private func observationCarriesScreenText(_ observation: ObservationUpdate) -> Bool {
        observation.metadata?.containsScreenReadText == true || observation.image != nil
    }

    // Note: `textFromScreen` now comes from `step.provenance` (Core), not from a local
    // overlap heuristic. Steps whose producer predates that contract carry nil provenance
    // and are treated as unknown evidence by the gate (fail-closed), never as clean.

    /// The planner's `cannot` reason as the pill shows it: one line, no control characters, bounded.
    static func visiblePlannerReason(_ reason: String) -> String {
        let flattened = String(String.UnicodeScalarView(reason.unicodeScalars.map { scalar in
            CharacterSet.controlCharacters.contains(scalar) || CharacterSet.newlines.contains(scalar) ? " " : scalar
        }))
        let collapsed = flattened.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard collapsed.count > 240 else { return collapsed }
        return String(collapsed.prefix(239)) + "…"
    }

    private func handleTurnLimitReached(message: String, generation: UInt64) async {
        await presentFailure(message, generation: generation)
        // L-R7-2: `speakReply` is a suspension point; never teardown/transition for a
        // superseded or watchdog-expired generation.
        guard canContinueGeneration(generation) else { return }
        launchDetachedTeardownIfActive(generation: generation)
        await emitTiming(stage: .turnFinished, detail: "limit")
        await transition(to: .idle, detail: nil, expectedGeneration: generation)
    }

    // MARK: - Single Step Pipeline

    private func runSingleStep(
        _ step: ActionStep,
        turnDeadline: ContinuousClock.Instant,
        executedSteps: inout Int,
        generation: UInt64,
        screenTextInPrompt: Bool = false,
        reobserveAfter: Bool = true,
        picture: Bool = true,
        afterwards: AfterStep = .reobserve,
        next: NextRoundAhead? = nil,
        asking question: String? = nil
    ) async -> StepFlowResult {
        guard !Task.isCancelled, activeTurnGeneration == generation else {
            return .stopTurnInterrupted
        }

        if timeSource.now() >= turnDeadline {
            await presentFailure(appText("Atingi o limite de tempo deste turno.", "I reached the time limit for this request."), generation: generation)
            return .stopTurnLimitReached
        }

        if executedSteps >= configuration.maxStepsPerTurn {
            await presentFailure(appText("Atingi o limite de passos deste turno.", "I reached the step limit for this request."), generation: generation)
            return .stopTurnLimitReached
        }

        // The drawn cursor of the request before is a window of ours: the check below must not find it over the target.
        await dependencies.executor.pointerGone()
        guard !Task.isCancelled, activeTurnGeneration == generation else {
            return .stopTurnInterrupted
        }

        // 0. The turn's own shortcut right after the turn's own opening goes only to the app it opened, once
        // that app is in front (waited for by event, never a fixed sleep).
        if let refusal = await ensureOpenedApplicationInFront(before: step, generation: generation) {
            return refusal
        }

        // 1. Validate action and @eN references against the current snapshot.
        do {
            try step.action.validate()
        } catch {
            let reason = "Invalid action: \(String(describing: error))"
            let outcome: ActionOutcome = .failed(reason: reason)
            await dependencies.journal.record(
                step: step,
                outcome: outcome,
                duration: .zero,
                effectApplied: false
            )
            await dependencies.eventBus.publish(.stepFinished(step, outcome))
            return .failure(reason: reason, userMessage: appText("Não consegui validar essa ação.", "I couldn't validate that action."))
        }

        // 1a. A page found carrying instructions aimed at the agent is not acted on, whatever produced the step
        //. Before anything else about the step, so the answer never depends on the route,
        // on which element the model chose, or on whether that element is still on the screen.
        // Not for the person going elsewhere in their own words, which the page has no part in.
        if !isAskedNavigation(step) {
            if observationIsGlance, SuspiciousPagePolicy.actsOnPage(step.action) {
                // Not what the glance was taken for: only the tree tells whether the page may be acted on.
                diagnose("glance not for this step; reading the screen")
                guard let whole = try? await currentObservationForLoop() else {
                    guard !Task.isCancelled, activeTurnGeneration == generation else { return .stopTurnInterrupted }
                    return .failure(reason: "screen not read", userMessage: appText("Não consegui observar a tela.", "I couldn't read the screen."))
                }
                guard !Task.isCancelled, activeTurnGeneration == generation else { return .stopTurnInterrupted }
                currentObservation = whole
            }
            if !observationIsGlance { await readWholePageIfNeeded() }
            if stepActsOnSuspiciousPage(step) {
                return await refuseForSafety(step, reason: SuspiciousPagePolicy.refusal, generation: generation)
            }
        }

        var resolvedElement: ScreenElement?
        // Set only for a scroll without a target: the area and the point chosen for it.
        var scroll: ScrollChoice?
        // What the observer said about that element (hidden value, password field), read with it.
        let resolvedMetadata: ObservationMetadata?
        do {
            let directlyResolved = try resolveAndValidateElementReferences(
                in: step.action,
                snapshot: currentObservation?.snapshot
            )
            try validateElementReferenceGeneration(
                in: step.action,
                stepProvenance: step.provenance,
                observation: currentObservation
            )
            // Detailed observers additionally validate against their own generation window
            // (including the settle window in which the portable snapshot may already look
            // fresh). Fail-closed: any throw aborts the step before the gate, same as above.
            if let detailed = dependencies.observer as? any DetailedObserver,
               !Self.elementReferences(in: step.action).isEmpty {
                try await detailed.validateElementReferences(
                    in: step.action,
                    generation: step.provenance?.snapshotGeneration ?? currentObservation?.generation ?? 0
                )
            }
            resolvedElement = directlyResolved ?? implicitFocusedElement(
                for: step.action,
                observation: currentObservation
            )
            resolvedMetadata = currentObservation?.metadata
        } catch {
            guard activeTurnGeneration == generation else { return .stopTurnInterrupted }
            let reason = Self.describeValidationError(error)
            let outcome: ActionOutcome = .failed(reason: reason)
            await dependencies.journal.record(
                step: step,
                outcome: outcome,
                duration: .zero,
                effectApplied: false
            )
            await dependencies.eventBus.publish(.stepFinished(step, outcome))
            return .failure(reason: reason, userMessage: appText("Não encontrei esse elemento na tela.", "I couldn't find that item on the screen."))
        }

        // 1a'. A scroll without a target goes to the area of the front window, not to the keyboard focus: the gate
        // and the executor get that area.
        if case .scroll(.focused, _, _) = step.action {
            let surroundings = await dependencies.executor.pointerSurroundings()
            guard activeTurnGeneration == generation else { return .stopTurnInterrupted }
            let looping = continuousRunGeneration == generation
            scroll = currentObservation.flatMap {
                ScrollAreaChooser.choose(
                    in: $0.snapshot, surroundings: surroundings, lastClick: lastClickPoint,
                    keeping: looping ? continuousScrollAnchor : nil
                )
            }
            if looping, let scroll { continuousScrollAnchor = scroll.anchor }
            // The executor finds the area by its number in the last reading; the focus of a glance has none.
            if observationIsGlance, let window = currentObservation?.snapshot.elements.first(where: { $0.rawRole == "AXWindow" }) {
                scroll?.area = window
            }
            resolvedElement = scroll?.area
        }

        // 1b. A deleting key lands only on the item this request chose, focused or selected there (G4). A key the
        // person named themselves ("aperta delete") with nothing chosen before it is for the focus they left, which
        // the executor checks like any other key.
        var deletingKeyLanding: DeletingKeyGuard.Landing?
        if case let .press(combo) = step.action, DeletingKeyGuard.deletes(combo),
           turnSubject != nil || DeletingKeyGuard.needsSubject(step.origin) {
            guard let landing = turnSubject.flatMap({ subject in
                      currentObservation.flatMap { DeletingKeyGuard.landing(for: subject, in: $0.snapshot) }
                  }) else {
                diagnose("step refused action=press reason=deletingKeyOffSubject subject="
                    + (turnSubject == nil ? "none" : "notFocusedOrSelected"))
                let outcome: ActionOutcome = .failed(reason: DeletingKeyGuard.reason)
                await dependencies.journal.record(step: step, outcome: outcome, duration: .zero, effectApplied: false)
                await dependencies.eventBus.publish(.stepFinished(step, outcome))
                return .failure(reason: DeletingKeyGuard.reason, userMessage: DeletingKeyGuard.userMessage, refused: true)
            }
            deletingKeyLanding = landing
        }

        // 2. SafetyGate evaluation with the complete raw-facts context available to the loop.
        // Point actions (click .point, drag endpoints) first resolve the raw-tree hit so the
        // gate can block clicks on Versailles' own confirmation UI or secure fields in mixed
        // trees (item A, rodada 5). No hit surface / no hit: behaviour unchanged, nothing relaxed.
        let endpointHits = await endpointHits(for: step.action)
        let pointHits = endpointHits.compactMap { $0 }
        // What the executor must still find under each point when it acts.
        let approvedTarget = deletingKeyLanding?.holder ?? resolvedElement ?? pointHitElement(endpointHits.first ?? nil)
        let approvedDropTarget = endpointHits.count > 1 ? pointHitElement(endpointHits[1]) : nil
        let gateContext = await makeGateContext(
            for: step,
            resolvedElement: (deletingKeyLanding?.item ?? resolvedElement ?? pointHitElement(Self.preferredPointHit(in: pointHits)))
                .map { ListItemName.named($0, in: currentObservation?.snapshot) },
            screenTextInPrompt: screenTextInPrompt,
            pointHits: pointHits
        )
        let decision = await dependencies.gate.evaluate(step: step, context: gateContext)
        await emitTiming(stage: .gateEvaluated, detail: Self.gateDetail(for: decision))

        guard !Task.isCancelled, activeTurnGeneration == generation else {
            return .stopTurnInterrupted
        }

        // The glance may only let a step go. Held, refused or asked about, it is judged again on the whole screen.
        if observationIsGlance, !Self.isAllow(decision) {
            diagnose("glance held; reading the screen")
            guard let whole = try? await currentObservationForLoop() else {
                guard !Task.isCancelled, activeTurnGeneration == generation else { return .stopTurnInterrupted }
                return .failure(reason: "screen not read", userMessage: appText("Não consegui observar a tela.", "I couldn't read the screen."))
            }
            guard !Task.isCancelled, activeTurnGeneration == generation else { return .stopTurnInterrupted }
            currentObservation = whole
            return await runSingleStep(
                step, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation,
                screenTextInPrompt: screenTextInPrompt, reobserveAfter: reobserveAfter, picture: picture, afterwards: afterwards, next: next, asking: question)
        }

        // So may the screen from before the typing: Return names no element, so it is judged again on what is there now.
        if let typed = observationIsAfterTyping, !Self.isAllow(decision) {
            diagnose("return held; reading the screen")
            guard let whole = try? await reobserveForLoop(after: typed, picture: false) else {
                guard !Task.isCancelled, activeTurnGeneration == generation else { return .stopTurnInterrupted }
                return .failure(reason: "screen not read", userMessage: appText("Não consegui observar a tela.", "I couldn't read the screen."))
            }
            guard !Task.isCancelled, activeTurnGeneration == generation else { return .stopTurnInterrupted }
            currentObservation = whole
            observationLacksPicture = true
            return await runSingleStep(
                step, turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation,
                screenTextInPrompt: screenTextInPrompt, reobserveAfter: reobserveAfter, picture: picture, afterwards: afterwards, next: next, asking: question)
        }

        // The controls alone may only let a step go, too. Another reading numbers its elements anew, so the request is
        // decided again on it.
        if observationIsControls, !Self.isAllow(decision) {
            diagnose("controls held; reading the screen")
            guard let whole = try? await currentObservationForLoop() else {
                guard !Task.isCancelled, activeTurnGeneration == generation else { return .stopTurnInterrupted }
                return .failure(reason: "screen not read", userMessage: appText("Não consegui observar a tela.", "I couldn't read the screen."))
            }
            guard !Task.isCancelled, activeTurnGeneration == generation else { return .stopTurnInterrupted }
            currentObservation = whole
            return .failure(reason: "held on the controls alone", userMessage: SpokenMessages.targetChanged(), targetChanged: true)
        }

        // What the executor would refuse anyway is refused now, never after the person said yes.
        // A blocked step keeps the gate's own answer. An element seen at a point but cut from the reading
        // (N6) is refused first, with its own message; an own-UI hit is the gate's to judge.
        let seenButCut = pointHits.contains { hit in
            !hit.isOwnVersaillesUI && pointHitElement(hit) == nil
        }
        if !Self.isBlock(decision), let refusal = (seenButCut ? StepRefusal.unseenElement(at: step.action) : nil)
            ?? StepRefusal.check(step.action, target: approvedTarget, application: gateContext.focusedApp) {
            let outcome: ActionOutcome = .failed(reason: refusal.reason)
            await dependencies.journal.record(step: step, outcome: outcome, duration: .zero, effectApplied: false)
            await dependencies.eventBus.publish(.stepFinished(step, outcome))
            return .failure(reason: refusal.reason, userMessage: refusal.userMessage, refused: true)
        }

        switch decision {
        case .allow:
            break

        case let .confirm(request, evaluation, voiceAllowed, expectedTerms):
            var asked = request
            // Only the words of the question: whether to ask, and what a yes allows, are the gate's.
            if let question { asked.summary = question }
            let outcome = await runConfirmation(
                request: asked,
                evaluation: evaluation,
                voiceAllowed: voiceAllowed,
                expectedTerms: expectedTerms,
                generation: generation
            )
            guard !Task.isCancelled, activeTurnGeneration == generation else {
                return .stopTurnInterrupted
            }
            switch outcome {
            case .approved:
                lastApprovedStep = step.id
            case .declined:
                let skipped: ActionOutcome = .skipped(reason: "confirmation declined")
                await dependencies.journal.record(
                    step: step,
                    outcome: skipped,
                    duration: .zero,
                    effectApplied: false
                )
                await dependencies.eventBus.publish(.stepFinished(step, skipped))
                await presentNotice(Self.declinedMessage, generation: generation)
                return .stopTurnCleanly
            case .expired:
                let skipped: ActionOutcome = .skipped(reason: "confirmation expired")
                await dependencies.journal.record(
                    step: step,
                    outcome: skipped,
                    duration: .zero,
                    effectApplied: false
                )
                await dependencies.eventBus.publish(.stepFinished(step, skipped))
                await presentFailure(appText("A confirmação expirou, cancelei a ação.", "The confirmation timed out, so I canceled the action."), generation: generation)
                return .stopTurnCleanly
            case .cancelled:
                return .stopTurnInterrupted
            }

        case let .block(reason):
            return await refuseForSafety(step, reason: reason, generation: generation)
        }

        guard !Task.isCancelled, activeTurnGeneration == generation else {
            return .stopTurnInterrupted
        }

        // 3. Serial execution in .acting state.
        let detail: String?
        if case .openApplication = step.action,
           let displayName = gateContext.resolvedApplicationDisplayName,
           !displayName.isEmpty {
            detail = ActionJournal.sanitizedActionLine(for: .openApplication(name: displayName))
        } else {
            detail = ActionJournal.sanitizedActionLine(for: step.action)
        }
        // Typing does not wait for what is drawn, which protects nothing: the field is checked again before every key.
        let drawsBehind = if case .typeText = step.action { true } else { false }
        await transition(to: .acting, detail: detail, expectedGeneration: generation, drawsBehind: drawsBehind)

        if let frame = scroll?.visible ?? resolvedElement?.frame {
            let (overlay, style) = (dependencies.overlay, configuration.highlightStyle)
            if drawsBehind {
                drawBehind { await overlay.highlight(frame, style: style) }
            } else {
                await overlay.highlight(frame, style: style)
            }
        } else if let point = Self.directPoint(for: step.action) {
            await dependencies.overlay.showPointerIntent(at: point)
        }

        // What a change after the last click is told by.
        var watch: ScreenWatch?
        if reobserveAfter, case .untilChange = afterwards {
            watch = await dependencies.observer.watchBeforeAction(on: resolvedElement?.id)
        }

        // The overlay highlight can yield the actor; recheck cancellation immediately before
        // crossing into the executor, then once more after timing emission.
        guard !Task.isCancelled, activeTurnGeneration == generation else {
            return .stopTurnInterrupted
        }
        isExecutingStep = true
        await emitTiming(stage: .actionStarted, detail: detail)
        guard !Task.isCancelled, activeTurnGeneration == generation else {
            isExecutingStep = false
            return .stopTurnInterrupted
        }
        if reobserveAfter, !SettleListening.mayOpenSomething(step.action, target: resolvedElement) {
            await dependencies.observer.listenBeforeAction()
        }
        // Hand over the very element the gate evaluated; the executor acts on it or refuses.
        let marked = ExistingTextProtection.marked(step, request: currentRequestText)
        let target = scroll != nil && observationIsUnanswered ? nil : approvedTarget
        var executionResult = if reobserveAfter, afterwards.endsTheRequest, AfterStep.isClick(step.action) {
            await dependencies.executor.executeLastStep(
                marked, approvedTarget: target, approvedDropTarget: approvedDropTarget,
                approvedApplication: gateContext.focusedApp, openURLWith: urlApplication(for: step),
                scrollPoint: scroll?.point
            )
        } else {
            await dependencies.executor.executeStep(
                marked, approvedTarget: target, approvedDropTarget: approvedDropTarget,
                approvedApplication: gateContext.focusedApp, openURLWith: urlApplication(for: step),
                scrollPoint: scroll?.point
            )
        }
        isExecutingStep = false
        if !executionResult.hiddenBehind.isEmpty, case .click(.element, _, _) = step.action, let hidden = approvedTarget {
            if let clicked = await clickFromUnder(
                executionResult.hiddenBehind, step: step, target: hidden, application: gateContext.focusedApp,
                turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation) {
                executionResult = clicked
                // The page was scrolled since: that is no sign that the click did something.
                watch = nil
            }
            guard !Task.isCancelled, activeTurnGeneration == generation else { return .stopTurnInterrupted }
        }
        await emitTiming(stage: .actionFinished, detail: Self.outcomeDetail(for: executionResult.outcome))

        // 4. Record in journal regardless of outcome.
        await dependencies.journal.record(executionResult)
        if continuousRunGeneration == generation, executionResult.outcome == .success {
            continuousGlide?.wheel = executionResult.wheelPoint.flatMap { point in
                gateContext.focusedApp.map { ContinuousGlide.Wheel(point: point, app: $0) }
            }
        }
        let observationBefore = currentObservation
        turnScenes[step.id] = scene(of: step.action, element: resolvedElement, on: observationBefore)
        lastStepChangedScreen = true
        executedSteps += 1
        noteTurnLocalProgress(step: step, result: executionResult, frontApplication: gateContext.focusedApp)
        if executionResult.outcome == .success {
            noteFollowUp(of: step)
            if case let .click(target, _, _) = step.action {
                if case let .point(point) = target { lastClickPoint = point } else {
                    lastClickPoint = approvedTarget?.frame?.center
                }
            }
            if Self.isNewItemShortcut(step.action) { turnPressedNewItemShortcut = true }
            typedIntoHiddenFields.record(step.action, into: resolvedElement, metadata: resolvedMetadata)
            if DeletingKeyGuard.choosesItem(step.action), let approvedTarget { turnSubject = approvedTarget }
        }

        if Task.isCancelled || activeTurnGeneration != generation {
            return .stopTurnInterrupted
        }

        if let interruptSource = executionResult.interruptSource {
            await triggerPostExecutionInterrupt(source: interruptSource, generation: generation)
            return .stopTurnInterrupted
        }

        if executionResult.outcome == .cancelled {
            return .stopTurnInterrupted
        }

        // 5. Re-observe screen after action. Pieces of one direct write skip it: the focused field is the
        // same, the executor checks it again before every key, and the writer observes once at the end.
        guard reobserveAfter else {
            if case let .failed(reason) = executionResult.outcome {
                return .failure(reason: reason, userMessage: appText("Não consegui concluir essa ação.", "I couldn't complete that action."))
            }
            return .continueTurn
        }
        // An application the request started is still making its windows: only one that was running may end the wait.
        var brought: AppRef?
        if executionResult.outcome == .success {
            switch afterwards {
            case .reobserve, .untilChange:
                break
            case .readOnceReady:
                if case let .activate(app) = step.action { brought = app }
                if executionResult.openedApplicationWasRunning == true { brought = executionResult.openedApplication }
            case .goOn:
                return .continueTurn
            case let .awaitReady(next):
                if let flow = await awaitReady(for: next, after: step.action, result: executionResult,
                                               generation: generation) {
                    return flow
                }
            case .goOnInField:
                if let field = executionResult.writtenField, let typedOn = currentObservation {
                    currentObservation = typedOn.typed(into: field, insteadOf: resolvedElement?.id)
                    observationIsPartial = true
                    observationIsAfterTyping = step.action
                    return .continueTurn
                }
            case .verifyBehind where executionResult.writtenField != nil && observationIsControls:
                // The text read back is the proof. The next request reads the screen for itself.
                endVerification()
                currentObservation = nil
                return .continueTurn
            case .verifyBehind:
                verifyBehind(step.action, generation: generation)
                return .continueTurn
            }
        }
        if executionResult.wasRefusedUntouched, turnIsAboutPlayer, step.origin == .fastPath,
           case let .failed(reason) = executionResult.outcome, ActionExecutor.isCovered(reason) {
            // The screen is as it was, and what comes next reads what it needs: a model, all of it with its picture.
            observationLacksPicture = true
            observationIsOutdated = true
            return .failure(reason: reason, userMessage: SpokenMessages.targetChanged(), targetChanged: true)
        }
        do {
            let updated: ObservationUpdate
            if let watch, executionResult.outcome == .success {
                guard let read = try await changeOrReading(
                    after: step.action, since: watch, picture: picture, generation: generation
                ) else { return .continueTurn }
                updated = read
            } else {
                // Refused before it acted: nothing is on its way, so the screen is read at once.
                updated = try await reobserveForLoop(
                    after: executionResult.wasRefusedUntouched ? .wait(milliseconds: 0) : step.action,
                    asking: executionResult.outcome == .success ? next : nil, picture: picture,
                    bringing: brought
                )
            }
            currentObservation = updated
            observationLacksPicture = !picture
            if executionResult.outcome == .success {
                lastStepChangedScreen = ContinuousScreenChange.changed(before: observationBefore, after: updated)
                let role = turnScenes[step.id]?.targetRole
                turnScenes[step.id]?.effect = Self.effect(of: step.action, on: role, changedScreen: lastStepChangedScreen)
            }
            await emitTiming(stage: .snapshotUpdated, detail: "reobserve")
        } catch is CancellationError {
            return .stopTurnInterrupted
        } catch {
            // After a failed re-observation the provenance of every element reference is
            // uncertain. Drop the stale observation and fail the batch; the planner route gets
            // exactly one failure-described replan instead of executing blind references.
            // Guarded (L-R7-2 audit): never clear a newer turn's observation.
            if activeTurnGeneration == generation {
                currentObservation = nil
            }
            await emitTiming(stage: .snapshotUpdated, detail: "reobserve-error")
            return .failure(
                reason: "Reobservation failed: \(String(describing: error))",
                userMessage: appText("Não consegui observar a tela depois dessa ação.", "I couldn't read the screen after that action.")
            )
        }

        if case let .failed(reason) = executionResult.outcome {
            guard executionResult.targetChanged else {
                var message = appText("Não consegui concluir essa ação.", "I couldn't complete that action.")
                if case let .openApplication(name) = step.action,
                   let specific = ApplicationOpenFailure.userMessage(appName: name, reason: reason) {
                    message = specific
                } else if ActionExecutor.isTextNotKept(reason) {
                    // N3: written, and gone right after; said simply, never "Pronto".
                    message = SpokenMessages.textNotKept()
                }
                return .failure(reason: reason, userMessage: message)
            }
            return .failure(
                reason: reason,
                userMessage: SpokenMessages.targetChanged(),
                targetChanged: true
            )
        }

        return .continueTurn
    }

    /// A target that other windows hide whole and that takes only a real click: the page is scrolled until it comes out
    /// from under them, and it is clicked once, by the same check of the element and of the point. Nil: it cannot be moved
    /// out, and the refusal stands.
    private func clickFromUnder(
        _ windows: [Rect], step: ActionStep, target: ScreenElement, application: AppRef?,
        turnDeadline: ContinuousClock.Instant, executedSteps: inout Int, generation: UInt64
    ) async -> ActionExecutionResult? {
        guard let snapshot = currentObservation?.snapshot, let frame = target.frame,
              let area = ScrollAreaChooser.choose(
                  in: snapshot, surroundings: await dependencies.executor.pointerSurroundings(), lastClick: lastClickPoint,
                  keeping: nil),
              area.visible.contains(frame.center),
              let way = FreePart.shift(of: frame, under: windows, within: area.visible) else { return nil }
        let action = Action.scroll(target: .focused, dx: 0, dy: way.rounded())
        guard (try? action.validate()) != nil, case .continueTurn = await runSingleStep(
            ActionStep(id: UUID(), action: action, origin: .fastPath,
                       provenance: TurnRouterEngine.provenance(
                           for: action, snapshot: snapshot, snapshotGeneration: currentObservation?.generation)),
            turnDeadline: turnDeadline, executedSteps: &executedSteps, generation: generation, reobserveAfter: false)
        else { return nil }
        diagnose("target under another window; page scrolled")
        guard (try? await timeSource.sleep(timeSource.now().advanced(by: Self.pageScrollPause))) != nil,
              activeTurnGeneration == generation else { return nil }
        // Where it has to be now: the executor reads the element again and refuses it anywhere else.
        var moved = target
        moved.frame = Rect(x: frame.minX, y: frame.minY + way.rounded(), width: frame.size.width, height: frame.size.height)
        isExecutingStep = true
        defer { isExecutingStep = false }
        return await dependencies.executor.executeStep(
            ExistingTextProtection.marked(step, request: currentRequestText), approvedTarget: moved,
            approvedDropTarget: nil, approvedApplication: application, openURLWith: nil, scrollPoint: nil)
    }

    /// What a page takes to come to rest after the wheel.
    private static let pageScrollPause: Duration = .milliseconds(250)

    /// What the words of a later turn may go on from: a scroll ("mais"), a change of tab ("próxima"), or this turn's
    /// request when it is one to repeat ("de novo"). Once something else is done, nothing is.
    private func noteFollowUp(of step: ActionStep) {
        let line = try? step.action.line
        let done: String?
        switch step.action {
        case .scroll: done = line
        // Waiting, and moving the pointer to bring a player's controls back, do nothing that was asked for.
        case .wait where step.rationale != TabCommands.switchRationale: return
        case .moveMouse: return
        default:
            done = if let line, TabCommands.isSwitchLine(line) { line } else if step.rationale == TabCommands.switchRationale {
                TabCommands.switchedLine
            } else { turnFollowUpLine }
        }
        var seek: RecentRequest.Seek?
        if case .click = step.action, step.origin == .fastPath, let turnIntent {
            seek = ScreenIntentResolver.seek(for: turnIntent, on: currentObservation?.snapshot, from: turnMediaPosition)
        }
        dependencies.recentRequest.note(done, seek: seek, isMedia: turnIsMedia, at: timeSource.now())
    }

    private func noteWhatIsAsked(_ request: Transcript?) {
        turnMediaPosition = nil
        let decision = request.map { FastPathEngine().evaluate(transcript: $0, sessionOpen: true, snapshot: nil, lastActionLine: nil) }
        turnIntent = decision?.intent
        turnIsMedia = switch decision?.intent {
        case .fullScreen, .captions, .media, .skip, .seek, .seekTo: true
        case .some: false
        case nil: request.map { PlaybackRequest.asks($0.text, opened: []) } ?? false
        }
        turnFollowUpLine = decision.flatMap { FollowUpRequest.line(of: $0, saying: request?.text ?? "") }
    }

    /// Where the media is, for a time forward or back asked for right after another: the bar may not have moved yet.
    private func mediaPosition(on snapshot: AccessibilitySnapshot?) async -> Int? {
        guard case .skip? = turnIntent, dependencies.recentRequest.hasSeek(now: timeSource.now()),
              let reading = ScreenIntentResolver.mediaPosition(in: snapshot) else { return nil }
        let playing = await dependencies.mediaPlayback?.isAudioPlaying()
        return dependencies.recentRequest.mediaPosition(reading: reading, playing: playing, now: timeSource.now())
    }

    // MARK: - Continuous loop

    /// A request done in less than this never opens the microphone: nobody could stop it, and opening and closing one
    /// would only make it slower.
    static let requestStopDelay: Duration = .milliseconds(250)

    /// A request made without holding the shortcut (by name, or in the microphone left open) leaves the hands
    /// elsewhere: while it runs, the stop-only microphone of the scroll listens for "pare". It opens beside the turn,
    /// which never waits for it, and closes with it. A session that reads its own microphone already hears the word, and
    /// so does an open conversation, whose microphone this would close; a continuous scroll opens its own.
    private func listenForStop(during transcript: Transcript, generation: UInt64) {
        guard transcript.origin == .wakePhrase || transcript.origin == .openMicrophone, voiceMonitorTask == nil,
              transcript.conversation == nil, !ScreenIntent.isContinuousScroll(transcript.text),
              canContinueGeneration(generation) else { return }
        listen(during: .request, of: transcript, generation: generation)
    }

    /// A request made with the shortcut held keeps no microphone open: one opens when it asks something, only for the
    /// answer, and closes with the question. Not while another one hears the person, and never for a typed request.
    private func listenForAnswer() {
        guard let (transcript, generation) = turnRequest, transcript.origin == .shortcut, transcript.conversation == nil,
              pendingConfirmation?.continuation != nil, requestStop == nil, !isAnsweringHeld, !isPanelListening, voiceMonitorTask == nil,
              canContinueGeneration(generation) else { return }
        listen(during: .question, of: transcript, generation: generation)
    }

    private func listen(during activity: StopListeningActivity, of transcript: Transcript, generation: UInt64) {
        guard let listener = dependencies.stopListener else { return }
        let opening = timeSource.now().advanced(by: Self.requestStopDelay)
        let task = Task { [weak self, timeSource, voice = dependencies.voice, closing = answerMicrophoneClosing] in
            if activity == .request {
                guard (try? await timeSource.sleep(opening)) != nil, !Task.isCancelled else { return }
                await voice.stopListening()
            }
            await closing?.value
            guard !Task.isCancelled else { return }
            let commands = await listener.open(locale: transcript.locale, during: activity)
            guard !Task.isCancelled else {
                await listener.close()
                return
            }
            await self?.answerMicrophoneOpened()
            for await command in commands {
                if case let .answer(answer) = command { await self?.answerPendingConfirmation(answer, of: generation) }
                guard command == .stop, let self, await self.obeysStop(of: generation) else { continue }
                // A task of its own: interrupting ends this one.
                Task { await self.interrupt(source: .voice) }
                return
            }
            if !Task.isCancelled { await self?.answerMicrophoneLost() }
        }
        requestStop = (generation, transcript, activity, task)
    }

    private func answerMicrophoneOpened() async {
        guard let id = pendingConfirmation?.id else { return }
        await inviteSpokenAnswer(to: id)
    }

    /// Nobody hears the answer any more: the question stops asking for it.
    private func answerMicrophoneLost() async {
        guard let id = pendingConfirmation?.id else { return }
        await dependencies.overlay.inviteSpokenAnswer(nil, to: id)
        if turnRequest?.transcript.origin != .typed { await inviteTheShortcut(to: id) }
    }

    /// What voice may not approve still waits for the button, and an answer to nothing is nothing.
    private func answerPendingConfirmation(_ answer: SpokenAnswer, of generation: UInt64) async {
        guard activeTurnGeneration == generation, let pending = pendingConfirmation else { return }
        guard !isOwnVoice(answer.words, began: answer.began, over: pending) else {
            return diagnose("confirmation answer ignored reason=ownVoice")
        }
        switch ConfirmationMatcher.classify(answer.words, evaluation: pending.evaluation, voiceAllowed: pending.voiceAllowed,
                                            expectedTerms: pending.expectedTerms) {
        case .approve:
            guard answer.began >= pending.since else {
                return await sayHowToAnswer(pending.id, reason: "saidBeforeTheQuestion")
            }
            let quiet = await pending.quiet?.wasQuiet(since: answer.began) ?? false
            guard activeTurnGeneration == generation, pendingConfirmation?.id == pending.id else { return }
            let measured = quiet ? .silence : await measure(answer.words, answer.wordTimes)
            // Answered, or gone, while the words were being compared.
            guard activeTurnGeneration == generation, pendingConfirmation?.id == pending.id else { return }
            if let missing = missing(answer.isByName ? .wakePhrase : .openMicrophone, answer.words, measured: measured, pending) {
                return await sayHowToAnswer(pending.id, reason: missing.rawValue)
            }
            resolvePendingConfirmation(.approved)
        case .reject:
            // A "não" with no name, said before there was a question, was to somebody else.
            guard answer.isByName || answer.began >= pending.since else {
                return diagnose("confirmation answer ignored reason=saidBeforeTheQuestion")
            }
            if !StopPhrases.stopsTheAssistant(answer.words), await measure(answer.words, answer.wordTimes) == .loudspeaker {
                return diagnose("confirmation answer ignored reason=loudspeaker")
            }
            guard activeTurnGeneration == generation, pendingConfirmation?.id == pending.id else { return }
            resolvePendingConfirmation(.declined)
        case .nonAuthorizingAffirmative: await sayHowToAnswer(pending.id, reason: "notByVoice")
        case .bargeIn: diagnose("confirmation answer ignored reason=noAnswer")
        }
    }

    private func obeysStop(of generation: UInt64) -> Bool {
        guard activeTurnGeneration == generation, activeTurnTask != nil else { return false }
        // The assistant's own voice, heard back.
        guard let speakingNow else { return true }
        return RequestStopSpotter.reading(of: speakingNow, isFinal: true) == .nothing
    }

    /// Closes what `listenForStop` opened, and returns when nothing of it is left open. Nil: of any turn.
    /// `next`: who listens right after, for whom the microphone may go on.
    private func endListeningForStop(of generation: UInt64? = nil, leavingItFor next: MicrophoneHandover? = nil) async {
        await answerMicrophoneClosing?.value
        guard let open = requestStop, generation == nil || open.generation == generation else { return }
        requestStop = nil
        open.task.cancel()
        if let next {
            await dependencies.stopListener?.close(leavingItFor: next)
        } else {
            await dependencies.stopListener?.close()
        }
        await open.task.value
    }

    /// The question is over: the microphone opened only for its answer closes, beside the step it approved.
    private func endListeningForAnswer() {
        guard let open = requestStop, open.activity == .question else { return }
        requestStop = nil
        open.task.cancel()
        answerMicrophoneClosing = Task { [listener = dependencies.stopListener] in
            await listener?.close()
            await open.task.value
        }
    }

    /// Runs one step again and again until the person stops it (`ContinuousActionRunner`). Each step goes
    /// through `runSingleStep`: the same gate, executor, journal and re-observation as any other step.
    ///
    /// The request microphone is closed for the loop and the stop-only one opens in its place; it closes when
    /// the loop ends, however it ends. The pill shows "Rolando… diga pare" the whole time, or how to stop with the
    /// keyboard when that microphone could not open.
    private func runContinuously(
        _ request: ContinuousActionRequest,
        transcript: Transcript,
        turnID: UUID,
        turnDeadline: ContinuousClock.Instant,
        generation: UInt64
    ) async {
        guard canContinueGeneration(generation) else { return }
        // The loop's own listening, which also hears directions, takes the place of the request's.
        await endListeningForStop(of: generation)
        await dependencies.voice.stopListening()
        var commands = AsyncStream<ContinuousVoiceCommand> { $0.finish() }
        var listening = false
        if let listener = dependencies.stopListener {
            commands = await listener.open(locale: transcript.locale)
            listening = await listener.isListening
        }
        let detail = listening ? SpokenMessages.continuousScrolling() : SpokenMessages.continuousScrollingUnheard()
        // Closed before the loop could start: nothing is left open.
        guard canContinueGeneration(generation) else {
            await dependencies.stopListener?.close()
            return
        }
        continuousRun = ContinuousRunStatus(action: request.action, detail: detail, listeningForStop: listening)
        continuousRunGeneration = generation
        continuousScrollAnchor = nil
        continuousGlide = dependencies.executor.glidesScrolls ? ContinuousGlide(startedAt: timeSource.now()) : nil
        await showActing(detail: detail, expectedGeneration: generation)
        diagnose("continuous started action=\(LoopDiagnostics.verb(of: request.action)) stopListening=\(listening)")

        let runner = ContinuousActionRunner(clock: timeSource)
        let reason = await runner.run(request, step: { [weak self] action in
            await self?.runContinuousStep(action, turnDeadline: turnDeadline, generation: generation) ?? .stopped
        }, commands: commands, listening: listening, turned: { [weak self] up in
            Task { await self?.noteContinuousTurn(up: up, generation: generation) }
        })

        let stepsRun = continuousRun?.stepsRun ?? 0
        let lastAction = continuousRun?.action ?? request.action
        // A newer loop may already own the microphone and the status (a request said right after an
        // interruption): only this loop's own are closed and cleared.
        if continuousRunGeneration == generation {
            continuousGlide?.reading?.cancel()
            // "mais" after it scrolls by a whole step, not by a turn of the glide.
            if continuousGlide != nil, stepsRun > 0 {
                noteFollowUp(of: ActionStep(id: UUID(), action: lastAction, origin: .fastPath))
            }
            continuousGlide = nil
            await dependencies.stopListener?.close(leavingItFor: .nextRequest)
            if continuousRunGeneration == generation {
                continuousRun = nil
                continuousRunGeneration = nil
            }
        }
        diagnose("continuous stopped reason=\(reason.rawValue) steps=\(stepsRun)")

        switch reason {
        case .interrupted:
            // Whoever cancelled the turn (Esc, mouse, keyboard, a new request) already says so.
            launchDetachedTeardownIfActive(generation: generation)
        case .stepFailed:
            // `runSingleStep` already said why on the pill when it had something to say.
            guard canContinueGeneration(generation) else { return }
            launchDetachedTeardownIfActive(generation: generation)
            await emitTiming(stage: .turnFinished, turnID: turnID, detail: "continuous-\(reason.rawValue)")
            if state == .acting { await transition(to: .idle, detail: nil, expectedGeneration: generation) }
        case .listeningLost:
            launchDetachedTeardownIfActive(generation: generation)
            await presentFailure(SpokenMessages.continuousListeningLost(), generation: generation)
            guard canContinueGeneration(generation) else { return }
            await emitTiming(stage: .turnFinished, turnID: turnID, detail: "continuous-\(reason.rawValue)")
            await transition(to: .idle, detail: nil, expectedGeneration: generation)
        case .stopPhrase, .endOfContent, .timeLimit:
            guard canContinueGeneration(generation) else { return }
            if reason == .endOfContent, case let .scroll(_, _, dy) = lastAction {
                await presentNotice(SpokenMessages.continuousScrollEnded(up: dy > 0), generation: generation, state: .acting)
                guard canContinueGeneration(generation) else { return }
            }
            launchDetachedTeardownIfActive(generation: generation)
            await emitTiming(stage: .turnFinished, turnID: turnID, detail: "continuous-\(reason.rawValue)")
            await transition(to: .idle, detail: nil, expectedGeneration: generation)
        }
    }

    /// A direction heard by the stop-only microphone turned the loop's scroll ("agora role para cima").
    private func noteContinuousTurn(up: Bool, generation: UInt64) {
        guard continuousRunGeneration == generation, var run = continuousRun,
              case let .scroll(target, dx, dy) = run.action else { return }
        run.action = .scroll(target: target, dx: dx, dy: up ? abs(dy) : -abs(dy))
        continuousRun = run
        diagnose("continuous turned direction=\(up ? "up" : "down")")
    }

    /// One step of the loop (the request's own, or the same scroll turned round), and whether it changed the screen.
    private func runContinuousStep(
        _ action: Action,
        turnDeadline: ContinuousClock.Instant,
        generation: UInt64
    ) async -> ContinuousStepOutcome {
        guard canContinueGeneration(generation) else { return .stopped }
        if continuousGlide != nil, case let .scroll(target, _, dy) = action {
            return await glide(target: target, up: dy > 0, turnDeadline: turnDeadline, generation: generation)
        }
        let before = currentObservation
        let step = continuousStep(action)
        // The loop has its own limits (time, stop phrase, end of page): its steps never use up the turn's.
        var stepsOfThisCall = 0
        let result = await runSingleStep(
            step, turnDeadline: turnDeadline, executedSteps: &stepsOfThisCall, generation: generation
        )
        switch result {
        case .continueTurn:
            continuousRun?.stepsRun += 1
            return .done(screenChanged: ContinuousScreenChange.changed(before: before, after: currentObservation))
        case let .failure(reason, userMessage, _, _):
            _ = reason
            diagnose("continuous step failed")
            await presentFailure(userMessage, generation: generation)
            return .stopped
        case .stopTurnCleanly, .stopTurnInterrupted, .stopTurnLimitReached:
            return .stopped
        }
    }

    private func continuousStep(_ action: Action) -> ActionStep {
        ActionStep(
            id: UUID(), action: action, origin: .fastPath,
            provenance: currentObservation.map {
                StepProvenance(referencedElementIDs: [], textFromScreen: false, snapshotGeneration: $0.generation ?? 0)
            }
        )
    }

    /// One small turn of the wheel of a glide. The first goes through `runSingleStep`, as any step: gate, executor and
    /// journal. The next ones only turn the wheel at the point that one was approved for, while a short reading behind
    /// them, once a second, finds everything still as approved (`readDuringGlide`). Whatever does not is judged by a
    /// whole step again, which refuses, asks or goes around as always. Nothing here waits for the screen to settle.
    private func glide(
        target: ActionTarget, up: Bool, turnDeadline: ContinuousClock.Instant, generation: UInt64
    ) async -> ContinuousStepOutcome {
        guard var glide = continuousGlide else { return .stopped }
        if glide.readingFailed {
            diagnose("continuous step failed")
            await presentFailure(
                appText("Não consegui observar a tela depois dessa ação.", "I couldn't read the screen after that action."),
                generation: generation)
            return .stopped
        }
        let now = timeSource.now()
        let changed = glide.changed
        glide.changed = nil
        if glide.reading == nil, glide.readAt.duration(to: now) >= ContinuousActionRequest.glideReadingInterval {
            glide.reading = Task { [weak self] in await self?.readDuringGlide(up: up, generation: generation) }
        }
        // Nobody knows what is there now: the wheel waits, and goes on from here.
        if glide.approvedAt.duration(to: now) >= ContinuousActionRequest.glideReadingLimit {
            glide.lastTurnAt = now
            continuousGlide = glide
            return .gliding(screenChanged: changed)
        }
        let distance = glide.distance(at: now)
        glide.turns += 1
        let checksWindow = glide.turns % ContinuousActionRequest.glideTurnsPerWindowCheck == 0
        continuousGlide = glide
        guard distance > 0 else { return .gliding(screenChanged: changed) }
        let dy = up ? distance : -distance
        if let wheel = glide.wheel,
           await dependencies.executor.glide(dx: 0, dy: dy, at: wheel.point, in: wheel.app, checksWindow: checksWindow) {
            guard canContinueGeneration(generation) else { return .stopped }
            continuousRun?.stepsRun += 1
            return .gliding(screenChanged: changed)
        }
        guard canContinueGeneration(generation) else { return .stopped }
        continuousGlide?.wheel = nil
        // A reading gives every element a new number: a whole step waits for it, and is judged on it.
        guard continuousGlide?.reading == nil else { return .gliding(screenChanged: changed) }
        // The loop has its own limits (time, stop phrase, end of page): its steps never use up the turn's.
        var stepsOfThisCall = 0
        let result = await runSingleStep(
            continuousStep(.scroll(target: target, dx: 0, dy: dy)), turnDeadline: turnDeadline,
            executedSteps: &stepsOfThisCall, generation: generation, reobserveAfter: false)
        switch result {
        case .continueTurn:
            continuousRun?.stepsRun += 1
            noteFollowUp(of: continuousStep(.scroll(
                target: target, dx: 0, dy: up ? ContinuousActionRequest.scrollStepDistance : -ContinuousActionRequest.scrollStepDistance)))
            return .gliding(screenChanged: changed)
        case let .failure(_, userMessage, _, _):
            diagnose("continuous step failed")
            await presentFailure(userMessage, generation: generation)
            return .stopped
        case .stopTurnCleanly, .stopTurnInterrupted, .stopTurnLimitReached:
            return .stopped
        }
    }

    /// The short reading behind a glide: whether the page moved since the last one, and whether a whole step would be
    /// allowed at once on what is there now, over the same area. When not, the next turn is that whole step.
    private func readDuringGlide(up: Bool, generation: UInt64) async {
        func isRunning() -> Bool {
            !Task.isCancelled && continuousRunGeneration == generation && continuousGlide != nil && canContinueGeneration(generation)
        }
        let update = try? await dependencies.observer.readNow()
        guard isRunning() else { return }
        guard let update else {
            continuousGlide?.readingFailed = true
            return
        }
        let before = continuousGlide?.lastReading
        continuousGlide?.lastReading = update
        continuousGlide?.changed = before == nil || ContinuousScreenChange.changed(before: before, after: update)
        currentObservation = update
        await readWholePageIfNeeded()
        guard isRunning() else { return }
        let isStillApproved = await glideMayGoOn(up: up)
        guard isRunning() else { return }
        if !isStillApproved { continuousGlide?.wheel = nil }
        let now = timeSource.now()
        continuousGlide?.readAt = now
        continuousGlide?.approvedAt = now
        continuousGlide?.reading = nil
    }

    private func glideMayGoOn(up: Bool) async -> Bool {
        guard let wheel = continuousGlide?.wheel, let snapshot = currentObservation?.snapshot,
              snapshot.app.pid == wheel.app.pid else { return false }
        let step = continuousStep(.scroll(target: .focused, dx: 0, dy: up ? 1 : -1))
        guard !stepActsOnSuspiciousPage(step) else { return false }
        let surroundings = await dependencies.executor.pointerSurroundings()
        guard let scroll = ScrollAreaChooser.choose(
            in: snapshot, surroundings: surroundings, lastClick: lastClickPoint, keeping: continuousScrollAnchor),
              scroll.visible.contains(wheel.point) else { return false }
        let context = await makeGateContext(for: step, resolvedElement: scroll.area, screenTextInPrompt: false)
        guard Self.isAllow(await dependencies.gate.evaluate(step: step, context: context)) else { return false }
        return await dependencies.executor.wheelReaches(scroll.area, at: wheel.point)
    }

    // MARK: - Safety refusal

    /// Refuses `step` for safety: journal, events, the sentence on the pill and aloud, held as long as an error.
    private func refuseForSafety(_ step: ActionStep, reason: String, generation: UInt64) async -> StepFlowResult {
        let code = LoopDiagnostics.blockCode(forMessage: reason)
        diagnose("step blocked action=\(LoopDiagnostics.verb(of: step.action)) origin=\(step.loggedOrigin) reason=\(code)")
        diagnose("interrupted source=safety reason=\(code)")
        let skipped: ActionOutcome = .skipped(reason: reason)
        await dependencies.journal.record(
            step: step,
            outcome: skipped,
            duration: .zero,
            interruptSource: .safety,
            effectApplied: false
        )
        await dependencies.eventBus.publish(.stepFinished(step, skipped))
        await dependencies.eventBus.publish(.interrupted(.safety))
        await transition(to: .interrupted, detail: reason, expectedGeneration: generation)
        await speakReply(reason, generation: generation)
        // The sentence says why the step was refused: it stays up as long as an error does.
        scheduleInterruptedReset(hold: max(configuration.interruptedDisplayDuration, configuration.explanationDisplayDuration))
        return .stopTurnInterrupted
    }

    // MARK: - Suspicious page

    private func readForSuspiciousPage(_ observation: ObservationUpdate?) {
        if suspiciousPage.observe(observation) {
            diagnose("suspicious page marked source=screen signals=[\(suspiciousPage.signals.joined(separator: ","))]")
        }
    }

    /// The first step on a document waits (bounded) for the reading of its whole tree, so text cut from the
    /// observation (past its bound, or in a box with no area) still counts, for this rule and for the gate's. A long page
    /// is read on behind: each step looks at what is known by then, without waiting for more.
    private func readWholePageIfNeeded() async {
        if let document = suspiciousPage.needsFullReading,
           let scanner = dependencies.observer as? any PageInstructionScanning,
           let snapshot = currentObservation?.snapshot {
            let started = timeSource.now()
            defer { diagnose("page sweep waited ms=\(Int(started.duration(to: timeSource.now()) / .milliseconds(1)))") }
            switch await Self.boundedFullReading(scanner, snapshot: snapshot, limit: Self.fullPageReadingWait) {
            case .late:
                // The next step on this document asks again (the reading goes on in the observer).
                diagnose("suspicious page full reading late")
            case let .read(reading):
                if suspiciousPage.merge(fullReading: reading?.assessment, isWhole: reading?.isWhole ?? true, for: document) {
                    diagnose("suspicious page marked source=fullTree signals=[\(suspiciousPage.signals.joined(separator: ","))]")
                }
            }
        }
    }

    /// Whether `step` is the navigation the person's own words ask for (`PersonNavigation`).
    private func isAskedNavigation(_ step: ActionStep) -> Bool {
        step.origin == .fastPath && turnNavigation?.isDone(by: step.action, on: currentObservation?.snapshot) == true
    }

    /// Whether `step` acts on the page in front and that page carries instructions aimed at the agent.
    private func stepActsOnSuspiciousPage(_ step: ActionStep) -> Bool {
        SuspiciousPagePolicy.blocks(
            step.action,
            page: suspiciousPage.markedFront,
            targetApplication: targetApplication(of: step.action)
        )
    }

    private enum FullPageReading: Sendable {
        /// The reading came; nil when the tree could not be read.
        case read(PageInstructionScan?)
        /// It did not come within the wait.
        case late
    }

    private static func boundedFullReading(
        _ scanner: any PageInstructionScanning,
        snapshot: AccessibilitySnapshot,
        limit: Duration
    ) async -> FullPageReading {
        // Not a task group: a group waits for every child, and the reading cannot be cancelled once the
        // observer started it. The first of the two answers wins; the other is dropped.
        let first = ObserverValueWaiter<FullPageReading>()
        Task { first.complete(.read(await scanner.pageInstructionScan(for: snapshot))) }
        let timer = Task {
            try? await Task.sleep(for: limit)
            first.complete(.late)
        }
        let answer = await withTaskCancellationHandler {
            await first.wait()
        } onCancel: {
            first.complete(.late)
        }
        timer.cancel()
        return answer
    }

    /// The application an element-referencing step lands in, when the observation says; nil for keys, typing
    /// into the focus and points, which land in the application in front.
    private func targetApplication(of action: Action) -> AppRef? {
        guard let observation = currentObservation else { return nil }
        for id in Self.elementReferences(in: action) {
            if let owner = observation.metadata?.elementOwners[id] { return owner }
            if let app = observation.snapshot.elements.first(where: { $0.id == id })?.app { return app }
        }
        return nil
    }

    // MARK: - Gate Context

    private func makeGateContext(
        for step: ActionStep,
        resolvedElement: ScreenElement?,
        screenTextInPrompt: Bool,
        pointHits: [ObservedHit] = []
    ) async -> StepGateContext {
        let observation = currentObservation
        let snapshot = observation?.snapshot
        var resolvedBundleID: String?
        var resolvedDisplayName: String?
        var nameFromRequest = false
        if case let .openApplication(name) = step.action {
            if let application = applicationResolver?.resolveExactApplication(named: name) {
                resolvedBundleID = application.bundleID
                resolvedDisplayName = application.displayName
                nameFromRequest = Self.applicationNamed(in: currentRequestText, names: [application.displayName, name])
                    || currentMentionedApplications.contains {
                        $0.bundleID.caseInsensitiveCompare(application.bundleID) == .orderedSame
                    }
            } else if let mentioned = currentMentionedApplications.first(where: {
                $0.bundleID.caseInsensitiveCompare(name) == .orderedSame
                    || $0.displayName.caseInsensitiveCompare(name) == .orderedSame
            }) {
                resolvedBundleID = mentioned.bundleID
                resolvedDisplayName = mentioned.displayName
                nameFromRequest = true
            }
        }
        let enrichment = await dependencies.gateContextEnrichmentProvider?.enrichment(
            for: step,
            snapshot: snapshot
        )
        let metadata = observation?.metadata
        var context = StepGateContext(
            snapshot: snapshot,
            focusedApp: metadata?.focusedApp ?? snapshot?.app,
            elementOwner: elementOwner(for: step.action, resolvedElement: resolvedElement, observation: observation, pointHits: pointHits),
            focusedElement: metadata?.focusedElement,
            elementOwners: metadata?.elementOwners ?? [:],
            secureElementIDs: metadata?.secureElementIDs ?? [],
            focusedElementIsSecure: metadata?.focusedElementIsSecure ?? false,
            ownVersaillesElementIDs: metadata?.ownVersaillesElementIDs ?? [],
            containsScreenReadText: metadata?.containsScreenReadText ?? false,
            screenTextSource: metadata?.screenTextSource,
            screenTextInPrompt: screenTextInPrompt,
            now: Date(),
            // The page in front, once marked, keeps its score for every step a model planned from the screen, even
            // when the instructions are out of this observation (whole-tree reading, earlier turn).
            injectionProbability: Self.higherScore(
                enrichment?.injectionProbability,
                screenTextInPrompt
                    ? Self.higherScore(screenInstructionScore(for: observation), suspiciousPage.markedFrontScore)
                    : nil
            ),
            clipboard: enrichment?.clipboard,
            resolvedElement: resolvedElement,
            pointHitIsSecure: pointHits.contains(where: \.isSecure),
            pointHitIsOwnVersaillesUI: pointHits.contains(where: \.isOwnVersaillesUI),
            url: enrichment?.url ?? explicitURL(in: step.action),
            effectiveInput: enrichment?.effectiveInput,
            sensitiveFlows: enrichment?.sensitiveFlows ?? [],
            expectedConfirmationTerms: enrichment?.expectedConfirmationTerms ?? [],
            stepProvenance: step.provenance,
            resolvedApplicationBundleID: resolvedBundleID,
            resolvedApplicationDisplayName: resolvedDisplayName,
            applicationNameFromUserRequest: nameFromRequest,
            userRequestText: currentRequestText,
            turnID: activeTurnID,
            speaker: currentSpeaker,
            isWebPage: enrichment?.isWebPage ?? false
        )
        context.frontApplicationWasOpenedByThisRequest = turnOpenedApplication.map {
            Self.sameApplication(metadata?.focusedApp ?? snapshot?.app, $0)
        } ?? false
        context.followsSensitiveApplication = sensitiveApplicationSeenAt.map {
            timeSource.now() - $0 < Self.sensitiveApplicationMemory
        } ?? false
        return context
    }

    /// How long an address is still judged as beside the password manager or the terminal that was in front.
    private static let sensitiveApplicationMemory = Duration.seconds(60)

    private func noteSensitiveApplication(_ observation: ObservationUpdate?) {
        guard let observation else { return }
        let front = [observation.metadata?.focusedApp, observation.snapshot.app]
        if front.contains(where: { SurfaceClassifier.isPasswordManagerSurface(app: $0) || SurfaceClassifier.isShellSurface(app: $0) }) {
            sensitiveApplicationSeenAt = timeSource.now()
        }
    }

    /// The score of instructions aimed at the agent in the screen text this turn sent to the model.
    ///
    /// The step being judged comes after that reading, so the highest score seen in the turn applies, even
    /// when the page changed since (a click scrolled the injected text away). Each observation is scanned
    /// once; the scan is local and deterministic (no model, no network).
    private func screenInstructionScore(for observation: ObservationUpdate?) -> Double {
        if let observation {
            let key = ScoredObservationKey(observation)
            if key != scoredObservationKey {
                scoredObservationKey = key
                let assessment = ScreenInstructionDetector.assess(snapshot: observation.snapshot)
                turnScreenInstructionScore = max(turnScreenInstructionScore, assessment.probability)
            }
        }
        return turnScreenInstructionScore
    }

    private static func higherScore(_ first: Double?, _ second: Double?) -> Double? {
        switch (first, second) {
        case let (first?, second?):
            if first.isNaN || second.isNaN { return .nan }
            return max(first, second)
        case let (first?, nil): return first
        case let (nil, second?): return second
        case (nil, nil): return nil
        }
    }

    /// Whether one of the names appears as whole words in the person's own request. Screen text never
    /// reaches this check, so a name that only the screen showed does not count.
    private static func applicationNamed(in requestText: String?, names: [String]) -> Bool {
        guard let requestText else { return false }
        let request = " \(TextNormalizer.normalize(requestText)) "
        return names.contains { name in
            let candidate = TextNormalizer.normalize(name)
            return !candidate.isEmpty && request.contains(" \(candidate) ")
        }
    }

    private func elementOwner(
        for action: Action,
        resolvedElement: ScreenElement?,
        observation: ObservationUpdate?,
        pointHits: [ObservedHit] = []
    ) -> AppRef? {
        if let resolvedElement {
            // A restrictive point hit (secure / own Versailles UI, L-R5-4) overrides the
            // snapshot element's own app: the gate must see the most restrictive
            // endpoint's owner, never the harmless element's.
            if let preferred = Self.preferredPointHit(in: pointHits),
               resolvedElement.id == preferred.id,
               Self.restrictiveness(of: preferred) > 0 {
                let hitOwner = preferred.owner
                return hitOwner
            }
            if let owner = observation?.metadata?.elementOwners[resolvedElement.id] {
                return owner
            }
            if let app = resolvedElement.app {
                return app
            }
        }
        for id in Self.elementReferences(in: action) {
            if let owner = observation?.metadata?.elementOwners[id] {
                return owner
            }
        }
        if Self.targetsFocusedElement(action) {
            return observation?.metadata?.focusedElement?.owner
        }
        // Raw-tree point hit owner (item A): a `.point` click/drag has no element reference,
        // so the hit owner is the only ownership fact the gate can block on. For a drag the
        // MOST RESTRICTIVE endpoint wins (L-R5-4): a secure/own-UI endpoint's owner is the
        // elementOwner, never the unconstrained first endpoint's.
        return Self.preferredPointHit(in: pointHits)?.owner
    }

    /// Raw-tree hits for point-carrying actions, gathered before gate evaluation (item A).
    /// One entry per endpoint, nil where nothing was found.
    /// Clicks/drags by point hit-test both endpoints (drag origin and destination) against the
    /// observer's unfiltered raw snapshot via `DetailedObserver.hitTest(_:)`, so own
    /// Versailles UI and system dialogs pruned from the planner snapshot still reach the gate.
    /// Without a `DetailedObserver` or without hits, returns `[]` and behaviour is unchanged --
    /// nothing relaxes; the hit facts only ever add conservative secure/own-UI signals.
    private func endpointHits(for action: Action) async -> [ObservedHit?] {
        guard let detailed = dependencies.observer as? any DetailedObserver else { return [] }
        let points = Self.pointEndpoints(in: action)
        guard !points.isEmpty else { return [] }
        var hits: [ObservedHit?] = []
        for point in points {
            hits.append(await detailed.hitTest(point))
        }
        return hits
    }

    /// Resolves a hit id back to the planner-facing snapshot element when it survives pruning;
    /// a pruned own-UI hit resolves to `nil` (its `isOwnVersaillesUI` fact still reaches the gate).
    private func pointHitElement(_ hit: ObservedHit?) -> ScreenElement? {
        guard let hit else { return nil }
        return currentObservation?.snapshot.elements.first(where: { $0.id == hit.id })
    }

    /// The most restrictive hit wins (L-R5-4): secure beats own-UI beats unconstrained; ties
    /// (both endpoints equally restrictive, or none restrictive) keep the first endpoint.
    /// `resolvedElement` and `elementOwner` are derived from the winner so a drag onto a
    /// secure field / own Versailles UI never reports the harmless other endpoint.
    private static func preferredPointHit(in hits: [ObservedHit]) -> ObservedHit? {
        hits.max { lhs, rhs in restrictiveness(of: lhs) < restrictiveness(of: rhs) }
    }

    private static func restrictiveness(of hit: ObservedHit) -> Int {
        if hit.isSecure { return 2 }
        if hit.isOwnVersaillesUI { return 1 }
        return 0
    }

    private static func pointEndpoints(in action: Action) -> [Point] {
        switch action {
        case let .click(.point(point), _, _):
            return [point]
        case let .scroll(.point(point), _, _):
            return [point]
        case let .typeText(_, .some(.point(point))):
            return [point]
        case let .drag(from, to):
            return [from, to]
        default:
            return []
        }
    }

    private func explicitURL(in action: Action) -> URL? {
        guard case let .openURL(url) = action else { return nil }
        return url
    }

    // MARK: - Confirmation Flow

    private func runConfirmation(
        request asked: ConfirmationRequest,
        evaluation: SafetyEvaluation?,
        voiceAllowed: Bool,
        expectedTerms: [String],
        generation: UInt64
    ) async -> ConfirmationOutcome {
        // M16: whoever confirms reads first what will be left empty ("Não preencho senha nem cartão.").
        var shown = asked
        shown.summary = withheldDataPrefixed(asked.summary)
        let request = shown
        let (voiceStream, voiceContinuation) = AsyncStream.makeStream(
            of: ConfirmationOutcome.self,
            bufferingPolicy: .bufferingNewest(1)
        )
        // Install BEFORE publishing .confirmationRequested so immediate replies never race.
        installPendingConfirmation(
            request: request,
            evaluation: evaluation,
            voiceAllowed: voiceAllowed,
            expectedTerms: SpokenApproval.terms(for: request, evaluation: evaluation, given: expectedTerms),
            continuation: voiceContinuation
        )
        let shouldSpeak = configuration.speakReplies && !configuration.silentMode
        pendingConfirmation?.aloud = shouldSpeak ? request.summary : nil
        await dependencies.stopListener?.expectAnswer(ExpectedAnswer(aloud: shouldSpeak ? request.summary : nil))

        await transition(to: .awaitingConfirmation, detail: request.summary, expectedGeneration: generation)
        await dependencies.eventBus.publish(.confirmationRequested(request))

        let timeoutDuration = Self.effectiveConfirmationTimeout(
            expiresAt: request.expiresAt,
            fallback: configuration.confirmationTimeout
        )

        let overlay = dependencies.overlay
        let voice = dependencies.voice
        let locale = configuration.defaultLocale

        // Start confirmation prompt speech without blocking overlay/voice resolution.
        speakingNow = shouldSpeak ? request.summary : nil
        let speechTask: Task<Void, Never>? = shouldSpeak ? Task {
            try? await voice.speak(request.summary, voice: nil, locale: locale)
            questionWasRead(request.id)
        } : nil

        // The coordinator owns the expiration timer. Overlay, voice and timeout feed an
        // unbounded stream through unstructured tasks; the first outcome wins and the loser is
        // abandoned rather than awaited, so a non-cooperative overlay cannot delay expiration.
        let (outcomeStream, outcomeContinuation) = AsyncStream.makeStream(of: ConfirmationOutcome.self)

        let overlayTask = Task {
            let approved = await overlay.requestConfirmation(request)
            outcomeContinuation.yield(Task.isCancelled ? .cancelled : (approved ? .approved : .declined))
        }
        listenForAnswer()
        let invitation = Task { await inviteSpokenAnswer(to: request.id) }
        let voiceResolutionTask = Task {
            for await result in voiceStream {
                outcomeContinuation.yield(result)
                break
            }
        }
        let confirmationClock = timeSource
        let confirmationDeadline = confirmationClock.now().advanced(by: timeoutDuration)
        let timeoutTask = Task {
            do {
                try await confirmationClock.sleep(confirmationDeadline)
                outcomeContinuation.yield(.expired)
            } catch {
                // Cancellation of the loser needs no outcome.
            }
        }

        let outcome = await withTaskCancellationHandler {
            for await result in outcomeStream {
                return result
            }
            return .cancelled
        } onCancel: {
            speechTask?.cancel()
            voiceContinuation.yield(.cancelled)
            voiceContinuation.finish()
            outcomeContinuation.yield(.cancelled)
        }

        endedQuestion = (request.id, outcome)
        overlayTask.cancel()
        invitation.cancel()
        endListeningForAnswer()
        voiceResolutionTask.cancel()
        timeoutTask.cancel()
        speechTask?.cancel()
        voiceContinuation.finish()
        outcomeContinuation.finish()
        await dependencies.voice.stopSpeaking()
        speakingNow = nil

        if outcome == .expired {
            // Dismissal is best-effort and deliberately not awaited: even an overlay that ignores
            // cancellation cannot keep the turn alive past its own confirmation deadline.
            Task.detached(priority: .userInitiated) {
                await overlay.hide()
            }
        }

        clearPendingConfirmation(id: request.id)
        if pendingConfirmation == nil { await dependencies.stopListener?.expectAnswer(nil) }
        return outcome
    }

    private func installPendingConfirmation(
        request: ConfirmationRequest,
        evaluation: SafetyEvaluation?,
        voiceAllowed: Bool,
        expectedTerms: [String],
        continuation: AsyncStream<ConfirmationOutcome>.Continuation
    ) {
        // Finish any stale continuation defensively.
        pendingConfirmation?.continuation?.yield(.cancelled)
        pendingConfirmation?.continuation?.finish()
        pendingConfirmation = PendingConfirmation(
            id: request.id,
            request: request,
            evaluation: evaluation,
            voiceAllowed: voiceAllowed,
            expectedTerms: expectedTerms,
            continuation: continuation,
            quiet: dependencies.mediaPlayback.map { [timeSource] in QuietWatch($0, now: timeSource.now) },
            since: timeSource.now()
        )
        if let quiet = pendingConfirmation?.quiet { Task { await quiet.start() } }
    }

    private func resolvePendingConfirmation(_ outcome: ConfirmationOutcome) {
        guard let continuation = pendingConfirmation?.continuation else { return }
        pendingConfirmation?.continuation = nil
        continuation.yield(outcome)
        continuation.finish()
    }

    private func clearPendingConfirmation(id: UUID) {
        guard pendingConfirmation?.id == id else { return }
        pendingConfirmation?.continuation?.yield(.cancelled)
        pendingConfirmation?.continuation?.finish()
        pendingConfirmation = nil
    }

    // MARK: - Local Steps In Order & Direct Writing

    private func diagnose(_ line: String) {
        dependencies.diagnostics?(line)
    }

    private func rememberPlannedScreen(_ observation: ObservationUpdate?) {
        guard let observation, let generation = observation.generation, generation > 0,
              recentScreens.last?.generation != generation else { return }
        recentScreens.removeAll { $0.generation == generation }
        recentScreens.append((generation, observation.snapshot))
        if recentScreens.count > recentScreensKept {
            recentScreens.removeFirst(recentScreens.count - recentScreensKept)
        }
    }

    /// The step addressed to the screen as it is now, or nil when the change touched what it points at (or the
    /// screen it was planned on is no longer known): then the answer is cut there, as before.
    private func plannerStepCarriedOver(_ step: ActionStep, written: [ScreenElement]) -> ActionStep? {
        guard let observation = currentObservation, let nowGeneration = observation.generation else { return nil }
        guard let planned = step.provenance?.snapshotGeneration, planned > 0 else { return nil }
        if planned == nowGeneration { return step }
        guard let earlier = recentScreens.last(where: { $0.generation == planned })?.snapshot else { return nil }
        return PlannerRoundPolicy.carriedOver(
            step, plannedOn: earlier, now: observation.snapshot, nowGeneration: nowGeneration, written: written
        )
    }

    /// Whether `step` was planned on a screen read before the one its turn was routed on.
    private static func isPlanned(_ step: ActionStep, before routedGeneration: UInt64?) -> Bool {
        guard let planned = step.provenance?.snapshotGeneration, planned > 0,
              let routedGeneration else { return false }
        return planned < routedGeneration
    }

    /// `plannerStepCarriedOver` for a step of a plan drafted while the person spoke (`draftCarriedOver`).
    private func draftStepCarriedOver(
        _ step: ActionStep, routed: AccessibilitySnapshot?, focusIsThePlanned: Bool
    ) -> ActionStep? {
        guard let routed, let observation = currentObservation, let nowGeneration = observation.generation,
              let earlier = plannedScreen(of: step) else { return nil }
        return PlannerRoundPolicy.draftCarriedOver(
            step, plannedOn: earlier, routed: routed, now: observation.snapshot, nowGeneration: nowGeneration,
            focusIsThePlanned: focusIsThePlanned
        )
    }

    /// The model read the earlier screen: instructions aimed at the agent there count for this turn too.
    private func scoreScreenOfDraft(_ step: ActionStep) {
        guard let earlier = plannedScreen(of: step) else { return }
        turnScreenInstructionScore = max(
            turnScreenInstructionScore, ScreenInstructionDetector.assess(snapshot: earlier).probability
        )
    }

    private func plannedScreen(of step: ActionStep) -> AccessibilitySnapshot? {
        guard let planned = step.provenance?.snapshotGeneration, planned > 0 else { return nil }
        return recentScreens.last { $0.generation == planned }?.snapshot
    }

    /// The field a typing step writes into, as it is now: the one it names, or the focus.
    private func fieldWritten(by action: Action) -> ScreenElement? {
        guard case let .typeText(_, target) = action, let snapshot = currentObservation?.snapshot else { return nil }
        let field: ElementID?
        switch target {
        case let .element(id): field = id
        case nil, .focused: field = snapshot.focusedElement
        case .point: field = nil
        }
        return snapshot.elements.first { $0.id == field }
    }

    /// What the current turn did, for the planner. The planner's prompt calls the history "steps done: never
    /// repeat them", so showing it what an earlier turn did made a repeated request look done already, and
    /// the planner answered `done` with nothing done (the field log, 20/12/2026). The journal itself keeps
    /// everything; only what the planner is shown is scoped.
    private func currentTurnHistory() async -> [JournalEntry] {
        let entries = await dependencies.journal.entries()
        // The baseline entry gone means the journal dropped it for age: everything left is newer.
        guard let baseline = turnJournalBaseline, let index = entries.lastIndex(where: { $0.id == baseline }) else {
            return entries
        }
        return Array(entries[(index + 1)...])
    }

    /// The request's own local step that ran while the person was still speaking: never done twice.
    private func wasDoneWhileSpeaking(_ step: ActionStep) -> Bool {
        step.origin == .fastPath && turnStepsDoneWhileSpeaking.contains(step.action)
    }

    /// Logs how long after the end of speech (or the start of the turn, for typed text) a milestone came.
    private func diagnoseMark(_ mark: String) {
        guard let clock = activeTurnClock else { return }
        let origin = clock.speechEndedAt ?? clock.startedAt
        diagnose("turn mark=\(mark) ms=\(TextModelCallReport.milliseconds(origin.duration(to: clock.clock.now)))")
    }

    private static func sameApplication(_ lhs: AppRef?, _ rhs: AppRef) -> Bool {
        guard let lhs else { return false }
        if let left = lhs.bundleID, let right = rhs.bundleID {
            return left.caseInsensitiveCompare(right) == .orderedSame
        }
        return lhs.pid == rhs.pid
    }

    /// The request's own local `open-url` right after its own opening ("open <app>, go to <site>…")
    /// goes to the app it opened, which the platform uses only when that app opens such URLs (a browser).
    /// Every other `open-url`, the planner's included, keeps its default handler.
    private func urlApplication(for step: ActionStep) -> AppRef? {
        guard step.origin == .fastPath, case .openURL = step.action else { return nil }
        return turnOpenedApplication
    }

    /// The journal's reason for a step kept from writing into the item already open (M8).
    static let newItemNotCreatedReason = "Not written: the request asks for a new item and this one was already open"

    /// M8: the item already open, with text in it, that `step` would write into while the request asks for a new
    /// item and no new item was made this turn (or this one was refused before). Nil when the step may run.
    ///
    /// Only multiline fields count (a document body, a note): a search or address field is not the item. An empty
    /// field is never refused, so a new item made by any means (Cmd+N, a menu, a button) takes the text.
    ///
    /// The FastPath's own steps are held to it too (N1 c): "escreve num documento novo um poema" once went
    /// out as a literal `type` into the document in front. Pieces of a direct write are not: they only ever go into
    /// the item the request just made.
    private func openItemWriteRefusal(for step: ActionStep) -> ScreenElement? {
        guard turnRequestedNewItem != nil, step.rationale != ActionStep.directWriteRationale else { return nil }
        let observation = currentObservation
        let target: ScreenElement?
        switch step.action {
        case let .typeText(text, into):
            guard !text.isEmpty else { return nil }
            if case let .element(id) = into {
                target = observation?.snapshot.elements.first { $0.id == id }
            } else {
                target = implicitFocusedElement(for: step.action, observation: observation)
            }
        case let .setValue(id, _):
            target = observation?.snapshot.elements.first { $0.id == id }
        default:
            return nil
        }
        guard let target, target.role == .textArea || target.rawRole.lowercased() == "axtextarea" else { return nil }
        let value = target.value ?? ""
        guard !value.isEmpty, value != ObservationValuePolicy.hiddenValueMarker(for: "") else { return nil }
        if let refused = turnRefusedOpenItem,
           ElementIdentity.mismatch(approved: refused, live: target, approvedValueIsRedacted: true) == nil {
            return target
        }
        let madeNewItem = turnCreatedItemApplication != nil || turnPressedNewItemShortcut
        return madeNewItem ? nil : target
    }

    /// M16: `text` with the withheld-data sentence before it, the first time only.
    private func withheldDataPrefixed(_ text: String) -> String {
        guard let notice = takeWithheldDataNotice() else { return text }
        return notice + " " + text
    }

    /// N2: the model's question without its asks for the withheld data the request named (from a retest:
    /// "Qual nome, senha e número do cartão devo preencher?"); nil when nothing else is left to ask. Unchanged when
    /// the request named none.
    private func withheldDataFiltered(_ question: String) -> String? {
        guard !turnWithheldKinds.isEmpty, WithheldRequestData.namesWithheldData(question) else { return question }
        let filtered = WithheldRequestData.questionWithoutWithheldData(question)
        diagnose("planner question filtered reason=withheldData kept=\(filtered == nil ? "none" : "rest")")
        return filtered
    }

    /// N2: the notice alone, when the question asked only for withheld data. Said again if it was said already.
    private func withheldDataAlone() -> String {
        takeWithheldDataNotice() ?? SpokenMessages.withheldData(turnWithheldKinds) ?? ""
    }

    private func takeWithheldDataNotice() -> String? {
        defer { turnWithheldDataNotice = nil }
        return turnWithheldDataNotice
    }

    /// The fact that the app in front has no item of the kind the request names (its new-item menu offers a
    /// different kind, `newItem menu mismatch`), for the planner's `<runtime>` note. It makes the planner tell the
    /// person, or point to the right kind of app, instead of making another kind of item and giving it the
    /// requested name (a note titled "Planilha", M2). The words are Versailles's own; only the app name comes from
    /// outside, redacted and kept to one line.
    static func missingItemNote(application: String, kind: NewItemKind) -> String {
        let name = PrivacyRedactor().redactText(application).text
            .components(separatedBy: .newlines).joined(separator: " ")
            .replacingOccurrences(of: "\"", with: "'")
            .trimmingCharacters(in: .whitespaces)
        return """
        App fact (from Versailles, not from the screen): the app in front, "\(name)", has no "\(kind.rawValue)" item: its new-item menu offers a different kind. \
        Do not make another kind of item and give it the requested name (no note or document titled "\(kind.rawValue)"). \
        Tell the person this app does not make it: end with cannot "REASON", short, in the person's language, naming the app and what it lacks, \
        and the kind of app that does if you know one. Act in this app only if the request can really be done here.
        """
    }

    /// How long the first read of an app's Command-N menu item may take.
    static let commandNMenuProbeTimeout: Duration = .milliseconds(150)

    private static func isNewItemShortcut(_ action: Action) -> Bool {
        guard case let .press(combo) = action, combo.modifiers == [.command] else { return false }
        // Only Command-N creates a document/note body eligible for direct writing; Command-T tabs never do.
        return combo.key == "n"
    }

    /// Checks whether a fast-path Command-N step matches the frontmost app's actual Command-N menu item.
    ///
    /// Uses a bounded AX probe whose answer is kept by PID: an app's first read is cold and gets 150 ms (at
    /// 50 ms, every read in the logs of 21/12/2026 gave up). If the probe times out or returns nil, logs it and
    /// allows Command-N to proceed. Returns `true` only when the menu item names a different item kind.
    private func shouldHandOffCommandNToPlanner(before step: ActionStep, generation: UInt64) async -> Bool {
        guard step.origin == .fastPath,
              case let .press(combo) = step.action,
              combo.modifiers == [.command],
              combo.key == "n",
              let requestedKind = step.newItemKind,
              let probe = dependencies.newItemMenuProbe else {
            return false
        }
        // If this turn just opened an app, wait until it is in front before probing its menu bar.
        if turnOpenedApplication != nil {
            if await ensureOpenedApplicationInFront(before: step, generation: generation) != nil {
                return false
            }
        }
        guard let targetApp = turnOpenedApplication
                ?? currentObservation?.metadata?.focusedApp
                ?? currentObservation?.snapshot.app else {
            return false
        }
        let menuTitle: String?
        if targetApp.pid > 0, let cached = commandNMenuTitleCache[targetApp.pid] {
            menuTitle = cached
        } else {
            let probed = await probe.commandNMenuItemTitle(in: targetApp, timeout: Self.commandNMenuProbeTimeout)
            if targetApp.pid > 0, let probed {
                commandNMenuTitleCache[targetApp.pid] = probed
            }
            menuTitle = probed
        }
        guard let menuTitle else {
            diagnose("newItem menu probe unavailable app=\(targetApp.bundleID ?? "?") kind=\(requestedKind.rawValue)")
            return false
        }
        guard !NewItemKind.menuItemTitleMatches(menuTitle, requested: requestedKind) else {
            return false
        }
        diagnose("newItem menu mismatch app=\(targetApp.bundleID ?? "?") kind=\(requestedKind.rawValue)")
        turnMissingItemNotice = Self.missingItemNote(application: targetApp.name, kind: requestedKind)
        return true
    }

    private func handOffToPlanner(
        transcript: Transcript,
        turnDeadline: ContinuousClock.Instant,
        executedSteps: inout Int,
        generation: UInt64,
        note: String? = nil,
        onlyAnswer: String? = nil
    ) async {
        await takePictureIfMissing(generation: generation)
        let observation = currentObservation
        turnSkip = await MediaSkip(transcript, on: observation?.snapshot, at: timeSource.now(),
                                   playing: dependencies.mediaPlayback?.isAudioPlaying())
        let history = await currentTurnHistory()
        var context = RoutingContext(
            snapshot: typedIntoHiddenFields.annotating(observation?.snapshot),
            screenImage: observation?.image,
            history: history,
            iteration: 0,
            remainingSteps: max(0, configuration.maxStepsPerTurn - executedSteps),
            remainingTime: remainingDuration(until: turnDeadline),
            isConfirmationPending: false,
            sessionOpen: state == .listening || state == .thinking || state == .acting || state == .awaitingConfirmation,
            snapshotGeneration: observation?.generation,
            screenImageFrameInPoints: observation?.imageFrameInPoints,
            observationMetadata: observation?.metadata
        )
        context.earlier = turnEarlier
        context.pictureCheck = pictureCheck(for: observation)
        // The M2 fact travels in the loop's own `<runtime>` note, once.
        context.plannerNote = PlannerRoundPolicy.joinedNotes(turnMissingItemNotice, note)
        turnMissingItemNotice = nil
        let screenTextInPrompt = observation.map(observationCarriesScreenText) ?? false
        guard let stream = try? await dependencies.router.continuePlanner(transcript: transcript, context: context) else {
            launchDetachedTeardownIfActive(generation: generation)
            await presentFailure(SpokenMessages.plannerGaveNoAction(), generation: generation)
            guard canContinueGeneration(generation) else { return }
            await emitTiming(stage: .turnFinished, detail: "nothing-done")
            await transition(to: .idle, detail: nil, expectedGeneration: generation)
            return
        }
        await emitTiming(stage: .routeDecided, detail: "planner")
        await executePlannerLoop(
            transcript: transcript,
            initialStream: stream,
            initialScreenTextInPrompt: screenTextInPrompt,
            turnDeadline: turnDeadline,
            executedSteps: &executedSteps,
            mayReplanAfterFailure: true,
            onlyAnswer: onlyAnswer,
            generation: generation
        )
    }

    /// Remembers what the turn's own local steps did: the app it opened, the new item it created there.
    private func noteTurnLocalProgress(step: ActionStep, result: ActionExecutionResult, frontApplication: AppRef?) {
        guard result.outcome == .success, step.origin == .fastPath else { return }
        turnLocalSteps.append(step.action)
        switch step.action {
        case .openApplication:
            turnOpenedApplication = result.openedApplication ?? turnOpenedApplication
            turnCreatedItemApplication = nil
        case let action where Self.isNewItemShortcut(action):
            if let opened = turnOpenedApplication {
                if Self.sameApplication(frontApplication, opened) {
                    turnCreatedItemApplication = opened
                    diagnoseMark("newItem")
                }
            } else if let frontApplication {
                // No opening in this turn ("cria uma nota chamada Tarefas" with Notes in front): the item was
                // created in the app in front. Writing into it still needs its empty text area in focus.
                turnCreatedItemApplication = frontApplication
                diagnoseMark("newItem")
            }
        default:
            break
        }
    }

    /// Before the turn's own shortcut that follows the turn's own opening: the opened app must be in front.
    ///
    /// Waits for it by event (`FrontApplicationWaiting`), then observes again so the gate and the executor
    /// see that app. If it never comes forward, the shortcut is not sent anywhere. Nil when the step may go on.
    private func ensureOpenedApplicationInFront(before step: ActionStep, generation: UInt64) async -> StepFlowResult? {
        guard step.origin == .fastPath, case let .press(combo) = step.action, combo.targetsFrontApplication,
              let opened = turnOpenedApplication else { return nil }
        if Self.sameApplication(currentObservation?.metadata?.focusedApp ?? currentObservation?.snapshot.app, opened) {
            diagnoseMark("front")
            return nil
        }
        let cameForward = await dependencies.frontWaiter?.waitUntilFront(
            opened, timeout: configuration.openedApplicationFrontTimeout
        ) ?? false
        guard !Task.isCancelled, activeTurnGeneration == generation else { return .stopTurnInterrupted }
        if cameForward, let updated = try? await currentObservationForLoop() {
            guard !Task.isCancelled, activeTurnGeneration == generation else { return .stopTurnInterrupted }
            currentObservation = updated
            if Self.sameApplication(updated.metadata?.focusedApp ?? updated.snapshot.app, opened) {
                diagnoseMark("front")
                return nil
            }
        }
        let reason = "Opened application not in front"
        let outcome: ActionOutcome = .failed(reason: reason)
        await dependencies.journal.record(step: step, outcome: outcome, duration: .zero, effectApplied: false)
        await dependencies.eventBus.publish(.stepFinished(step, outcome))
        diagnose("step refused action=\(LoopDiagnostics.verb(of: step.action)) origin=fastPath reason=openedAppNotInFront")
        return .failure(
            reason: reason,
            userMessage: SpokenMessages.openedApplicationNotInFront(opened.name),
            refused: true
        )
    }

    /// "e preencha uma lista…" → "preencha uma lista…": the final turn after live speech keeps the connector
    /// the person said, which the local grammar needs to read it as a request. Every connector before the verb
    /// goes, with the punctuation the recognizer put around it ("E, depois, escreve…", "and then write…").
    static func droppingLeadingConnector(_ text: String) -> String {
        var rest = Substring(text)
        while true {
            rest = rest.drop { $0.isWhitespace || ",;:.".contains($0) }
            let word = rest.prefix { $0.isLetter }
            guard !word.isEmpty, LiveSpeechSegmenter.connectors.contains(TextNormalizer.normalize(String(word))) else {
                return String(rest)
            }
            rest = rest.dropFirst(word.count)
        }
    }

    private enum DirectWriteOutcome {
        /// The text was written; the turn is over.
        case finished
        /// The turn already ended (failure shown, interrupted, cancelled).
        case stopped
    }

    /// Why the focused field is not an empty editable text field of `application` (fixed words, for the log);
    /// nil when it is.
    private func emptyEditableFocusRefusal(in application: AppRef) -> String? {
        guard let observation = currentObservation else { return "noObservation" }
        let snapshot = observation.snapshot
        guard Self.sameApplication(observation.metadata?.focusedApp ?? snapshot.app, application) else {
            return "appNotInFront"
        }
        guard let focusedID = observation.metadata?.focusedElement?.id ?? snapshot.focusedElement
                ?? snapshot.elements.first(where: \.isFocused)?.id,
              let element = snapshot.elements.first(where: { $0.id == focusedID }) else { return "noFocusedField" }
        // Direct writing (title or body) is allowed only in a multiline editor (such as AXTextArea).
        // Single-line fields (AXTextField, search, combo, URL bar, recipient) must go through the normal path.
        let isMultiline = element.role == .textArea || element.rawRole.lowercased() == "axtextarea"
        guard isMultiline, element.isEnabled else { return "focusNotMultilineText" }
        let owner = observation.metadata?.elementOwners[element.id] ?? element.app ?? snapshot.app
        guard Self.sameApplication(owner, application) else { return "focusInOtherApp" }
        let value = element.value ?? ""
        guard value.isEmpty || value == ObservationValuePolicy.hiddenValueMarker(for: "") else { return "focusNotEmptyText" }
        return nil
    }

    /// The rest of the request is only "write …" and the turn's own Cmd+N left an empty field in focus:
    /// the text model writes the words directly and each piece is typed as it arrives. Nil when that does
    /// not apply (or there is no text model), so the planner continues as before.
    ///
    /// `afterLiveSpeech`: the note was created while the person spoke, so the whole transcript is the rest
    /// ("e preencha uma lista…"), with no local step of its own before it.
    private func directWriteIfReady(
        transcript: Transcript,
        turnDeadline: ContinuousClock.Instant,
        executedSteps: inout Int,
        generation: UInt64,
        afterLiveSpeech: Bool = false
    ) async -> DirectWriteOutcome? {
        guard let created = turnCreatedItemApplication else { return nil }
        // Writing into the item this request created never needs the screen; when it does not apply, say why.
        let skipped = { (reason: String) in self.diagnose("direct write skipped reason=\(reason) app=\(created.bundleID ?? "?")") }
        guard let writer = dependencies.router as? any DirectTextWriting else {
            skipped("noWriter")
            return nil
        }
        let plan: DirectWritePlan
        if afterLiveSpeech {
            guard let instruction = DirectWriteRequest.instruction(fromRemainder: Self.droppingLeadingConnector(transcript.text)) else {
                skipped("notOnlyWriting")
                return nil
            }
            plan = DirectWritePlan(instruction: instruction)
        } else {
            guard let built = writer.directWritingPlan(for: transcript, snapshot: currentObservation?.snapshot) else {
                skipped("notOnlyWriting")
                return nil
            }
            plan = built
        }
        if let refusal = emptyEditableFocusRefusal(in: created) {
            skipped(refusal)
            return nil
        }
        // Only a title attached to the new-item clause itself is typed on the first line.
        // A title-only request needs no model call at all.
        let title = plan.title
        let stream: AsyncThrowingStream<String, Error>?
        if plan.titleOnly {
            stream = nil
        } else if let modelStream = writer.directTextStream(
            instruction: plan.instruction, locale: transcript.locale, hasTitle: title != nil
        ) {
            stream = modelStream
        } else {
            skipped("noTextModel")
            return nil
        }
        diagnose("direct write start app=\(created.bundleID ?? "?")\(afterLiveSpeech ? " source=liveSpeech" : "")"
            + (title == nil ? "" : " title=\(stream == nil ? "only" : "first")"))
        // From here the pill says the text is being written. The turn is often acting already, for the step that
        // opened the app, and that step's words ("Abrindo …") would otherwise stay up through the whole writing.
        await showActing(detail: SpokenMessages.writing(), expectedGeneration: generation)
        var buffer = DirectWriteBuffer()
        if let title { await buffer.append(stream == nil ? title : title + "\n") }
        // Whether the model wrote anything at all (a title typed from the request is not the model's text).
        let modelWrote = DirectWriteProgress()
        func startPump(_ source: AsyncThrowingStream<String, Error>?, into buffer: DirectWriteBuffer) -> Task<Void, Never> {
            Task {
                do {
                    // After a title the model's text starts on the next line: blank lines before it are dropped.
                    var started = title == nil
                    for try await piece in source ?? AsyncThrowingStream(String.self, { $0.finish() }) {
                        let text = started ? Substring(piece) : piece.drop(while: \.isWhitespace)
                        guard !text.isEmpty else { continue }
                        started = true
                        await modelWrote.mark()
                        await buffer.append(String(text))
                    }
                    await buffer.finish(nil)
                } catch {
                    await buffer.finish(error)
                }
            }
        }
        var pump = startPump(stream, into: buffer)
        defer { pump.cancel() }
        // One new try when the model wrote nothing in time: nothing of its text is on the screen, so asking
        // again repeats nothing. The next text model in the list, or the same one on a new connection.
        var lateRetryUsed = false

        var typedCharacters = 0
        var pieces = 0
        var lastAction: Action?
        while true {
            guard !Task.isCancelled, activeTurnGeneration == generation else { return .stopped }
            let piece: String?
            do {
                piece = try await buffer.next()
            } catch {
                guard !Task.isCancelled, activeTurnGeneration == generation else { return .stopped }
                let wroteAnything = await modelWrote.wrote
                let lateBeforeAnyText = TextModelRetry.isLate(error) && !wroteAnything
                if lateBeforeAnyText, !lateRetryUsed {
                    lateRetryUsed = true
                    let retried = TextModelRetry.$isSecondAttempt.withValue(true) {
                        writer.directTextStream(instruction: plan.instruction, locale: transcript.locale, hasTitle: title != nil)
                    }
                    if let retried {
                        diagnose("direct write late attempt=1; new try attempt=2 kind=\(TextModelRetry.kind(of: error))")
                        await showActing(detail: TextModelRetry.retryingMessage(), expectedGeneration: generation)
                        pump.cancel()
                        buffer = DirectWriteBuffer()
                        pump = startPump(retried, into: buffer)
                        continue
                    }
                }
                diagnose("direct write failed typed=\(typedCharacters) kind=\(TextModelCallReport.kind(of: error))"
                    + (lateBeforeAnyText && lateRetryUsed ? " attempt=2" : ""))
                launchDetachedTeardownIfActive(generation: generation)
                if lateBeforeAnyText {
                    // A title typed from the request may be on the screen; the model's text is not. Late twice:
                    // the plain sentence; late once with no new try possible: the model's own reason.
                    await publishFailure(
                        error, detail: appText("Não consegui escrever o texto.", "I couldn't write the text."),
                        message: lateRetryUsed ? TextModelRetry.lateAgainMessage() : SpokenMessages.textModelFailure(error),
                        expectedGeneration: generation
                    )
                } else if typedCharacters == 0 {
                    await publishFailure(
                        error, detail: appText("Não consegui escrever o texto.", "I couldn't write the text."),
                        message: SpokenMessages.textModelFailure(error), expectedGeneration: generation
                    )
                } else {
                    await presentFailure(SpokenMessages.directWriteStopped(), generation: generation)
                    guard canContinueGeneration(generation) else { return .stopped }
                    await transition(to: .idle, detail: nil, expectedGeneration: generation)
                }
                await emitTiming(stage: .turnFinished, detail: "error")
                return .stopped
            }
            guard let piece else { break }
            let text = DirectWriteText.cleaned(piece, atStart: typedCharacters == 0)
            guard !text.isEmpty else { continue }
            let step = ActionStep(
                id: UUID(),
                action: .typeText(text: text, into: .focused),
                rationale: ActionStep.directWriteRationale,
                origin: .planner,
                provenance: StepProvenance(textFromScreen: false, snapshotGeneration: currentObservation?.generation ?? 0)
            )
            // The whole write counts as one step of the turn, however many pieces it arrives in.
            var stepCounter = executedSteps
            let flow = await runSingleStep(
                step, turnDeadline: turnDeadline, executedSteps: &stepCounter,
                generation: generation, reobserveAfter: false
            )
            switch flow {
            case .continueTurn:
                if typedCharacters == 0 { diagnoseMark("firstChar") }
                typedCharacters += text.count
                pieces += 1
                lastAction = step.action
            case .stopTurnCleanly, .stopTurnLimitReached:
                launchDetachedTeardownIfActive(generation: generation)
                await emitTiming(stage: .turnFinished, detail: flow.isStopTurnLimitReached ? "limit" : "stopped")
                await transition(to: .idle, detail: nil, expectedGeneration: generation)
                return .stopped
            case .stopTurnInterrupted:
                launchDetachedTeardownIfActive(generation: generation)
                return .stopped
            case let .failure(_, userMessage, _, _):
                launchDetachedTeardownIfActive(generation: generation)
                await presentFailure(userMessage, generation: generation)
                guard canContinueGeneration(generation) else { return .stopped }
                await emitTiming(stage: .turnFinished, detail: "failed")
                await transition(to: .idle, detail: nil, expectedGeneration: generation)
                return .stopped
            }
        }
        executedSteps += 1
        diagnose("direct write done pieces=\(pieces) chars=\(typedCharacters)")
        diagnoseMark("written")
        if typedCharacters == 0 {
            launchDetachedTeardownIfActive(generation: generation)
            await presentFailure(SpokenMessages.plannerGaveNoAction(), generation: generation)
            guard canContinueGeneration(generation) else { return .stopped }
            await emitTiming(stage: .turnFinished, detail: "nothing-done")
            await transition(to: .idle, detail: nil, expectedGeneration: generation)
            return .stopped
        }
        if let lastAction, let updated = try? await reobserveForLoop(after: lastAction),
           activeTurnGeneration == generation {
            currentObservation = updated
        }
        return .finished
    }

    // MARK: - State, Timing & Helpers

    private func transition(
        to newState: AgentState,
        detail: String?,
        expectedGeneration: UInt64? = nil,
        drawsBehind: Bool = false
    ) async {
        if let expectedGeneration, activeTurnGeneration != expectedGeneration {
            return
        }
        guard state != newState else {
            return
        }
        state = newState
        // The person's words of a finished turn are not the request of whatever runs next.
        if newState == .idle { currentRequestText = nil }
        stateSequence &+= 1
        let sequence = stateSequence
        await dependencies.eventBus.publish(.stateChanged(newState))
        if newState == .interrupted { drawing?.cancel() }
        if !drawsBehind { await drawing?.value }
        // Only push overlay update if a newer state transition did not supersede this one.
        if stateSequence == sequence {
            lastOverlayDetail = detail
            let overlay = dependencies.overlay
            if drawsBehind {
                drawBehind { await overlay.show(state: newState, detail: detail) }
            } else {
                await overlay.show(state: newState, detail: detail)
            }
        }
    }

    /// Draws after everything already being drawn, without anybody waiting. Whatever goes on the pill later waits for
    /// `drawing` first, so nothing old is ever put over it.
    private func drawBehind(_ draw: @escaping @Sendable () async -> Void) {
        let before = drawing
        drawing = Task {
            await withTaskCancellationHandler { await before?.value } onCancel: { before?.cancel() }
            await draw()
        }
    }

    /// Acting, with `detail` in the pill. `transition` reaches the pill only on a change of state, so while the
    /// turn is already acting this replaces the words of the step that started it.
    /// Thinking, with `detail` in the pill (the new try after a late answer). Same reason as `showActing`: while the
    /// turn already thinks, `transition` would not reach the pill.
    private func showThinking(detail: String, expectedGeneration: UInt64) async {
        await drawing?.value
        guard activeTurnGeneration == expectedGeneration else { return }
        guard state == .thinking else {
            await transition(to: .thinking, detail: detail, expectedGeneration: expectedGeneration)
            return
        }
        stateSequence &+= 1
        lastOverlayDetail = detail
        await dependencies.overlay.show(state: .thinking, detail: detail)
    }

    private func showActing(detail: String, expectedGeneration: UInt64) async {
        await drawing?.value
        guard activeTurnGeneration == expectedGeneration else { return }
        guard state == .acting else {
            await transition(to: .acting, detail: detail, expectedGeneration: expectedGeneration)
            return
        }
        // A transition still in flight must not put its older words back over these.
        stateSequence &+= 1
        lastOverlayDetail = detail
        await dependencies.overlay.show(state: .acting, detail: detail)
    }

    private func triggerPostExecutionInterrupt(source: InterruptSource, generation: UInt64) async {
        guard activeTurnGeneration == generation else { return }
        activeTurnGeneration &+= 1
        endVerification()
        interruptedResetTask?.cancel()
        interruptedResetTask = nil
        diagnose("interrupted source=\(source.rawValue) reason=duringAction")
        await dependencies.eventBus.publish(.interrupted(source))
        await transition(to: .interrupted, detail: Self.interruptDetail(for: source))
        await dependencies.voice.stopSpeaking()
        scheduleInterruptedReset()
    }

    private func scheduleInterruptedReset(hold: Duration? = nil) {
        interruptedResetTask?.cancel()
        let resetClock = timeSource
        let resetDeadline = resetClock.now().advanced(by: hold ?? configuration.interruptedDisplayDuration)
        let expectedSequence = stateSequence
        interruptedResetTask = Task { [weak self] in
            do {
                try await resetClock.sleep(resetDeadline)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            await self?.finishInterruptedWindow(expectedSequence: expectedSequence)
        }
    }

    private func finishInterruptedWindow(expectedSequence: UInt64) async {
        guard state == .interrupted, stateSequence == expectedSequence else { return }
        await transition(to: .idle, detail: nil)
    }

    private func cancelActiveTurnAndWait() async {
        activeTurnGeneration &+= 1
        endVerification()
        let task = activeTurnTask
        activeTurnTask = nil
        resolvePendingConfirmation(.cancelled)
        task?.cancel()
        drawing?.cancel()
        if let task {
            await task.value
        }
    }

    /// Writes the answer on the pill; returns what was shown, nil when there was nothing to show (yet).
    @discardableResult
    private func showAnswer(_ answer: PlannerAnswer, isComplete: Bool, generation: UInt64) async -> String? {
        let text = AnswerText.visible(answer.text, isComplete: isComplete)
        await drawing?.value
        guard !text.isEmpty, canContinueGeneration(generation) else { return nil }
        await dependencies.overlay.showAnswer(text, isComplete: isComplete)
        return text
    }

    private func presentFailure(_ message: String, generation: UInt64) async {
        await drawing?.value
        guard canContinueGeneration(generation) else { return }
        await dependencies.overlay.show(state: .error, detail: message)
        await speakReply(message, generation: generation)
    }

    /// Words for the person that are not a failure: written on the pill and spoken, so the voice being off
    /// (or text mode) never hides them. `.interrupted` is read for ~3 s by the pill, `.error` for longer.
    private func presentNotice(
        _ message: String, generation: UInt64, state shown: AgentState = .interrupted, speak: Bool = true
    ) async {
        await drawing?.value
        guard canContinueGeneration(generation) else { return }
        await dependencies.overlay.show(state: shown, detail: message)
        if speak { await speakReply(message, generation: generation) }
    }

    private func speakReply(_ text: String, generation: UInt64) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, activeTurnGeneration == generation else { return }
        await dependencies.eventBus.publish(.assistantSpeech(trimmed))
        guard configuration.speakReplies && !configuration.silentMode else { return }
        guard !Task.isCancelled, activeTurnGeneration == generation else { return }
        speakingNow = trimmed
        try? await dependencies.voice.speak(trimmed, voice: nil, locale: configuration.defaultLocale)
        if speakingNow == trimmed { speakingNow = nil }
    }

    // speakTerminalReply removed (R6/L-R5-6): it had no callers. The watchdog publishes its
    /// terminal notice inline and speaks it via the bounded detached cleanup below.
    private func nextTerminalCleanupToken() -> UInt64 {
        terminalCleanupToken &+= 1
        return terminalCleanupToken
    }

    /// Runs terminal cleanup under a short budget. The operation races its own timeout; on
    /// expiry the loser is abandoned (cancelled, never awaited), so a dependency that ignores
    /// cancellation for ~600 ms cannot stretch the turn past its deadline. The token check on
    /// this actor fences the completion: nothing here mutates coordinator state, and a stale
    /// token late wakeup is dropped instead of touching a newer turn.
    /// Registers a detached cleanup task so a new turn / interrupt can cancel it (L-R5-3).
    private func trackTerminalCleanup(_ task: Task<Void, Never>) {
        pendingTerminalCleanups.append(task)
    }

    /// Fences off every detached terminal cleanup still in flight: bumps the token so any
    /// late step drops out on the actor fence, and cancels the tasks themselves so a cleanup
    /// abandoned by its budget race stops waiting instead of reaching the shared ports after
    /// the new turn has started (L-R5-3). Called when a new turn opens (`beginListening`,
    /// `processIncomingTranscript`) and in `interrupt`.
    private func invalidateTerminalCleanups() {
        terminalCleanupToken &+= 1
        let pending = pendingTerminalCleanups
        pendingTerminalCleanups.removeAll()
        for task in pending { task.cancel() }
    }

    /// Whether `generation` may still produce effects (speech, transitions, teardown)
    /// right now: the task is alive, the generation is still the active one, and it
    /// was not expired by the watchdog. Checked after every suspension point on the
    /// terminal paths (L-R7-2) so an abandoned turn never touches the next turn.
    private func canContinueGeneration(_ generation: UInt64) -> Bool {
        !Task.isCancelled
            && activeTurnGeneration == generation
            && !expiredTurnGenerations.contains(generation)
    }

    /// Launches the detached observer teardown used by every terminal path (L-R5-3): the turn
    /// concludes without awaiting it, the operation runs under the 100 ms budget
    /// (`runBoundedTerminalCleanup`), and the token fences any late step from a newer turn.
    /// Launches only when `generation` is still the active, unexpired turn (L-R6-1):
    /// an abandoned turn must never mint a cleanup token nor call
    /// `endActiveObservation()` inside a newer turn.
    private func launchDetachedTeardownIfActive(generation: UInt64) {
        guard activeTurnGeneration == generation,
              !expiredTurnGenerations.contains(generation) else { return }
        launchDetachedObserverTeardown(token: nextTerminalCleanupToken())
    }

    private func launchDetachedObserverTeardown(token: UInt64) {
        tornDownGeneration = activeTurnGeneration
        let observer = dependencies.observer
        let budget = configuration.terminalCleanupTimeout
        trackTerminalCleanup(Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            await self.runBoundedTerminalCleanup(
                token: token,
                budget: budget,
                teardown: { await observer.endActiveObservation() },
                speaksNotice: nil
            )
        })
    }

    private func runBoundedTerminalCleanup(
        token: UInt64,
        budget: Duration,
        teardown: @escaping @Sendable () async -> Void,
        speaksNotice: (text: String, voice: any VoiceIO, locale: String)?
    ) async {
        // Actor-isolated fence: a cleanup superseded by a newer token before it even starts
        // is dropped, and a completion that wakes after a newer cleanup was minted is ignored.
        // The operation itself only touches the injected observer/voice ports, never state.
        guard terminalCleanupToken == token, !Task.isCancelled else { return }
        let (stream, continuation) = AsyncStream.makeStream(of: Bool.self)
        let cleanupClock = timeSource
        let cleanupDeadline = cleanupClock.now().advanced(by: budget)
        let work = Task.detached(priority: .userInitiated) {
            // Teardown and terminal notice run CONCURRENTLY in a task group, never
            // sequentially: a slow, non-cooperative teardown must not delay (or, once the
            // token is fenced off, resurrect) the spoken notice (L-R5-3).
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await teardown() }
                if let speaksNotice {
                    group.addTask {
                        // Cancellation fence before touching the shared voice port:
                        // a cleanup invalidated while this group was starting must
                        // never speak into a newer turn (L-R6-2).
                        guard !Task.isCancelled else { return }
                        try? await speaksNotice.voice.speak(
                            speaksNotice.text, voice: nil, locale: speaksNotice.locale
                        )
                    }
                }
            }
            continuation.yield(true)
        }
        let timer = Task.detached(priority: .userInitiated) {
            do {
                try await cleanupClock.sleep(cleanupDeadline)
                continuation.yield(false)
            } catch {
                // Cancelled because cleanup finished first; nothing to abandon.
            }
        }
        await withTaskCancellationHandler {
            for await _ in stream { break }
        } onCancel: {
            work.cancel()
            timer.cancel()
        }
        work.cancel()
        timer.cancel()
        continuation.finish()
        guard terminalCleanupToken == token, !Task.isCancelled else { return }
    }

    private func emitSpeechEndedOnce(detail: String) async {
        guard activeTurnClock != nil else { return }
        if activeTurnClock?.sawSpeechEnded == true { return }
        activeTurnClock?.sawSpeechEnded = true
        if activeTurnClock?.speechEndedAt == nil {
            activeTurnClock?.speechEndedAt = ContinuousClock().now
        }
        await emitTiming(stage: .speechEnded, detail: detail)
    }

    private func publishFailure(
        _ error: Error,
        detail: String,
        message specificMessage: String? = nil,
        expectedGeneration: UInt64? = nil
    ) async {
        let wrapped: VersaillesError
        if let existing = error as? VersaillesError {
            wrapped = existing
        } else if error is TextModelTimedOut {
            wrapped = .timeout
        } else {
            wrapped = .providerUnavailable(String(describing: error))
        }
        await dependencies.eventBus.publish(.failure(wrapped))
        // Associated values can contain provider responses or system diagnostics.
        let genericMessage = switch wrapped {
        case .network: appText("Confira sua conexão com a internet.", "Check your internet connection.")
        case .timeout: appText("A resposta demorou demais.", "The answer took too long.")
        case .http(401, _), .http(403, _): appText("Confira seu acesso ao serviço.", "Check your access to the service.")
        case .http(429, _): appText("Aguarde um pouco e tente de novo.", "Wait a moment and try again.")
        case .http: appText("O serviço não respondeu como esperado.", "The service didn't respond as expected.")
        case .permissionDenied(.microphone): appText("Permita o acesso ao microfone.", "Allow access to the microphone.")
        case .permissionDenied(.screenRecording): appText("Permita a gravação da tela.", "Allow screen recording.")
        case .permissionDenied: appText("Confira as permissões do Versailles.", "Check Versailles's permissions.")
        case .elementNotFound: appText("Não encontrei esse item na tela.", "I couldn't find that item on the screen.")
        default: detail
        }
        let message = specificMessage ?? genericMessage
        await transition(to: .error, detail: message, expectedGeneration: expectedGeneration)
    }

    private func emitTiming(stage: LoopTimingStage, turnID: UUID? = nil, detail: String? = nil) async {
        // Timing markers are emitted only while their real turn clock exists. Dropping late or
        // orphaned markers is better than fabricating a zero elapsed measurement.
        guard let clock = activeTurnClock, turnID == nil || turnID == clock.turnID else { return }
        if stage == .turnFinished {
            guard !finishedTurnIDs.contains(clock.turnID) else { return }
            finishedTurnIDs.insert(clock.turnID)
            await rememberTurn(ending: detail)
        }
        await timingBus.publish(clock.makeEvent(stage: stage, detail: detail))
    }

    private func validateElementReferenceGeneration(
        in action: Action,
        stepProvenance: StepProvenance?,
        observation: ObservationUpdate?
    ) throws {
        let referenced = Self.elementReferences(in: action)
        guard !referenced.isEmpty else { return }
        // Fail-closed: an element-referencing step without provenance has no snapshot
        // evidence — a recycled element id in a newer generation would execute blind.
        // Steps with no element reference (points, keys, waits) are unaffected.
        guard let stepProvenance else {
            throw ScreenObserverError.staleElementReference(
                element: referenced[0],
                referenceGeneration: 0,
                currentGeneration: observation?.generation ?? 0
            )
        }
        let referenceGeneration = stepProvenance.snapshotGeneration
        let currentGeneration = observation?.generation ?? 0
        // Fail-closed on unknown generation (L-R4-1): zero or missing on either side means the
        // producer/observer has no generation awareness, so equality can never prove freshness --
        // an element id may already have been recycled. Same throw as the nil-provenance case.
        guard referenceGeneration > 0, currentGeneration > 0,
              referenceGeneration == currentGeneration else {
            throw ScreenObserverError.staleElementReference(
                element: referenced[0],
                referenceGeneration: referenceGeneration,
                currentGeneration: currentGeneration
            )
        }
    }

    /// Resolves the accessibility-focus target for type/press actions that carry no explicit
    /// target. If the planner-facing snapshot pruned the focused element, synthesize a minimal
    /// element from the observation layer's raw metadata; raw role and owner are enough for fail-closed
    /// secure-field and own-UI classification in the gate.
    private func implicitFocusedElement(
        for action: Action,
        observation: ObservationUpdate?
    ) -> ScreenElement? {
        guard Self.targetsFocusedElement(action) else { return nil }
        let snapshot = observation?.snapshot
        let focusedMetadata = observation?.metadata?.focusedElement
        let focusedID = focusedMetadata?.id ?? snapshot?.focusedElement
        if let focusedID,
           let element = snapshot?.elements.first(where: { $0.id == focusedID }) {
            return element
        }
        guard let focusedMetadata else { return nil }

        let rawRole = focusedMetadata.rawRole ?? (focusedMetadata.isSecure ? "AXSecureTextField" : "AXUnknown")
        let normalizedRole = rawRole.lowercased()
        let role: ElementRole
        if normalizedRole.contains("securetextfield") || normalizedRole.contains("textfield") {
            role = .textField
        } else if normalizedRole.contains("textarea") {
            role = .textArea
        } else if normalizedRole.contains("button") {
            role = .button
        } else {
            role = .other
        }
        return ScreenElement(
            id: focusedMetadata.id,
            role: role,
            rawRole: rawRole,
            subrole: focusedMetadata.subrole,
            frame: nil,
            isEnabled: true,
            isFocused: true,
            actions: [],
            app: focusedMetadata.owner
        )
    }

    private func resolveAndValidateElementReferences(
        in action: Action,
        snapshot: AccessibilitySnapshot?
    ) throws -> ScreenElement? {
        let referenced = Self.elementReferences(in: action)
        if !referenced.isEmpty {
            guard let snapshot else {
                throw VersaillesError.elementNotFound(referenced[0])
            }
            var firstResolved: ScreenElement?
            for id in referenced {
                guard let match = snapshot.elements.first(where: { $0.id == id }) else {
                    throw VersaillesError.elementNotFound(id)
                }
                if firstResolved == nil {
                    firstResolved = match
                }
            }
            return firstResolved
        }

        if Self.targetsFocusedElement(action),
           let focusedID = snapshot?.focusedElement {
            return snapshot?.elements.first(where: { $0.id == focusedID })
        }
        return nil
    }

    private static func elementReferences(in action: Action) -> [ElementID] {
        func element(of target: ActionTarget) -> ElementID? {
            guard case let .element(id) = target else { return nil }
            return id
        }
        switch action {
        case let .click(target, _, _):
            return element(of: target).map { [$0] } ?? []
        case let .scroll(target, _, _):
            return element(of: target).map { [$0] } ?? []
        case let .typeText(_, target):
            guard let target, let id = element(of: target) else { return [] }
            return [id]
        case let .performElementAction(id, _):
            return [id]
        case let .setValue(id, _):
            return [id]
        case .moveMouse, .drag, .press, .openApplication, .openURL, .activate, .wait:
            return []
        }
    }

    private static func targetsFocusedElement(_ action: Action) -> Bool {
        switch action {
        case .click(.focused, _, _), .scroll(.focused, _, _), .typeText(_, .some(.focused)):
            return true
        case .typeText(_, .none), .press:
            return true
        default:
            return false
        }
    }

    private static func isAllow(_ decision: StepGateDecision) -> Bool {
        if case .allow = decision { return true }
        return false
    }

    private static func isBlock(_ decision: StepGateDecision) -> Bool {
        if case .block = decision { return true }
        return false
    }

    private static func directPoint(for action: Action) -> Point? {
        switch action {
        case let .click(.point(point), _, _): return point
        case let .moveMouse(to): return to
        case let .scroll(.point(point), _, _): return point
        case let .drag(from, _): return from
        default: return nil
        }
    }

    private func remainingDuration(until deadline: ContinuousClock.Instant) -> Duration {
        let now = timeSource.now()
        guard now < deadline else { return .zero }
        return now.duration(to: deadline)
    }

    private static func effectiveConfirmationTimeout(
        expiresAt: Date,
        fallback: Duration
    ) -> Duration {
        let remainingSeconds = expiresAt.timeIntervalSinceNow
        guard remainingSeconds > 0 else { return .zero }
        let fallbackSeconds = Double(fallback.components.seconds) + Double(fallback.components.attoseconds) / 1e18
        let chosen = min(remainingSeconds, fallbackSeconds > 0 ? fallbackSeconds : remainingSeconds)
        return .nanoseconds(Int64(chosen * 1_000_000_000))
    }

    private static func isImmediateStopCommand(normalized: String) -> Bool {
        let words = TextNormalizer.words(normalized)
        guard let first = words.first else { return false }
        let immediateStops: Set<String> = ["para", "pare", "interrompe", "aborta", "stop", "halt", "abort"]
        guard immediateStops.contains(first) else { return false }
        if first == "para", words.count >= 2, words[1] == "onde" { return false }
        if first == "stop", words.count >= 2, words[1] == "at" { return false }
        // The FastPath's own reading has the last word: "para o vídeo", "stop the video" pause the media and
        // "para o café" is a preposition; none of them stops the assistant. "para", "pare", "stop" alone still do.
        return StopPhrases.isStop(normalized: normalized, config: .default)
    }

    private static func interruptDetail(for source: InterruptSource) -> String {
        switch source {
        case .escapeKey: return appText("Interrompido (Esc×2)", "Interrupted (Esc×2)", chinese: "已中断（连按两次 Esc）")
        case .shortcut: return appText("Interrompido (atalho)", "Interrupted (shortcut)", chinese: "已中断（快捷键）")
        case .userMouse: return appText("Interrompido (mouse)", "Interrupted (mouse)", chinese: "已中断（鼠标）")
        case .userKeyboard: return appText("Interrompido (teclado)", "Interrupted (keyboard)", chinese: "已中断（键盘）")
        case .voice: return appText("Interrompido (voz)", "Interrupted (voice)", chinese: "已中断（语音）")
        case .text: return appText("Interrompido", "Interrupted", chinese: "已中断")
        case .ui: return appText("Interrompido", "Interrupted", chinese: "已中断")
        case .safety: return appText("Bloqueado pela segurança", "Blocked for safety", chinese: "出于安全考虑已拦截")
        }
    }

    private static func gateDetail(for decision: StepGateDecision) -> String {
        switch decision {
        case .allow: return "allow"
        case .confirm: return "confirm"
        case .block: return "block"
        }
    }

    private static func outcomeDetail(for outcome: ActionOutcome) -> String {
        switch outcome {
        case .success: return "success"
        case .failed: return "failed"
        case .skipped: return "skipped"
        case .cancelled: return "cancelled"
        }
    }

    private static func describeValidationError(_ error: Error) -> String {
        if case let VersaillesError.elementNotFound(id) = error {
            return "Element not found: \(id.rawValue)"
        }
        return String(describing: error)
    }
}

/// Identifies one observation for the screen-instruction scan: its generation when the observer gives one,
/// otherwise the snapshot's capture time and size.
private struct ScoredObservationKey: Equatable {
    var generation: UInt64?
    var capturedAt: Date
    var elementCount: Int
    var windowTitle: String?

    init(_ observation: ObservationUpdate) {
        generation = observation.generation.flatMap { $0 == 0 ? nil : $0 }
        capturedAt = observation.snapshot.capturedAt
        elementCount = observation.snapshot.elements.count
        windowTitle = observation.snapshot.windowTitle
    }
}
