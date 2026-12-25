import AppKit
import Observation
import VersaillesCore
import VersaillesMac
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime

@MainActor
final class AppComposition {
    enum Trigger {
        case listen
        case text(String)
        case calculator(String)
    }

    /// Observation points for the one-shot agent test mode. They never approve a confirmation.
    struct AgentTestHooks {
        /// Replaces the configured decision and planner providers (scripted provider), when set.
        var registry: ProviderRegistry?
        var event: @MainActor (AgentEvent) async -> Void
        var timing: @MainActor (LoopTimingEvent) async -> Void
        /// Brings back to the front the app that was there when the test started (the request runs there).
        var restoreFront: (@MainActor () async -> Void)? = nil
        /// Recorded-audio run: watches what the pill hears.
        var voice: (@MainActor (any InvocationVoiceControlling) -> any InvocationVoiceControlling)? = nil
        /// Recorded-audio run: which of the two recognizers of a request stood.
        var heardTwice: (@MainActor (BackedSpeechToText.Outcome) -> Void)? = nil
        /// Recorded-audio run: what the pill showed as a failure.
        var failure: (@MainActor (String) -> Void)? = nil
        /// Recorded-audio run called by name: the room that the listening for the name hears.
        var room: AgentTestRoom? = nil
        /// The same: what the listening for the name handed over, whether the pill opened for it, and what it left out.
        var called: (@MainActor (WakeActivation, Bool) -> Void)? = nil
        var refused: (@Sendable (_ text: String, _ reason: String) -> Void)? = nil
    }

    /// The device, or the recording of an agent test run: then no device is ever made or opened.
    private let microphone: any AudioInput
    private let recordedMicrophone: Bool
    /// Set only while the agent test mode runs a recording through the shortcut and the pill.
    private var voiceTest: AgentTestHooks?
    private var voiceTestObservers: [Task<Void, Never>] = []
    private let permissions = MacPermissionsProvider()
    private let stateChanged: @MainActor (AgentState) -> Void
    private let activated: @MainActor () -> Void
    private let secretStore: any SecretStore
    private let httpTransport: any HTTPTransport
    private let usesTestKeys: Bool
    private(set) var lastProviderConfigSource: AgentTestProviderConfigSource?
    private(set) var running = false
    private var stopping = false
    private var calculatorResult = CalculatorDemoResult.actionDidNotRun
    private var session: SessionCoordinator?
    private var interruption: Task<Void, Never>?
    private var invocation: InvocationPanelController?
    /// Foreground MiniCPM-o 5.5 session, when that mode is on.
    private var minicpmSession: MiniCPMRealtimeSession?
    private var minicpmLive = false
    /// Agent test mode drives the panel itself and holds this while it runs.
    private var invocationPreparing = false
    /// Shortcut invocations: one preparation at a time, never stuck (see `InvocationGate`).
    private let invocationGate = InvocationGate()
    /// Follows the open invocation's session. Never awaited by the preparation: a session that never
    /// leaves `idle` (the panel closed before any turn) publishes nothing, and awaiting it held the
    /// shortcut forever.
    private var invocationWatcher: Task<Void, Never>?
    /// The session `finishInvocation` is stopping now. The panel's close and the watcher (which sees that stop's own
    /// `idle`) both finish an invocation: a second stop beside the first sent the pill a second `hide`, which dropped
    /// the refusal it was holding, or drew "Pronto" over it (field test 7.1, 21/12/2026).
    private var stoppingSession: SessionCoordinator?
    /// The recognizer's preparation started by the last press. Cancelled when that press does not become speech, so
    /// the load it started is given back at once (`voiceNotNeeded`).
    private var voicePrewarm: Task<Void, Never>?
    /// Opens the microphone at the press, before the pill and the recognizer are ready.
    private var microphoneAhead: Task<Void, Never>?
    private var microphonePreparation: Task<Void, Never>?
    private var failureDismissal: Task<Void, Never>?
    /// "Acionar pela voz". Made only in the normal app (`startWake`): the demo and test modes never listen.
    private var wake: WakeController?
    private let wakePresence = SessionPresence()
    /// The conversation ends with the person gone, however the requests were made.
    private lazy var conversationEnd = ConversationEnd(of: assembly.recentRequest.conversation)
    /// The open invocation was called by voice, and whether a request came of it.
    private var calledByVoice = false
    private var requestMade = false
    /// The last opening was the setup's spoken test (`SpokenTest`).
    private var practice = false
    /// Something else has the pill (the menu's demonstration): a call by voice does not open then.
    var acceptsVoiceCalls: () -> Bool = { true }
    /// Whether the pill still has to say that calling by voice does not work.
    private var notListening = NotListeningNotice()
    /// Until when the open window listens; nil when there is none.
    private var windowEnds: ContinuousClock.Instant?
    private lazy var openMicrophone = OpenMicrophoneIndicator(status: model.wake, name: { WakeSettings.load().phrases.first }, end: { [weak self] in
        self?.assembly.recentRequest.forget()
        self?.wake?.endWindow()
    })
    private let installedApplications = InstalledAppsCatalog()
    private lazy var applicationsMonitor = InstalledApplicationsMonitor(
        catalog: installedApplications, source: SpotlightInstalledApplicationSource())
    private(set) lazy var invocationModel = InvocationPanelModel(installedApplications: installedApplications)
    private(set) lazy var invocationWindow = InvocationPanelWindow(model: invocationModel)
    /// The pill from the name on, before the call is certain.
    private lazy var earlyCall = EarlyCallPill(
        model: invocationModel, window: invocationWindow, overlay: overlay, openMicrophone: openMicrophone,
        mayOpen: { [weak self] in
            guard let self else { return false }
            return mayOpenForVoice && invocation == nil && answering == nil
        }, left: { [weak self] in self?.settled() })
    /// Hold to talk, tap to type: the press, the release and a cancel of the shortcut (see `ShortcutHold`).
    private(set) lazy var shortcut: GlobalShortcut = {
        let shortcut = GlobalShortcut(action: activated)
        shortcut.phaseHandler = { [weak self] in self?.shortcutPhase($0) }
        return shortcut
    }()
    private var hold: ShortcutHold {
        get { opening.hold }
        set { opening.hold = newValue }
    }
    /// What opens after the pill that is closing.
    private lazy var opening = NextOpening(invocation: { [weak self] in self?.invocation }, session: { [weak self] in self?.session })
    /// The music goes down, when `ListeningVolume` says it should, while the person holds the shortcut to talk or says
    /// the request after the name.
    private let listeningVolume = ListeningVolume()
    /// The shortcut held over a question, from the press until its microphone is closed.
    private var answering: HeldAnswer?
    private var answersBegun = 0
    private(set) lazy var overlay = NotchOverlay(audioLevels: microphone.level,
        onStop: { [weak self] in self?.stopRequested() }, onRetry: { [weak self] in self?.retryRequested() })
    var stopRequested: () -> Void = {}
    var retryRequested: () -> Void = {}

    private let accessibilityReader = AXAccessibilityReader()
    private lazy var assembly = SessionAssembly(
        screen: ScreenCaptureKitSource(), accessibility: accessibilityReader,
        input: CGEventInputDriver(beforeVolumeKey: { [listeningVolume] in await listeningVolume.giveBackNow() }),
        applications: WorkspaceApplicationController(),
        microphone: microphone, speakers: EngineAudioOutput(), overlay: HumanOverlay(base: HeldSpeechOverlay(base: overlay,
            answerTakesThePlace: { [weak self] in self?.invocation?.answerTakesThePlace() ?? false },
            absorb: { [weak self] state, detail in self?.invocation?.absorbSessionState(state, detail: detail) ?? false })),
        installedApplications: installedApplications,
        acceptsInput: { [weak overlay] event, point in
            overlay?.shouldInterrupt(for: event, mouseDown: point) ?? true
        },
        mayOpenStopMicrophone: Self.stopMicrophoneRule(recorded: recordedMicrophone))

    /// A recording needs no permission for the stop-only microphone; the device asks the system as usual.
    private static func stopMicrophoneRule(recorded: Bool) -> (@Sendable () -> Bool)? {
        guard recorded else { return nil }
        return { true }
    }

    private(set) lazy var model = makeModel()

    private func makeModel() -> ShellModel {
        let model = ShellModel(
            permissions: permissions, hardware: MacHardwareProfileProvider(), secrets: secretStore,
            transport: httpTransport, factories: Self.factories, shortcut: shortcut,
            runDemo: { [weak self] command in
                guard let self else { return .actionDidNotRun }
                _ = await self.run(.calculator(command))
                return self.calculatorResult
            },
            onMute: { [weak self] muted in
                if let current = self?.session { Task { await current.setSilentMode(muted) } }
            })
        // Read then, so the first "abre o X" finds the sites the person visits. In the background.
        model.setupFinished = { BrowserHistorySites.shared.setupFinished() }
        model.spokenTest.closePill = { [weak self] in
            guard let self, practice else { return }
            invocation?.cancel()
        }
        // A source of its own: waiting for the answer to the question of macOS holds up no other picture.
        model.firstPicture = {
            _ = try? await ScreenCaptureKitSource().capture(CaptureConfiguration(
                maxDimension: 64, format: .png, idleFPS: 1, activeFPS: 1, changeThreshold: 0,
                excludeOwnWindows: true, showsCursor: false))
        }
        model.reduceNoiseChanged = { [weak self] in self?.prepareMicrophoneAgain() }
        return model
    }

    /// "Reduzir ruído" changed: the engine kept for the next press is replaced now. One change after another, each with
    /// the choice saved by then, so the last one always wins.
    private func prepareMicrophoneAgain() {
        let previous = microphonePreparation
        microphonePreparation = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            let reduceNoise = VoiceInputSettings.load().reduceNoise
            // Off always: what it lets go of lowers the microphone of the other apps.
            guard !reduceNoise || usesVoice else { return }
            await (microphone as? EngineAudioInput)?.prepare(voiceProcessing: reduceNoise)
        }
    }

    /// The setup is over and the person chose a voice.
    private var usesVoice: Bool {
        model.ready && model.state.currentStep == .completed && model.state.selectedSpeechEngine != nil
            && !model.state.skippedSteps.contains(.voice)
    }

    private(set) lazy var setup = ShellWindow(model: model, onboarding: true)
    private(set) lazy var settings = ShellWindow(model: model, onboarding: false)

    init(stateChanged: @escaping @MainActor (AgentState) -> Void,
         activated: @escaping @MainActor () -> Void,
         secrets: any SecretStore = KeychainSecretStore(),
         transport: any HTTPTransport = URLSessionTransport(),
         usesTestKeys: Bool = false,
         recording: (any AudioInput)? = nil) {
        self.microphone = recording ?? EngineAudioInput(filtersMusic: true)
        self.recordedMicrophone = recording != nil
        self.stateChanged = stateChanged
        self.activated = activated
        self.secretStore = secrets
        self.httpTransport = transport
        self.usesTestKeys = usesTestKeys
    }

    /// The session journal's sanitized entries, oldest first.
    func journalEntries() async -> [JournalEntry] { await assembly.journal.entries() }

    var invoking: Bool { invocation?.isActive == true || invocationPreparing || invocationGate.isPreparing || minicpmLive }

    /// Pressing opens the pill listening; releasing sends the speech, or turns the pill into the typing field
    /// when it was only a tap. A press that cannot hold (no voice, onboarding, a run or a pill already going)
    /// keeps the old meaning: its release runs `activated`, the menu's "Ativar escuta".
    private func shortcutPhase(_ phase: ShortcutPhase) {
        let now = ContinuousClock.now
        switch phase {
        // Nothing of the voice test runs, not even what is said with the keys down. A request already going keeps its shortcut.
        case .pressed where !hold.isHolding && !invoking && !running && !overlay.isAsking && model.wake.takesTheShortcut():
            ShortcutTrace.log("shortcut pressed in the voice test")
            hold.pressedForNothing()
        case .pressed:
            let voice = model.state.selectedSpeechEngine != nil && !model.state.skippedSteps.contains(.voice)
            let practises = model.spokenTest.takesTheShortcut
            let configured = voiceTest != nil || practises || (model.ready && model.state.currentStep == .completed)
            let overTyping = invocation?.isActive == true && invocationModel.listensInstead && !opening.replacesTyping
            let canHold = configured && voice && !running && (!invoking || overTyping)
            let canAnswer = configured && voice && overlay.isAsking && session != nil
            switch hold.press(at: now, canHold: canHold, tapCloses: overTyping, canAnswer: canAnswer, requestWaits: invocation?.isWaitingForWords == true,
                              answerWaits: answering?.isBecomingWords == true) {
            case .open:
                ShortcutTrace.log("hold pressed: opening the pill listening overTyping=\(overTyping)")
                if overTyping {
                    listenInsteadOfTyping(holdToTalk: true)
                } else {
                    toggleInvocation(holdToTalk: true, practice: practises)
                }
            case .answer:
                ShortcutTrace.log("hold pressed: answering the question")
                beginAnswer()
            default: invocation?.pressedWhileWaiting()
            }
        case .released:
            listeningVolume.listeningEnded()
            let heldFor = hold.heldFor(at: now)
            let action = hold.release(at: now)
            if let heldFor {
                let milliseconds = heldFor.components.seconds * 1000 + heldFor.components.attoseconds / 1_000_000_000_000_000
                ShortcutTrace.log("hold released after \(milliseconds) ms (tap limit \(ShortcutHold.tapLimit))")
                // Now, even with the pill still getting ready: what is said from here on is not for it.
                // An answer that never got to listen leaves the one before it as it was.
                if answering?.isWaiting != true { assembly.tail.endAtTheRelease() }
                if practice { model.spokenTest.released(after: heldFor) }
            }
            switch action {
            case .passThrough:
                answering?.drop()
                // On the page of the spoken test the plain action has nothing to open.
                if !model.spokenTest.isOn { activated() }
            case let .end(release): invocation.map { endHold(of: $0, release) }
            case .endAnswer: answering?.release()
            case .dropAnswer: answering?.drop()
            // A tap over the typing field: it closes.
            case .cancel: invocation?.cancel()
            case .none, .open, .answer: break
            }
        case .cancelled:
            listeningVolume.listeningEnded()
            switch hold.cancel() {
            case .cancel:
                ShortcutTrace.log("hold cancelled: another key joined the shortcut")
                invocation?.cancel()
            case .dropAnswer:
                ShortcutTrace.log("answer dropped: another key joined the shortcut")
                answering?.drop()
            default: break
            }
        }
    }

    /// A tap opens the typing field, except in the spoken test: the page says to hold.
    private func endHold(of controller: InvocationPanelController, _ release: ShortcutHold.Release) {
        if practice, release == .tap { controller.cancel() } else { controller.endHold(release) }
    }

    /// The shortcut went down over a question: the microphone opens for its answer and nothing is cancelled.
    private func beginAnswer() {
        guard let session else { return }
        invocation?.answerBegan()
        lowerTheSound(after: ShortcutHold.tapLimit)
        let previous = answering
        // Otherwise the one before still listens to its own words.
        if previous?.isBecomingWords != true { assembly.tail.beginAtThePress() }
        answersBegun += 1
        let number = answersBegun
        let answer = HeldAnswer(session: session, voice: { [model, assembly] in
            await assembly.makeAnswerVoice(speech: try await model.voiceProviders().0)
        }, opensLate: { [tail = assembly.tail] in tail.beginAtThePress() },
                                show: { [weak self] in self?.overlay.showAnswerWords($0) },
                                ended: { [weak self] in self?.answerEnded($0, number: number) })
        answering = answer
        answer.begin(after: previous)
    }

    private func answerEnded(_ ending: HeldAnswer.Ending, number: Int) {
        // Another press took its place already: the microphone is that one's.
        if number == answersBegun {
            listeningVolume.listeningEnded()
            answering = nil
            invocation?.answerEnded()
        }
        switch ending {
        case .taken, .dropped: break
        case let .request(transcript):
            if invocation?.takeOver(with: transcript) == true { return }
            opening.onceIdle { [weak self] in self?.toggleInvocation(said: transcript.text) }
        case .expired:
            opening.onceIdle { [weak self] in
                Task { await self?.overlay.show(state: .interrupted, detail: SpokenMessages.questionExpired()) }
            }
        }
    }

    /// The shortcut as the pill writes it; nil when holding it would not listen.
    private var answerShortcut: String? {
        guard model.state.selectedSpeechEngine != nil, !model.state.skippedSteps.contains(.voice) else { return nil }
        return shortcut.writtenValue
    }

    /// The person speaks now, or in `delay` if the shortcut is still down then. Not with a recording for a microphone:
    /// nobody speaks.
    private func lowerTheSound(after delay: Duration = .zero) {
        guard !recordedMicrophone else { return }
        listeningVolume.listeningBegan(after: delay)
    }

    /// Gives back a volume the app left low when it crashed.
    func recoverVolume() { listeningVolume.recover() }

    /// The app is quitting.
    func giveVolumeBack() { listeningVolume.giveBackBeforeQuitting() }

    // MARK: - Wake by voice

    /// "Versailles abriu notas" calls when there is an app called so.
    private var isAnOrderHeardWrong: @Sendable (String) -> Bool {
        { [installedApplications] in
            RoutingServices(registry: ProviderRegistry(), applications: installedApplications).fastPath.isAnOrderHeardWrong($0)
        }
    }

    /// What follows a name that only the sound had.
    private var isDoneAtOnce: @Sendable (String) -> Bool {
        { [installedApplications] in
            let local = RoutingServices(registry: ProviderRegistry(), applications: installedApplications).fastPath
            return HeardVoice.actsAtOnce($0, calledByName: true, fastPath: local, locale: WakeSettings.recognizerLocale())
        }
    }

    /// The start of what the request's microphone hears, when it is a call nobody wrote the request of.
    private func unwrittenCall(_ call: WakeActivation?) -> UnwrittenCall {
        let names = WakePhraseDetector(settings: .load(), isOrder: isAnOrderHeardWrong), isDoneAtOnce = isDoneAtOnce
        var withoutTheName: (@Sendable (Transcript) -> String?)?
        if let call, call.isByTheSound {
            withoutTheName = {
                NameInTheSound.request(in: $0.text, score: call.nameScore, wordTimes: $0.wordTimes, voiceBegan: call.voiceBegan, actsAtOnce: isDoneAtOnce)
            }
        }
        return UnwrittenCall(names: names, isInTheSound: { [tail = assembly.tail] in tail.gaveTheCall }, requestWithoutTheName: withoutTheName)
    }

    /// Starts obeying "Acionar pela voz". With it off this only leaves the object that waits for the switch.
    func startWake() {
        conversationEnd.start()
        guard wake == nil else { return }
        let test = voiceTest, room = test?.room
        let controller = WakeController(status: model.wake, environment: .init(
            makeAudio: { [tail = assembly.tail] in
                room.map { WakeEngineAudioSource(room: $0, tail: tail) } ?? WakeEngineAudioSource(tail: tail)
            },
            unavailability: { await AppleWakeRecognizer.unavailability(locale: $0, opensMicrophone: room == nil) },
            // The level arrives with every buffer of the request's microphone, and only with it open.
            requestMicrophoneOpened: { [microphone] in for await _ in microphone.level { return } },
            assistantIsSpeaking: { [speakers = assembly.speakers] in await speakers.isPlaying },
            soundPlaying: { CoreAudioPlaybackProbe.anotherProcessIsAudible() },
            isOrder: isAnOrderHeardWrong,
            actsAtOnce: isDoneAtOnce,
            nameSound: SoundOfTheName.inTheApp(),
            closesMicrophoneFirst: UserDefaults.standard.bool(forKey: WakeController.closesMicrophoneFirstKey),
            tail: assembly.tail,
            knownVoiceLevel: { MicrophoneVoiceMemory().level }), presence: wakePresence)
        controller.open = { [weak self] in
            let opened = self?.openForVoice($0) ?? false
            test?.called?($0, opened)
            return opened
        }
        if let refused = test?.refused {
            controller.transcripts = TranscriptDebugLog(handingOver: { refused($1, $2 ?? $0.rawValue) })
        }
        controller.isForTheAssistant = { [installedApplications, recent = assembly.recentRequest] request, playing in
            let local = RoutingServices(registry: ProviderRegistry(), applications: installedApplications).fastPath
            return recent.accepts {
                HeardVoice.isForTheAssistant(request, fastPath: local, locale: WakeSettings.recognizerLocale(),
                                             soundPlaying: playing, lastActionLine: $0, conversation: recent.conversation,
                                             question: recent.question())
            }
        }
        controller.isNamedInFront = { [accessibility = assembly.accessibility] in await NamedInFront.isNamed($0, by: accessibility) }
        controller.passesWhenNobodyCanTell = { [installedApplications] in
            let local = RoutingServices(registry: ProviderRegistry(), applications: installedApplications).fastPath
            return HeardVoice.opensOrClosesByName($0, fastPath: local, locale: WakeSettings.recognizerLocale())
        }
        controller.measure = { await VoiceInTheRoom.measure(inTheWindow: $0) }
        controller.measureBySound = { VoiceInTheRoom.measureBySound(inTheWindow: $0) }
        // Measured: only the local model writes the whole request then. Apple's writes half of it, and half a request done is
        // worse than one said again.
        controller.hearsCallsAgain = { [weak self] in self?.model.state.selectedSpeechEngine == .parakeetLocal }
        controller.secondReader = SecondReader(
            prepare: { [weak model] in await model?.prewarmVoice() }, read: { [weak model] in await model?.readAgain($0) },
            measure: { [weak model] in await model?.measureAgain($0) },
            actsAtOnce: { [installedApplications, recent = assembly.recentRequest] request, calledByName in
                let local = RoutingServices(registry: ProviderRegistry(), applications: installedApplications).fastPath
                return recent.accepts {
                    HeardVoice.actsAtOnce(request, calledByName: calledByName, fastPath: local,
                                          locale: WakeSettings.recognizerLocale(), lastActionLine: $0)
                }
            })
        controller.callBegan = { [weak self] in
            // Not when the pill does not open: the setup, or another request running.
            if self?.mayOpenForVoice == true { self?.prepareApplicationInFront() }
        }
        controller.callHeard = { [weak self] in self?.earlyCall.hear($0) }
        controller.callLevel = { [weak self] in self?.earlyCall.level($0) }
        controller.callEnded = { [weak self] in self?.earlyCall.end() }
        controller.rested = { [weak self] in self?.settled() }
        controller.personLeft = { [weak self] in
            // Called by voice and still listening: nobody is there to finish the sentence.
            guard let self, calledByVoice, !requestMade else { return }
            invocation?.cancel()
        }
        controller.windowChanged = { [weak self] until in
            // Listening without the name, the music must never count as the person.
            if room == nil { WakeEngineAudioSource.openWindowChanged(isOpen: until != nil) }
            guard let self else { return }
            // It also closes for each request, which may go on with the one before; only its end takes that away.
            if until == nil, let windowEnds, windowEnds <= .now { assembly.recentRequest.forgetLine() }
            windowEnds = until
            guard let until else {
                openMicrophone.hide()
                settled()
                return
            }
            openMicrophone.windowOpened(until: until, total: WakeSettings.load().followUpSeconds, overlay: overlay,
                                        window: invocationWindow)
        }
        overlay.dismissed = { [weak self] in
            self?.openMicrophone.pillDismissed()
            self?.invocation?.answerLeft()
            if self?.minicpmLive == true { Task { await self?.stopMiniCPM() } }
            self?.settled()
        }
        wake = controller
        FailureReportingModel.shared.voice = { [weak controller] in await controller?.report() }
        controller.apply(room == nil ? .load() : .load().listeningForThisRun())
    }

    /// The app is in front again, perhaps back from System Settings with a new permission.
    func refreshWake() { wake?.refresh() }

    func stopWake() { wake?.shutdown() }

    /// Nothing asked, answered, listened to or on the pill: the app may leave, or say something of its own.
    var isFree: Bool {
        !running && !invoking && answering == nil && session == nil && !overlay.isPresenting && !openMicrophone.isVisible
            && invocationModel.phase == .hidden && wake?.requestRunning != true
    }

    /// Something ended; what waits for a free moment looks again, once this turn is over.
    var becameFree: () -> Void = {}
    func settled() {
        Task { [weak self] in
            guard let self, isFree, await wake?.isBusy != true, isFree else { return }
            // Its own end comes back here, for whoever else waits.
            if saysItIsNotListening() { return }
            becameFree()
        }
    }

    private func saysItIsNotListening() -> Bool {
        guard let reason = notListening.reason(model.wake.unavailability, isSolvingItself: model.wake.downloadProgress != nil),
              overlay.showNotice(WakeSettingsText.notListeningTitle(), WakeSettingsText.notListeningDetail(reason)) else { return false }
        notListening.wasSaid(reason)
        return true
    }

    private var mayOpenForVoice: Bool {
        // A test by recording does not depend on the setup, here as with the shortcut.
        model.ready && (voiceTest != nil || model.state.currentStep == .completed) && !running && !invoking && acceptsVoiceCalls()
    }

    private func openForVoice(_ activation: WakeActivation) -> Bool {
        guard !earlyCall.refuses(activation), mayOpenForVoice else { return false }
        model.notice = nil
        toggleInvocation(wake: activation)
        return true
    }

    /// `said`: a request already heard with the shortcut held; no microphone opens for it.
    /// `practice`: the setup's spoken test. The same pill, microphone and voice, and only Calculator can open.
    func toggleInvocation(textOnly: Bool = false, holdToTalk: Bool = false, wake activation: WakeActivation? = nil,
                          said: String? = nil, practice: Bool = false) {
        if minicpmLive {
            ShortcutTrace.log("minicpm: shortcut while open, closing")
            Task { await stopMiniCPM() }
            if holdToTalk { hold.closed() }
            return
        }
        if let invocation, invocation.isActive {
            ShortcutTrace.log("invocation: shortcut while open, closing")
            invocation.shortcutPressed()
            return
        }
        let minicpm = model.loadedMiniCPMSettings()
        if minicpm.enabled, !textOnly, said == nil, !practice, voiceTest == nil {
            startMiniCPM(settings: minicpm, holdToTalk: holdToTalk)
            return
        }
        guard !running, !invocationPreparing else {
            ShortcutTrace.log("invocation ignored: another run is in progress")
            if holdToTalk { hold.closed() }
            return
        }
        guard let ticket = invocationGate.begin() else {
            ShortcutTrace.log("invocation ignored: still preparing the previous one")
            if holdToTalk { hold.closed() }
            return
        }
        opening.begins(held: holdToTalk)
        let voiceSkipped = textOnly || model.state.selectedSpeechEngine == nil || model.state.skippedSteps.contains(.voice)
        // Called by voice with the request already said: its words are here and no microphone opens.
        let heard = activation?.request ?? said
        let opensMicrophone = !voiceSkipped && heard == nil
        earlyCall.take()
        wake?.requestStarted(opensMicrophone: opensMicrophone)
        calledByVoice = activation != nil
        requestMade = false
        self.practice = practice
        if practice { model.spokenTest.pressed() }
        invocationModel.offerTalk(hint: TalkHint.line(shortcut: answerShortcut), learned: { TalkHint.learned() },
                                  talk: usesVoice ? { [weak self] in self?.listenInsteadOfTyping() } : nil)
        invocationWindow.isWaitingForWords = { [weak self] in self?.invocation?.isWaitingForWords == true }
        invocationWindow.keyboardMoved = { [weak self] in self?.invocation?.keyboardMoved() }
        dismissFailure()
        Task { [applicationsMonitor] in await applicationsMonitor.refresh() }
        ShortcutTrace.log("invocation preparing voice=\(!voiceSkipped) hold=\(holdToTalk) wake=\(activation != nil)")
        // Called over sound, the pill was not there from the name on.
        if activation != nil, !practice, !invocationModel.isEarlyCall { prepareApplicationInFront() }
        // Load the recognizer in parallel with the checks below and the person speaking.
        if opensMicrophone { voicePrewarm = Task { [model] in await model.prewarmVoice() } }
        // And the microphone: the person speaks with the key, not with the pill.
        // It is shared by every session. With none open, a capture still running is an orphan, and it would make every new
        // start fail with "already started": close it.
        let orphanClosing = Task { [listening = assembly.listening, closes = opensMicrophone && session == nil] in
            if closes { await listening.closeOrphan() }
        }
        // Not with a recording that starts with this opening: it would play before the pill is there.
        if opensMicrophone, !recordedMicrophone || voiceTest?.room != nil {
            microphoneAhead = Task { [assembly] in
                await orphanClosing.value
                await assembly.openMicrophoneAhead()
            }
        }
        // Not for "Ativar escuta": it stays open between requests, with nobody speaking most of the time.
        if opensMicrophone, holdToTalk || activation != nil { lowerTheSound(after: holdToTalk ? ShortcutHold.tapLimit : .zero) }
        // The connections to the models open now too: neither the microphone nor the pill waits for them.
        let preparedRouter = PressedRouter.prepare { [self] in practice ? await makePracticeRouter() : await makeRouter() }
        Task { [self] in
            var currentToStop: SessionCoordinator?
            var opened = false
            defer {
                // Never opened, and no newer press took over: the wake listening comes back, and the sound too.
                if !opened, invocationGate.isCurrent(ticket) {
                    wake?.requestEnded(madeRequest: false)
                    listeningVolume.listeningEnded()
                    closeMicrophoneAhead()
                    if practice { model.spokenTest.closed() }
                }
                if invocationGate.isCurrent(ticket) { earlyCall.openingEnded() }
                invocationGate.finish(ticket)
                if let currentToStop {
                    // Never opened: a hold waiting for it is over.
                    if holdToTalk { hold.closed() }
                    Task { await currentToStop.stop() }
                }
            }
            // A recording needs no microphone permission: none is read.
            if voiceTest == nil, let missing = await model.missingPermission(voice: opensMicrophone) {
                ShortcutTrace.log("invocation stopped: permissions missing permission=\(missing.rawValue)", level: .warning)
                if holdToTalk { hold.closed() }
                if opensMicrophone { voiceNotNeeded("permission") }
                showFailure(VoiceProblem.permissionMissing(missing).message(), ticket: ticket)
                return
            }
            do {
                await orphanClosing.value
                let events = EventBus()
                let router = await preparedRouter.value
                let speech: any SpeechToTextProvider
                let synthesis: (any TextToSpeechProvider)?
                if voiceSkipped {
                    speech = AppleSpeechProvider()
                    synthesis = nil
                } else {
                    (speech, synthesis) = try await model.voiceProviders()
                }
                // A call by name has its own second hearing, and the spoken test shows what the chosen voice hears.
                let secondHearing = HeldSecondHearing()
                var listener: (any SpeechToTextProvider)?
                if !voiceSkipped, !practice, activation == nil, heard == nil, model.state.selectedSpeechEngine == .parakeetLocal,
                   let invoked = router as? InvocationFastPathProviding {
                    let told = voiceTest?.heardTwice
                    listener = secondHearing.behind(speech, fastPath: invoked.invocationFastPath,
                                                    line: { [recent = assembly.recentRequest] in recent.line() },
                                                    decided: { outcome in Task { @MainActor in told?(outcome) } })
                }
                let current = try assembly.makeSession(
                    router: router, speech: speech, listener: listener,
                    synthesis: synthesis ?? AppleTextToSpeechProvider(), silent: model.silent || voiceTest != nil,
                    events: events, answerShortcut: answerShortcut)
                currentToStop = current
                if let voiceTest { await observe(current, events: events, for: voiceTest) }
                guard let pipeline = await current.invocationVoicePipeline else {
                    ShortcutTrace.log("invocation stopped: session has no voice pipeline", level: .error)
                    showFailure(appText("Não foi possível preparar a escuta.", "Couldn't get listening ready."), ticket: ticket)
                    return
                }
                if let activation { await pipeline.expectVoice(like: activation.voiceLevel) }
                let voice: any InvocationVoiceControlling
                if let heard {
                    voice = HeardVoice(request: heard, origin: activation?.origin ?? .shortcut, locale: WakeSettings.recognizerLocale(),
                                       soundWhileSaid: activation?.soundWhileSaid, isJudgedRequest: activation?.isJudgedRequest ?? false,
                                       measured: activation?.measured)
                } else {
                    // The panel opened because the person called: what it hears is a request, not side conversation.
                    // Called only by the sound of the name, it has the authority of the open window.
                    let isByTheSound = activation?.isByTheSound == true
                    let origin: RequestOrigin = activation == nil ? .shortcut : isByTheSound ? .openMicrophone : .wakePhrase
                    let call = activation?.isUnfinished == true ? unwrittenCall(activation) : nil
                    voice = CalledVoice(await InvocationVoiceAdapter(pipeline: pipeline), origin: origin,
                                        soundPlaying: activation == nil ? nil : { @Sendable in CoreAudioPlaybackProbe.anotherProcessIsAudible() },
                                        soundBefore: activation?.soundWhileSaid, measure: { await VoiceInTheRoom.measure($0) },
                                        call: call, isJudged: isByTheSound)
                }
                let watched = practice ? model.spokenTest.following(voice) : voiceTest?.voice?(voice) ?? voice
                // Called by voice, the person's hands are elsewhere: the pill does not take the keyboard.
                let spoken = (activation != nil || said != nil) && !voiceSkipped
                let coordinator: any InvocationTurnCoordinating = practice
                    ? practiceCoordinator(for: current) : InvocationCoordinatorAdapter(session: current)
                let controller = InvocationPanelController(
                    model: invocationModel,
                    voice: watched,
                    coordinator: coordinator,
                    // The page says what went wrong, and the shortcut must be free for the next try.
                    failureHold: practice ? .zero : .seconds(3),
                    present: { [weak self] in self?.showPill(focus: !spoken) },
                    dismiss: { [weak self] in
                        self?.listeningVolume.listeningEnded()
                        self?.opening.pillClosed()
                        self?.invocationWindow.hide()
                        if practice { self?.model.spokenTest.closed() }
                        Task { await self?.finishInvocation(current) }
                    },
                    announce: { if practice { return }; NSAccessibility.post(element: NSApp as Any,
                        notification: .announcementRequested,
                        userInfo: [.announcement: $0, .priority: NSAccessibilityPriorityLevel.high.rawValue]) },
                    onFailure: { [weak self] in
                        self?.listeningVolume.listeningEnded()
                        if practice { self?.model.spokenTest.failed() } else { self?.model.notice = $0 }
                        self?.voiceTest?.failure?($0)
                    },
                    // The words are complete and the request is about to run.
                    releaseFocus: { [weak self] in
                        self?.listeningVolume.listeningEnded()
                        self?.overlay.takesOverListening()
                        await self?.invocationWindow.releaseFocus()
                        await self?.voiceTest?.restoreFront?()
                    },
                    presentForVoice: { [weak self] in self?.showPill(focus: false) },
                    focusForTyping: { [weak self] in self?.invocationWindow.focusForTyping() },
                    hasKeyboardFocus: { [weak self] in self?.invocationWindow.hasKeyboard == true },
                    sessionPillYields: { [weak self] in self?.overlay.yieldToTypingField() },
                    hideForAnswer: { [weak self] in self?.invocationWindow.hide() },
                    voiceNotNeeded: { [weak self] reason in self?.voiceNotNeeded(reason) },
                    microphoneCircumstances: { MicrophoneCircumstances.current() })
                secondHearing.panel = controller
                // Live speech acts while the shortcut is held, and there is no key to release here.
                if practice {
                    controller.configureListeningOnly(fastPath: localFastPath)
                } else if activation == nil, said == nil, let invoked = router as? InvocationFastPathProviding {
                    let recent = assembly.recentRequest
                    controller.configureLiveSpeech(fastPath: invoked.invocationFastPath, applicationNames: { [installedApplications] in
                        installedApplications.snapshot().map(\.displayName)
                    }, recentLine: { recent.line() })
                    // "Ativar escuta" asks to be listened to until told otherwise, whatever the open window after
                    // a call by name is set to. A held shortcut never becomes a conversation.
                    invocationWindow.isConversing = { [weak self] in self?.invocation?.isConversing == true }
                    let settings = WakeSettings.load(), names = WakePhraseDetector(settings: settings, isOrder: isAnOrderHeardWrong)
                    // The first reading connects to the audio server: done now, away from the main thread.
                    Task.detached(priority: .userInitiated) { _ = CoreAudioPlaybackProbe.anotherProcessIsAudible() }
                    controller.configureConversation(
                        window: settings.listeningDuration, soundPlaying: { CoreAudioPlaybackProbe.anotherProcessIsAudible() },
                        isRequest: { words, playing in
                            recent.accepts {
                                HeardVoice.isForTheConversation(words, fastPath: invoked.invocationFastPath,
                                                                locale: WakeSettings.recognizerLocale(), soundPlaying: playing,
                                                                names: names, lastActionLine: $0,
                                                                conversation: recent.conversation, question: recent.question())
                            }
                        },
                        hintOverSound: {
                            HeardVoice.hintOverSound(for: $0, fastPath: invoked.invocationFastPath,
                                                     locale: WakeSettings.recognizerLocale(), phrases: settings.phrases,
                                                     lastActionLine: recent.line())
                        },
                        saidByName: { names.wordsAfterTheName(in: $0) },
                        passesWhenNobodyCanTell: {
                            HeardVoice.opensOrClosesByName($0, fastPath: invoked.invocationFastPath,
                                                           locale: WakeSettings.recognizerLocale(), lastActionLine: recent.line())
                        },
                        measure: { await VoiceInTheRoom.measure($0) },
                        measureBySound: { VoiceInTheRoom.measureBySound($0) })
                }
                if practice { await current.start(monitorVoice: false) } else { await controller.prepareVoice() }
                let stream = await events.subscribe()
                guard !practice || model.spokenTest.isOn, invocationGate.isCurrent(ticket), invocation?.isActive != true, !earlyCall.wasClosed else {
                    ShortcutTrace.log("invocation discarded: preparation was abandoned", level: .warning)
                    return
                }
                invocation = controller
                session = current
                currentToStop = nil
                opened = true
                invocationWatcher?.cancel()
                invocationWatcher = Task { [weak self] in
                    for await event in stream {
                        if case let .stateChanged(state) = event {
                            ShortcutTrace.log("session state=\(state.rawValue)")
                            self?.stateChanged(state)
                            if state == .thinking || state == .acting { self?.requestMade = true }
                            if state == .error || (state == .idle && self?.invocation?.isActive != true) { break }
                        } else if case let .stepProposed(step) = event {
                            // When each action starts, to measure the gap between visible actions.
                            // The verb only, never its text.
                            let verb = (try? step.action.line)?.split(separator: " ").first.map(String.init) ?? "?"
                            ShortcutTrace.log("step start action=\(verb) origin=\(step.loggedOrigin)")
                        } else if case let .failure(error) = event {
                            ShortcutTrace.log("session failure kind=\(TextModelCallReport.kind(of: error))", level: .warning)
                        } else if case let .stepFinished(step, outcome) = event, case let .failed(reason) = outcome {
                            // Why a step failed, so a refused click can be told from a changed window. Only the
                            // verb of the action (never its text) and the executor's own wording, which names
                            // element ids and attributes, not what is on the screen.
                            let verb = (try? step.action.line)?.split(separator: " ").first.map(String.init) ?? "?"
                            ShortcutTrace.log("step failed action=\(verb) origin=\(step.loggedOrigin) reason=\(reason.prefix(200))",
                                              level: .warning)
                        }
                    }
                    guard !Task.isCancelled else { return }
                    await self?.finishInvocation(current)
                }
                // The pill remembers the app in front when it opens: the test's app, not Versailles.
                await voiceTest?.restoreFront?()
                controller.open(mode: spoken ? .voiceOnly : .unified,
                                voiceSkippedInOnboarding: voiceSkipped && heard == nil, hold: holdToTalk,
                                words: activation != nil && invocationModel.isEarlyCall ? activation?.request : nil)
                if holdToTalk {
                    // The keys may have come up (or another key joined) while the pill was being prepared.
                    switch hold.opened() {
                    case let .end(release): endHold(of: controller, release)
                    case .cancel: controller.cancel()
                    case .none, .open, .passThrough, .answer, .endAnswer, .dropAnswer: break
                    }
                }
            } catch {
                ShortcutTrace.log("invocation preparation failed: \(ShortcutTrace.describe(error))", level: .error)
                if holdToTalk { hold.closed() }
                showFailure(VoiceProblem.describing(error).message(), ticket: ticket)
            }
        }
    }

    /// The microphone of the typing field, or the shortcut held over it: what each does with no field open, once this one is
    /// gone. The app that was in front has the front back first, or the next pill would take Versailles for it.
    private func listenInsteadOfTyping(holdToTalk: Bool = false) {
        guard invocation?.isActive == true, !opening.replacesTyping else { return }
        ShortcutTrace.log("typing field: listening instead hold=\(holdToTalk)")
        opening.replaceTyping(
            held: holdToTalk,
            hasText: { [invocationModel] in !invocationModel.draft.isEmpty },
            releaseFocus: { [weak self] in await self?.invocationWindow.releaseFocus() },
            typeAgain: { [weak self] in self?.showPill(focus: true) },
            listen: { [weak self] in self?.toggleInvocation(holdToTalk: holdToTalk) })
    }

    /// The request will read what is in front, and a browser nobody has read yet takes 2 s to show its whole page.
    /// Beside everything: neither the pill nor the voice waits for it.
    private func prepareApplicationInFront() {
        Task.detached(priority: .userInitiated) { [accessibilityReader] in await accessibilityReader.prepareApplicationInFront() }
    }

    private func showPill(focus: Bool) {
        if focus, !practice { prepareApplicationInFront() }
        overlay.answerStepsAside()
        invocationWindow.show(
            focus: focus,
            onKey: { [weak self] in self?.invocation?.keyPressed() },
            onCancel: { [weak self] in self?.invocation?.cancel() })
    }

    /// The press will not become speech (a tap that types, a microphone that is not there, a missing permission):
    /// its recognizer preparation stops and Parakeet gives back what it loaded, instead of keeping it for 60 s.
    private func voiceNotNeeded(_ reason: String) {
        voicePrewarm?.cancel()
        voicePrewarm = nil
        wake?.requestMicrophoneNotNeeded()
        closeMicrophoneAhead()
        Task { [model] in await model.voiceNotNeeded(reason: reason) }
    }

    private func closeMicrophoneAhead() {
        Task { [listening = assembly.listening, opening = microphoneAhead] in
            await opening?.value
            await listening.closeIfUnused()
        }
        microphoneAhead = nil
    }

    /// Writes an error in the pill for a moment when no invocation could be opened, and keeps it for Settings.
    private func showFailure(_ message: String, ticket: InvocationGate.Ticket) {
        if practice { return model.spokenTest.couldNotListen(message) }
        model.notice = message
        voiceTest?.failure?(message)
        guard invocationGate.isCurrent(ticket), invocation?.isActive != true else { return }
        invocationWindow.showFailure(message, calledByVoice: calledByVoice) { [weak self] in self?.dismissFailure() }
        failureDismissal?.cancel()
        failureDismissal = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.dismissFailure()
        }
    }

    private func dismissFailure() {
        failureDismissal?.cancel()
        failureDismissal = nil
        guard invocation?.isActive != true, invocationModel.phase == .failed else { return }
        invocationModel.clearFailure()
        invocationWindow.hide()
        openMicrophone.pillDismissed()
        settled()
    }

    // MARK: The setup's spoken test

    private var localFastPath: FastPathEngine {
        RoutingServices(registry: ProviderRegistry(), applications: installedApplications).fastPath
    }

    /// No provider at all: nothing in the test can reach a model or the network to decide.
    private func makePracticeRouter() async -> any TurnRouter {
        await RoutingServices(registry: ProviderRegistry(), applications: installedApplications).makeRouter()
    }

    private func practiceCoordinator(for session: SessionCoordinator) -> any InvocationTurnCoordinating {
        let command = OnboardingStrings.demoCommand(locale: model.state.locale)
        return model.spokenTest.coordinator(
            fastPath: localFastPath, applications: installedApplications,
            open: { [assembly] in await assembly.runCalculatorResult(using: session, command: command) },
            interrupt: { await session.interrupt(source: $0) })
    }

    private func makeRouter() async -> any TurnRouter {
        if let registry = voiceTest?.registry {
            return await RoutingServices(registry: registry, applications: installedApplications).makeRouter()
        }
        if usesTestKeys || ProcessInfo.processInfo.environment["VERSAILLES_AGENT_TEST"] == "1" {
            let selection = await AgentTestProviderConfigSelector.select(
                hasTestKeys: usesTestKeys, onboardingCompleted: model.state.currentStep == .completed,
                secretStore: secretStore)
            lastProviderConfigSource = selection.source
            if selection.source == .testConfig, let configuration = selection.configuration {
                let factory = ProviderFactory(secretStore: secretStore, transport: httpTransport,
                                              platformFactories: Self.factories)
                let registry = await factory.build(configuration: configuration).registry
                return await RoutingServices(registry: registry, applications: installedApplications).makeRouter()
            }
        }
        return await model.routingServices(applications: installedApplications).makeRouter()
    }

    /// Background, low priority, a little after launch so it never competes with startup.
    ///
    /// The microphone first: a press of the shortcut should start listening at once, and with "Reduzir ruído" on
    /// (off by default) turning on the system voice processing took about a second on 20/12/2026 (1.08 s of the
    /// 1.40 s to open the microphone). Preparing it never prompts and never opens the microphone (see
    /// `EngineAudioInput.prepare`).
    func warmSpeechCacheIfNeeded() async {
        try? await Task.sleep(for: .seconds(3))
        if usesVoice {
            await (microphone as? EngineAudioInput)?.prepare(voiceProcessing: VoiceInputSettings.load().reduceNoise)
        }
        try? await Task.sleep(for: .seconds(12))
        await model.warmSpeechCacheIfNeeded()
    }

    /// `firstScan`: the agent test mode sends its request at once, so it waits for the whole first list.
    func startInstalledApplications(firstScan limit: Duration? = nil) async {
        await applicationsMonitor.start()
        installedApplications.setMissHandler { [applicationsMonitor] in
            Task { await applicationsMonitor.refresh() }
        }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: limit ?? .seconds(2))
        while clock.now < deadline {
            let waiting = if limit == nil {
                installedApplications.snapshot().isEmpty
            } else {
                await !applicationsMonitor.hasLoaded
            }
            guard waiting else { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard limit != nil else { return }
        let loaded = await applicationsMonitor.hasLoaded
        print("Versailles agent test: installed apps \(loaded ? "listed" : "NOT listed in time, going on") "
            + "count=\(installedApplications.snapshot().count)")
    }

    // MARK: - Agent test with a recording

    /// Gets the app ready for a recording. Returns why it cannot run, or `nil`. No microphone or speech
    /// permission is asked or read.
    func prepareRecordingTest(_ hooks: AgentTestHooks) async -> String? {
        if let missing = await model.missingPermission(voice: false) {
            return VoiceProblem.permissionMissing(missing).message()
        }
        guard model.state.selectedSpeechEngine != nil, !model.state.skippedSteps.contains(.voice) else {
            return "no voice is chosen in this app's settings"
        }
        await startInstalledApplications(firstScan: .seconds(10))
        // Loaded before the recording starts, as in an app that has been open for a while.
        await model.prewarmVoice()
        voiceTest = hooks
        return nil
    }

    /// Why the listening for the name cannot run in this test, or nil while it may.
    var recordingTestListeningProblem: String? {
        if WakeSettings.load().phrases.isEmpty { return "no name to be called by in this app's settings" }
        if let reason = model.wake.unavailability { return "the listening for the name cannot run: \(reason.rawValue)" }
        guard wakePresence.isObserving, !wakePresence.isPresent else { return nil }
        let absences = wakePresence.absences.map(\.rawValue).sorted().joined(separator: ", ")
        return "the listening for the name rests while nobody is at the Mac: \(absences)"
    }

    /// Nothing open, and the listening for the name is not on its way to a request nor back from one.
    func recordingTestIsAtRest() async -> Bool {
        guard recordingTestIsIdle, !running else { return false }
        return await wake?.isBusy != true && recordingTestIsIdle
    }

    /// No to the confirmation on the screen, as Esc.
    func declineForTest() async {
        await session?.interrupt(source: .ui)
        invocation?.cancel()
    }

    func pressShortcutForTest() { shortcutPhase(.pressed) }
    func releaseShortcutForTest() { shortcutPhase(.released) }

    var recordingTestIsIdle: Bool { invocation == nil && session == nil && !invocationGate.isPreparing }

    /// Open and only listening: no request running.
    func recordingTestIsQuiet() async -> Bool {
        guard let session, invocationModel.phase == .ready || invocationModel.phase == .listening else { return false }
        let state = await session.state
        return state == .idle || state == .listening
    }

    func closeRecordingTestPill() { invocation?.cancel() }

    func interruptRecordingTest() async { await session?.interrupt(source: .ui) }

    func endRecordingTest() async {
        invocation?.cancel()
        if voiceTest?.room != nil { wake?.shutdown() }
        await (microphone as? AgentTestAudioInput)?.stop()
        for task in voiceTestObservers { task.cancel() }
        voiceTestObservers = []
        voiceTest = nil
    }

    private func observe(_ current: SessionCoordinator, events: EventBus, for test: AgentTestHooks) async {
        let observed = await events.subscribe()
        let timing = await current.subscribeTiming()
        voiceTestObservers.append(Task { for await event in observed { await test.event(event) } })
        voiceTestObservers.append(Task { for await event in timing { await test.timing(event) } })
    }

    func runInvocationForAgentTest(_ command: String, hooks: AgentTestHooks) async -> Bool {
        guard !running, !invoking else { return false }
        running = true
        invocationPreparing = true
        defer {
            running = false
            invocationPreparing = false
            session = nil
            invocation = nil
            invocationWindow.hide()
            stateChanged(.idle)
        }
        guard await model.hasAccess(voice: false) else { return false }
        await startInstalledApplications(firstScan: .seconds(10))
        do {
            let events = EventBus()
            let observed = await events.subscribe()
            let stateStream = await events.subscribe()
            let registry: ProviderRegistry
            if let scripted = hooks.registry {
                registry = scripted
                lastProviderConfigSource = nil
            } else {
                let selection = await AgentTestProviderConfigSelector.select(
                    hasTestKeys: usesTestKeys, onboardingCompleted: model.state.currentStep == .completed,
                    secretStore: secretStore)
                lastProviderConfigSource = selection.source
                if selection.source == .testConfig, let configuration = selection.configuration {
                    let factory = ProviderFactory(secretStore: secretStore, transport: httpTransport,
                                                  platformFactories: Self.factories)
                    registry = await factory.build(configuration: configuration).registry
                } else {
                    registry = (await model.routingServices()).registry
                }
            }
            let current = try assembly.makeSession(
                router: await RoutingServices(registry: registry, applications: installedApplications).makeRouter(),
                speech: AppleSpeechProvider(), synthesis: AppleTextToSpeechProvider(), silent: true,
                events: events)
            session = current
            let observers = Task {
                for await event in observed { await hooks.event(event) }
            }
            let timing = await current.subscribeTiming()
            let timings = Task {
                for await event in timing { await hooks.timing(event) }
            }
            defer {
                observers.cancel()
                timings.cancel()
            }
            guard let pipeline = await current.invocationVoicePipeline else {
                await current.stop()
                return false
            }
            let controller = InvocationPanelController(
                model: invocationModel,
                voice: await InvocationVoiceAdapter(pipeline: pipeline),
                coordinator: InvocationCoordinatorAdapter(session: current),
                present: { [weak self] in
                    self?.invocationWindow.show(
                        onKey: { self?.invocation?.keyPressed() },
                        onCancel: { self?.invocation?.cancel() })
                },
                dismiss: { [weak self] in self?.invocationWindow.hide() },
                announce: { _ in },
                // As in the app: the pill gives the screen back before the turn reads it. The test's own app comes
                // back too, in case the pill found Versailles in front when it opened.
                releaseFocus: { [weak self] in
                    await self?.invocationWindow.releaseFocus()
                    await hooks.restoreFront?()
                })
            invocation = controller
            await controller.prepareVoice()
            // The pill remembers the app in front when it opens: that must be the test's app, not Versailles.
            await hooks.restoreFront?()
            controller.open(voiceSkippedInOnboarding: true)
            let completion = await TurnCompletion(session: current)
            invocationModel.draft = command
            controller.keyPressed()
            invocationModel.submit()
            for await event in stateStream {
                if case let .stateChanged(state) = event {
                    stateChanged(state)
                    if state == .idle || state == .error { break }
                }
            }
            let idle = await current.state == .idle
            let completed = await completion.succeeded()
            let succeeded = idle && completed
            await controller.shutdown()
            await current.stop()
            return succeeded
        } catch {
            model.notice = appText("Não foi possível concluir o comando digitado.", "Couldn't complete the typed command.")
            return false
        }
    }

    private func finishInvocation(_ current: SessionCoordinator) async {
        guard session === current, stoppingSession !== current else { return }
        stoppingSession = current
        defer { if stoppingSession === current { stoppingSession = nil } }
        await answering?.settle()
        await current.stop()
        guard session === current else { return }
        // The pill keeps the error on screen; its own close calls back here. The shortcut then only closes it:
        // nothing typed could reach a stopped session.
        if invocation?.isShowingFailure == true {
            opening.endedShowingFailure()
            invocation?.sessionStopped()
            return
        }
        invocationWatcher?.cancel()
        invocationWatcher = nil
        session = nil
        // A listening the person ended stays ended: no open window brings the microphone back.
        let endedListening = invocation?.closedConversation == true
        if endedListening { assembly.recentRequest.forget() }
        invocation = nil
        invocationWindow.hide()
        stateChanged(.idle)
        shortcut.revalidate()
        wake?.requestEnded(madeRequest: OpenWindowAfter.follows(madeRequest: requestMade, isTest: practice, endedByThePerson: endedListening))
        if requestMade, !practice { notListening.aRequestEnded() }
        calledByVoice = false
        ShortcutTrace.log("invocation finished; back to idle")
        opening.ended(current)
    }

    func stop() {
        invocation?.cancel()
        if minicpmLive { Task { await stopMiniCPM() } }
        guard running, !stopping else { return }
        stopping = true
        if let session { interruption = Task { await session.interrupt(source: .ui) } }
    }

    @discardableResult
    func run(_ trigger: Trigger, agentTest: AgentTestHooks? = nil) async -> Bool {
        guard !running else { return false }
        opening.begins(held: false)
        running = true
        calculatorResult = .actionDidNotRun
        let listening: Bool
        if case .listen = trigger { listening = true } else { listening = false }
        let isTest = if case .calculator = trigger { true } else { false }
        var started = false
        wake?.requestStarted(opensMicrophone: listening)
        defer {
            wake?.requestEnded(madeRequest: OpenWindowAfter.follows(madeRequest: started, isTest: isTest))
            running = false
            stopping = false
            session = nil
            interruption = nil
            stateChanged(.idle)
        }
        if let missing = await model.missingPermission(voice: listening) {
            model.notice = VoiceProblem.permissionMissing(missing).message()
            return false
        }
        let events = EventBus()
        let stream = await events.subscribe()
        let observed = agentTest == nil ? nil : await events.subscribe()
        let current: SessionCoordinator
        do {
            let services: RoutingServices
            if case .calculator = trigger {
                lastProviderConfigSource = nil
                services = RoutingServices(registry: ProviderRegistry(), applications: installedApplications)
            } else if let registry = agentTest?.registry {
                lastProviderConfigSource = nil
                services = RoutingServices(registry: registry, applications: installedApplications)
            } else {
                let onboardingCompleted = model.state.currentStep == .completed
                let selection = await AgentTestProviderConfigSelector.select(
                    hasTestKeys: usesTestKeys,
                    onboardingCompleted: onboardingCompleted,
                    secretStore: secretStore)
                lastProviderConfigSource = selection.source
                if selection.source == .testConfig, let testConfig = selection.configuration {
                    let factory = ProviderFactory(
                        secretStore: secretStore,
                        transport: httpTransport,
                        platformFactories: Self.factories)
                    services = RoutingServices(registry: await factory.build(configuration: testConfig).registry,
                                               applications: installedApplications)
                } else {
                    services = await model.routingServices(applications: installedApplications)
                }
            }
            let router = await services.makeRouter()
            let speech: any SpeechToTextProvider
            let synthesis: (any TextToSpeechProvider)?
            if listening {
                (speech, synthesis) = try await model.voiceProviders()
            } else {
                speech = AppleSpeechProvider()
                synthesis = nil
            }
            guard !stopping else { return false }
            current = try assembly.makeSession(router: router, speech: speech,
                synthesis: synthesis ?? AppleTextToSpeechProvider(), silent: agentTest != nil || model.silent,
                events: events,
                reopenListeningOnAsk: listening)
        } catch {
            model.notice = VoiceProblem.describing(error).message()
            return false
        }
        session = current
        var observers: [Task<Void, Never>] = []
        if let agentTest, let observed {
            let timing = await current.subscribeTiming()
            observers.append(Task { for await event in observed { await agentTest.event(event) } })
            observers.append(Task { for await event in timing { await agentTest.timing(event) } })
        }
        defer { observers.forEach { $0.cancel() } }
        await current.start()
        started = true
        let watch = Task { () -> AgentState? in
            for await event in stream {
                if case .stateChanged(let state) = event {
                    stateChanged(state)
                    if state == .idle || state == .error { return state }
                }
            }
            return nil
        }
        var success = false
        if !stopping {
            switch trigger {
            case .listen:
                let completion = await TurnCompletion(session: current)
                guard !stopping else { break }
                await current.beginListening()
                switch await watch.value {
                case .idle: success = await completion.succeeded()
                case .error: model.notice = appText("Não foi possível concluir o comando de voz.", "Couldn't complete the voice command.")
                default: break
                }
            case .text(let text):
                let now = Date()
                success = await TurnCompletion.run(Transcript(id: UUID(), text: text, isFinal: true,
                    locale: SpeechLanguage.currentLocale(), startedAt: now, updatedAt: now, providerID: "keyboard"), using: current)
            case .calculator(let command):
                calculatorResult = await assembly.runCalculatorResult(using: current, command: command)
                success = calculatorResult == .succeeded
            }
        }
        await interruption?.value
        watch.cancel()
        _ = await watch.value
        await current.stop()
        if !observers.isEmpty {
            // Let the observers drain what the session already published before they are cancelled.
            try? await Task.sleep(for: .milliseconds(200))
        }
        if stopping { calculatorResult = .actionDidNotRun }
        return success && !stopping
    }

    private static let factories = PlatformProviderFactories(
        makeJev: { entry, key, transport in
            var config = JevDecisionProvider.Configuration(id: entry.id, model: entry.model, apiKey: key)
            config.displayName = entry.displayName ?? config.displayName
            config.baseURL = entry.baseURL ?? config.baseURL
            config.timeout = entry.limits?.timeoutDuration ?? config.timeout
            config.limits.maxQuestions = entry.limits?.maxQuestions ?? config.limits.maxQuestions
            config.limits.contextTokens = entry.limits?.contextTokens ?? config.limits.contextTokens
            config.capabilities.formIntersection(entry.capabilities)
            return JevDecisionProvider(configuration: config, transport: transport)
        },
        makeGeminiDecision: { entry, key, transport in
            var config = GeminiDecisionProvider.Configuration(id: entry.id, model: entry.model, apiKey: key)
            config.displayName = entry.displayName ?? config.displayName
            config.baseURL = entry.baseURL ?? config.baseURL
            config.timeout = entry.limits?.timeoutDuration ?? config.timeout
            config.limits.maxQuestions = entry.limits?.maxQuestions ?? config.limits.maxQuestions
            config.limits.contextTokens = entry.limits?.contextTokens ?? config.limits.contextTokens
            config.capabilities.formIntersection(entry.capabilities)
            return GeminiDecisionProvider(configuration: config, transport: transport)
        },
        makeAppleSpeech: { AppleSpeechProvider(id: $0.id) },
        makeAppleTextToSpeech: { AppleTextToSpeechProvider(id: $0.id) })

    /// Opens a MiniCPM-o 5.5 full-duplex session. Desktop work still runs on the local coordinator.
    private func startMiniCPM(settings: MiniCPMRealtimeSettings, holdToTalk: Bool) {
        guard let ticket = invocationGate.begin() else {
            if holdToTalk { hold.closed() }
            return
        }
        minicpmLive = true
        invocationPreparing = true
        Task { [self] in
            defer {
                invocationPreparing = false
                invocationGate.finish(ticket)
                if holdToTalk { hold.closed() }
            }
            if let missing = await model.missingPermission(voice: true) {
                minicpmLive = false
                model.notice = VoiceProblem.permissionMissing(missing).message()
                return
            }
            if settings.mode == .omni {
                await model.refreshPermissions()
                if model.state.permissionStatuses[.screenRecording] != .granted {
                    minicpmLive = false
                    model.notice = appText("O modo omni precisa da gravação de tela.",
                                           "Omni mode needs Screen Recording.",
                                           chinese: "全模态模式需要屏幕录制权限。")
                    return
                }
            }
            do {
                guard let key = try await secretStore.secret(for: MiniCPMRealtimeSettings.secretRef) else {
                    minicpmLive = false
                    model.notice = appText("Falta a chave do MiniCPM-o 5.5.",
                                           "The MiniCPM-o 5.5 API key is missing.",
                                           chinese: "缺少 MiniCPM-o 5.5 的 API 密钥。")
                    return
                }
                let events = EventBus()
                let router = await makeRouter()
                let silent = MiniCPMSpeechPolicy.sessionSilentMode(
                    existingSilent: model.silent, generateAudio: settings.generateAudio)
                // Same hand-off as a shortcut request: the wake microphone closes so MiniCPM
                // is the only capture while it listens and plays.
                wake?.requestStarted(opensMicrophone: true)
                requestMade = false
                let current = try assembly.makeSession(
                    router: router, speech: AppleSpeechProvider(),
                    synthesis: AppleTextToSpeechProvider(), silent: silent, events: events)
                await current.start(monitorVoice: false)
                session = current
                let locale: String
                switch model.state.locale {
                case .zhHans: locale = "zh-CN"
                case .ptBR: locale = "pt-BR"
                case .en: locale = "en-US"
                }
                let tools = MiniCPMDesktopToolExecutor(
                    log: { ShortcutTrace.log($0) },
                    runRequest: { [assembly, weak self] request in
                    let transcript = MiniCPMDesktopTools.addressedTranscript(request: request, locale: locale)
                    let before = Set(await assembly.journal.entries().map(\.id))
                    await current.runTurn(transcript: transcript)
                    let added = await assembly.journal.entries().filter { !before.contains($0.id) }
                    let succeeded = added.filter { $0.outcome == .success }
                    ShortcutTrace.log("minicpm tool journal=\(added.count) succeeded=\(succeeded.count)")
                    if succeeded.isEmpty {
                        return #"{"status":"ok","message":"no desktop action ran"}"#
                    }
                    await MainActor.run { self?.requestMade = true }
                    let summary = succeeded.map(\.redactedSummary).joined(separator: "; ")
                    let payload: [String: String] = ["status": "done", "result": summary]
                    if let data = try? JSONSerialization.data(withJSONObject: payload),
                       let text = String(data: data, encoding: .utf8) {
                        return text
                    }
                    return #"{"status":"done"}"#
                })
                let realtime = MiniCPMRealtimeSession(
                    settings: settings,
                    apiKey: key,
                    dependencies: .init(
                        audioInput: assembly.listening.requests,
                        audioOutput: assembly.speakers,
                        screen: settings.mode == .omni ? assembly.screen : nil,
                        tools: tools,
                        overlay: assembly.overlay
                    ),
                    locale: locale
                )
                minicpmSession = realtime
                try await realtime.start()
                ShortcutTrace.log("minicpm started mode=\(settings.mode.rawValue)")
            } catch {
                ShortcutTrace.log("minicpm start failed", level: .error)
                await stopMiniCPM()
                model.notice = appText("Não foi possível iniciar o MiniCPM-o 5.5.",
                                       "Couldn't start MiniCPM-o 5.5.",
                                       chinese: "无法启动 MiniCPM-o 5.5。")
            }
        }
    }

    private func stopMiniCPM() async {
        minicpmLive = false
        let realtime = minicpmSession
        minicpmSession = nil
        await realtime?.stop()
        if let current = session {
            await current.stop()
            session = nil
        }
        await assembly.overlay.hide()
        stateChanged(.idle)
        wake?.requestEnded(madeRequest: requestMade)
        ShortcutTrace.log("minicpm stopped")
    }
}
