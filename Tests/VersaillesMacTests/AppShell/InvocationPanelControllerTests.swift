import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesMac

private actor InvocationVoiceFake: InvocationVoiceControlling {
    nonisolated let events: AsyncStream<VoiceEvent>
    private let continuation: AsyncStream<VoiceEvent>.Continuation
    nonisolated let errors = AsyncStream<VersaillesError> { _ in }
    nonisolated let level = AsyncStream<Float> { _ in }
    private(set) var starts = 0
    private(set) var stops = 0
    private(set) var eventsTerminated = false

    init() {
        (events, continuation) = AsyncStream.makeStream(of: VoiceEvent.self)
        continuation.onTermination = { [weak self] _ in
            Task { await self?.markEventsTerminated() }
        }
    }

    func startListening(locale: String, format: AudioFormat) async throws { starts += 1 }
    func stopListening() async { stops += 1 }
    nonisolated func emit(_ event: VoiceEvent) { continuation.yield(event) }
    private func markEventsTerminated() { eventsTerminated = true }
}

private actor InvocationCoordinatorFake: InvocationTurnCoordinating {
    private(set) var transcripts: [Transcript] = []
    /// Per turn: the app a live-speech new note was created in, as passed to the final turn.
    private(set) var createdItems: [String?] = []
    private(set) var interruptions = 0
    private(set) var interruptSources: [InterruptSource] = []

    func runTurn(transcript: Transcript) async {
        transcripts.append(transcript)
        createdItems.append(nil)
    }

    func runTurn(transcript: Transcript, createdItemApplication: AppRef?) async {
        transcripts.append(transcript)
        createdItems.append(createdItemApplication?.bundleID)
    }
    func interrupt() async { interruptions += 1 }
    func interrupt(source: InterruptSource) async {
        interruptions += 1
        interruptSources.append(source)
    }
}

@Suite(.timeLimit(.minutes(3))) @MainActor
struct InvocationPanelControllerTests {
    @Test func realPipelineTypingWinsBeforeCoordinatorCanReceiveVoice() async throws {
        let microphone = FakeAudioInput()
        let speech = FakeSpeechToText()
        let pipeline = VoicePipeline(dependencies: .init(audioInput: microphone, speechToText: speech))
        let session = SessionCoordinator(dependencies: .init(
            router: await RoutingServices(registry: ProviderRegistry()).makeRouter(),
            gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()), executor: ActionExecutor(
                input: FakeInputDriver(), applications: FakeApplicationController(),
                accessibility: FakeAccessibilityReader()),
            observer: InvocationObserverFake(), voice: pipeline, overlay: FakeOverlay(),
            journal: ActionJournal(), eventBus: EventBus()))
        await session.start()
        let model = InvocationPanelModel()
        let controller = InvocationPanelController(
            model: model, voice: await InvocationVoiceAdapter(pipeline: pipeline),
            coordinator: InvocationCoordinatorAdapter(session: session),
            idleTimeout: UnexercisedClocks.idleTimeout, watchdogSleep: UnexercisedClocks.watchdogSleep,
            present: {}, dismiss: {}, announce: { _ in })
        controller.open()
        await waitWhile(every: .milliseconds(1)) { await !pipeline.isListeningNow }
        #expect(await pipeline.isListeningNow)
        #expect(microphone.recordedConfigurations().count == 1)
        model.draft = "abre o Finder"
        await controller.shutdown()
        await session.stop()
        #expect(await session.state == AgentState.idle)
        #expect(await session.invocationVoicePipeline?.isListeningNow == false)
        #expect(microphone.stopCount() == 1)
    }

    @Test func realPipelineVoiceReachesBothPanelAndCoordinator() async throws {
        let pipeline = VoicePipeline(dependencies: .init(
            audioInput: FakeAudioInput(), speechToText: FakeSpeechToText()))
        let apps = FakeApplicationController()
        let catalog = InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Calculator", bundleID: "com.apple.calculator", path: "/Applications/Calculator.app")
        ])
        let events = EventBus()
        let eventStream = await events.subscribe()
        let failures = Task { () -> [String] in
            var result: [String] = []
            for await event in eventStream {
                if case let .failure(error) = event { result.append(String(describing: error)) }
            }
            return result
        }
        let session = SessionCoordinator(dependencies: .init(
            router: await RoutingServices(registry: ProviderRegistry(), applications: catalog).makeRouter(),
            gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()), executor: ActionExecutor(
                input: FakeInputDriver(), applications: apps,
                accessibility: FakeAccessibilityReader(), applicationResolver: catalog),
            observer: ScreenObserver(accessibilityReader: FakeAccessibilityReader(snapshots: [
                AccessibilitySnapshot(app: AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 1),
                                      elements: [], capturedAt: Date())
            ]), screenSource: FakeScreenSource()),
            voice: pipeline, overlay: FakeOverlay(),
            journal: ActionJournal(), eventBus: events), applicationResolver: catalog)
        let model = InvocationPanelModel()
        let controller = InvocationPanelController(
            model: model, voice: await InvocationVoiceAdapter(pipeline: pipeline),
            coordinator: InvocationCoordinatorAdapter(session: session),
            idleTimeout: UnexercisedClocks.idleTimeout, watchdogSleep: UnexercisedClocks.watchdogSleep,
            present: {}, dismiss: {}, announce: { _ in })
        await controller.prepareVoice()
        controller.open()
        await pipeline.emitForInvocationTest(.userSpeechStarted)
        await waitWhile(every: .milliseconds(1)) { model.phase != .listening }
        #expect(model.phase == .listening)
        await pipeline.emitForInvocationTest(.transcript(transcript()))
        await pipeline.emitForInvocationTest(.endpointReached)
        await waitWhile(every: .milliseconds(10)) {
            let state = await session.state
            return state != .idle && state != .error
        }
        await waitWhile(every: .milliseconds(5)) { model.phase != .hidden }
        let finalState = await session.state
        failures.cancel()
        let failureDescriptions = await failures.value
        #expect(failureDescriptions.isEmpty)
        #expect(finalState == .idle)
        #expect(model.phase == .hidden)
        #expect(apps.recordedOpenedApplications() == ["com.apple.calculator"])
        await session.stop()
    }

    @Test func heldApplePartialsOpenTheAppBeforeReleaseAndQueueTheRest() async throws {
        let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
        let pipeline = VoicePipeline(dependencies: .init(
            audioInput: FakeAudioInput(chunks: [AudioChunk(format: format, data: Data(repeating: 1, count: 320), hostTimeNanos: 1)]),
            speechToText: FakeSpeechToText()))
        let apps = FakeApplicationController()
        let catalog = InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Notas", bundleID: "com.apple.Notes", path: "/System/Applications/Notes.app")
        ])
        let session = SessionCoordinator(dependencies: .init(
            router: await RoutingServices(registry: ProviderRegistry(), applications: catalog).makeRouter(),
            gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()), executor: ActionExecutor(
                input: FakeInputDriver(), applications: apps,
                accessibility: FakeAccessibilityReader(), applicationResolver: catalog),
            observer: ScreenObserver(accessibilityReader: FakeAccessibilityReader(snapshots: [
                AccessibilitySnapshot(app: AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: 1),
                                      elements: [], capturedAt: Date())
            ]), screenSource: FakeScreenSource()),
            voice: pipeline, overlay: FakeOverlay(), journal: ActionJournal(), eventBus: EventBus()),
            applicationResolver: catalog)
        let model = InvocationPanelModel()
        let controller = InvocationPanelController(
            model: model, voice: await InvocationVoiceAdapter(pipeline: pipeline),
            coordinator: InvocationCoordinatorAdapter(session: session),
            idleTimeout: UnexercisedClocks.idleTimeout, watchdogSleep: UnexercisedClocks.watchdogSleep,
            // The app in front is the test's, not the one somebody is using on this Mac.
            present: {}, dismiss: {}, announce: { _ in }, frontmostApplication: { "com.apple.finder" })
        controller.configureLiveSpeech(fastPath: RoutingServices(registry: ProviderRegistry(), applications: catalog).fastPath)
        controller.open(hold: true)
        await pipeline.emitForInvocationTest(.transcript(transcript("abre o Notas e cria uma nova nota", final: false)))
        await waitWhile(every: .milliseconds(5)) { apps.recordedOpenedApplications().isEmpty }
        #expect(controller.isHolding)
        #expect(apps.recordedOpenedApplications() == ["com.apple.Notes"])
        // The pill's line while the keys are down ("Abrindo Notas", then "Abri Notas") is checked in HeldPillTests
        // (`thePillStaysListeningThroughEveryActionUntilTheRelease`). Here it is not: the controller times its
        // clauses on the real clock, and on a stalled machine "open" and "new note" become ready together, so
        // the second line replaces the first before any test can read it.
        controller.endHold(.talk)
        await pipeline.emitForInvocationTest(.transcript(transcript("abre o Notas e cria uma nova nota")))
        await pipeline.emitForInvocationTest(.endpointReached)
        await waitWhile(every: .milliseconds(5)) { await session.state != .idle }
        #expect(apps.recordedOpenedApplications() == ["com.apple.Notes"], "the final must not reopen the app")
        await controller.shutdown()
        await session.stop()
    }

    /// The app in front, as the panel sees it (a test stands in for `NSWorkspace`).
    private final class FrontmostFake {
        var bundleID: String? = "com.apple.finder"
    }

    private func liveFixture(frontmostLimit: Duration) -> (InvocationPanelController, InvocationVoiceFake,
                                                          InvocationCoordinatorFake, FrontmostFake) {
        let voice = InvocationVoiceFake()
        let coordinator = InvocationCoordinatorFake()
        let front = FrontmostFake()
        let controller = InvocationPanelController(
            model: InvocationPanelModel(), voice: voice, coordinator: coordinator,
            idleTimeout: UnexercisedClocks.idleTimeout, watchdogSleep: UnexercisedClocks.watchdogSleep,
            present: {}, dismiss: {}, announce: { _ in },
            frontmostApplication: { front.bundleID }, frontmostLimit: frontmostLimit)
        let catalog = InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Notas", bundleID: "com.apple.Notes", path: "/System/Applications/Notes.app")
        ])
        controller.configureLiveSpeech(fastPath: RoutingServices(registry: ProviderRegistry(), applications: catalog).fastPath,
                                       applicationNames: { ["Notas"] })
        return (controller, voice, coordinator, front)
    }

    private func waitForTurns(_ count: Int, in coordinator: InvocationCoordinatorFake) async {
        await waitWhile { await coordinator.transcripts.count < count }
    }

    /// The person's request with Apple's real partials (see `LiveSpeechAppleFormatTests`): no comma between the
    /// commands. Notes opens while the keys are still down, the new note follows once Notes is in front, and
    /// the final carries only the list.
    @Test func heldRealApplePartialsOpenNotesAndCreateTheNoteBeforeRelease() async {
        let (controller, voice, coordinator, front) = liveFixture(frontmostLimit: UnexercisedClocks.frontmostLimit)
        controller.open(hold: true)
        for partial in ["Abre", "Abre as", "Abre as notas"] { voice.emit(.transcript(transcript(partial, final: false))) }
        await waitForTurns(1, in: coordinator)
        #expect(await coordinator.transcripts.map(\.text) == ["Abre as notas"])
        #expect(controller.isHolding)
        voice.emit(.transcript(transcript("Abre as notas cria uma nova nota e preencha", final: false)))
        try? await Task.sleep(for: .milliseconds(500))
        #expect(await coordinator.transcripts.count == 1, "Cmd+N must wait for Notes to be in front")
        front.bundleID = "com.apple.Notes"
        await waitForTurns(2, in: coordinator)
        #expect(await coordinator.transcripts.map(\.text) == ["Abre as notas", "cria uma nova nota"])
        #expect(controller.isHolding)
        controller.endHold(.talk)
        voice.emit(.transcript(transcript("Abre as notas, cria uma nova nota e preencha uma lista de compras com pão.")))
        voice.emit(.endpointReached)
        await waitForTurns(3, in: coordinator)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(await coordinator.transcripts.map(\.text)
                == ["Abre as notas", "cria uma nova nota", "e preencha uma lista de compras com pão."])
        // The final turn knows where the note was created, for the session's direct writing.
        #expect(await coordinator.createdItems == [nil, nil, "com.apple.Notes"])
        await controller.shutdown()
    }

    /// A new note with no text after it runs while the person speaks, but only once Notes is in front.
    @Test func aNewNoteSaidWhileHoldingWaitsForItsAppInFront() async {
        let (controller, voice, coordinator, front) = liveFixture(frontmostLimit: UnexercisedClocks.frontmostLimit)
        controller.open(hold: true)
        voice.emit(.transcript(transcript("Abre as notas cria uma nova nota e pesquisa", final: false)))
        await waitForTurns(1, in: coordinator)
        try? await Task.sleep(for: .milliseconds(500))
        #expect(await coordinator.transcripts.map(\.text) == ["Abre as notas"], "Cmd+N must wait for Notes in front")
        front.bundleID = "com.apple.Notes"
        await waitForTurns(2, in: coordinator)
        #expect(await coordinator.transcripts.map(\.text) == ["Abre as notas", "cria uma nova nota"])
        #expect(controller.isHolding)
        controller.endHold(.talk)
        voice.emit(.transcript(transcript("Abre as notas, cria uma nova nota e pesquisa gatos.")))
        voice.emit(.endpointReached)
        await waitForTurns(3, in: coordinator)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(await coordinator.transcripts.map(\.text) == ["Abre as notas", "cria uma nova nota", "e pesquisa gatos."])
        await controller.shutdown()
    }

    @Test func aNewNoteNeverGoesToAnAppThatIsNotInFront() async {
        let (controller, voice, coordinator, _) = liveFixture(frontmostLimit: .milliseconds(150))
        controller.open(hold: true)
        voice.emit(.transcript(transcript("Abre as notas cria uma nova nota e pesquisa", final: false)))
        await waitForTurns(1, in: coordinator)
        try? await Task.sleep(for: .milliseconds(400))
        #expect(await coordinator.transcripts.map(\.text) == ["Abre as notas"])
        controller.endHold(.talk)
        voice.emit(.transcript(transcript("Abre as notas cria uma nova nota e pesquisa gatos.")))
        voice.emit(.endpointReached)
        await waitForTurns(2, in: coordinator)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(await coordinator.transcripts.map(\.text)
                == ["Abre as notas", "cria uma nova nota e pesquisa gatos."])
        // No note was created while speaking: the final turn says none.
        #expect(await coordinator.createdItems == [nil, nil])
        await controller.shutdown()
    }

    @Test func aReleaseWhileWaitingForTheAppKeepsTheCreationInTheFinalTurn() async {
        let (controller, voice, coordinator, _) = liveFixture(frontmostLimit: .milliseconds(400))
        controller.open(hold: true)
        voice.emit(.transcript(transcript("Abre as notas cria uma nova nota e pesquisa", final: false)))
        await waitForTurns(1, in: coordinator)
        // The panel is now waiting for Notes to come to the front; the person lets go meanwhile.
        controller.endHold(.talk)
        voice.emit(.transcript(transcript("Abre as notas cria uma nova nota e pesquisa gatos.")))
        voice.emit(.endpointReached)
        await waitForTurns(2, in: coordinator)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(await coordinator.transcripts.map(\.text)
                == ["Abre as notas", "cria uma nova nota e pesquisa gatos."])
        await controller.shutdown()
    }

    @Test func parakeetStyleFinalIsSubmittedExactlyOnce() async {
        let (controller, _, voice, coordinator) = fixture()
        controller.configureLiveSpeech(fastPath: FastPathEngine())
        controller.open(hold: true)
        voice.emit(.transcript(transcript("abre o Notas e cria uma nova nota")))
        voice.emit(.endpointReached)
        controller.endHold(.talk)
        await waitWhile(every: .milliseconds(2)) { await coordinator.transcripts.count != 1 }
        try? await Task.sleep(for: .milliseconds(30))
        #expect(await coordinator.transcripts.map(\.text) == ["abre o Notas e cria uma nova nota"])
        await controller.shutdown()
    }

    @Test func resolvedCatalogReachesGateAndExecutorWithBundleIdentity() async throws {
        let catalog = InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Calculadora", bundleID: "com.apple.calculator", path: "/Applications/Calculator.app")
        ])
        let gate = ApplicationGateSpy()
        let apps = FakeApplicationController()
        let assembly = SessionAssembly(
            screen: FakeScreenSource(), accessibility: FakeAccessibilityReader(),
            input: FakeInputDriver(), applications: apps, microphone: FakeAudioInput(),
            speakers: FakeAudioOutput(), overlay: FakeOverlay(),
            installedApplications: catalog, confirmationPreferences: InMemoryConfirmationPreferencesStore(),
            mediaPlayback: FakeMediaPlayback())
        let session = SessionCoordinator(dependencies: .init(
            router: await RoutingServices(registry: ProviderRegistry(), applications: catalog).makeRouter(),
            gate: gate,
            executor: ActionExecutor(input: FakeInputDriver(), applications: apps,
                accessibility: FakeAccessibilityReader(), applicationResolver: catalog),
            observer: InvocationObserverFake(), voice: FakeInvocationVoice(),
            overlay: FakeOverlay(), journal: ActionJournal(), eventBus: EventBus()),
            applicationResolver: catalog)
        await session.start()
        let now = Date()
        await session.runTurn(transcript: Transcript(id: UUID(), text: "abre a Calculadora",
            isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "keyboard"))
        #expect(await gate.bundleIDs == ["com.apple.calculator"])
        #expect(apps.recordedOpenedApplications() == ["com.apple.calculator"])
        _ = assembly
        await session.stop()
    }

    private func transcript(_ text: String = "abre a Calculadora", final: Bool = true) -> Transcript {
        let now = Date()
        return Transcript(id: UUID(), text: text, isFinal: final, locale: "pt-BR",
                          startedAt: now, updatedAt: now, providerID: "test")
    }

    /// The idle timer runs on the real clock. Its default here is far past any test, so a test that does not
    /// pass its own never races it: on a stalled CI runner the 10 s used before fired mid-test and closed the
    /// panel (phase `.hidden`, no timer). `timeoutClosesAndStopsEverything` passes its own 1 ms.
    private func fixture(
        idleTimeout: Duration = .seconds(3_600), failureHold: Duration = .seconds(3)
    ) -> (InvocationPanelController, InvocationPanelModel, InvocationVoiceFake, InvocationCoordinatorFake) {
        let model = InvocationPanelModel()
        let voice = InvocationVoiceFake()
        let coordinator = InvocationCoordinatorFake()
        let controller = InvocationPanelController(
            model: model, voice: voice, coordinator: coordinator,
            idleTimeout: idleTimeout, failureHold: failureHold, watchdogSleep: UnexercisedClocks.watchdogSleep,
            present: {}, dismiss: {}, announce: { _ in })
        return (controller, model, voice, coordinator)
    }

    private func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }

    private func waitUntil(_ description: String, condition: () async -> Bool) async {
        await waitWhile(every: .milliseconds(1)) { await !condition() }
        #expect(await condition(), "still waiting for \(description) at the time limit")
    }

    @Test func shortcutOpensReadyAndStartsVoice() async {
        let (controller, model, voice, _) = fixture()
        controller.open()
        await waitUntil("microphone start") { await voice.starts == 1 }
        #expect(model.phase == .ready)
        #expect(model.mode == .unified)
        #expect(model.announcement == appText("Pronto. Fale ou digite.", "Ready. Speak or type.", chinese: "已就绪，请说话或输入文字。"))
        #expect(controller.hasIdleTimer)
        controller.cancel()
    }

    @Test func typingWinsAfterVoiceAndFinalTranscript() async {
        let (controller, model, voice, coordinator) = fixture()
        controller.open()
        await waitUntil("microphone start") { await voice.starts == 1 }
        voice.emit(.userSpeechStarted)
        await waitUntil("listening phase") { model.phase == .listening }
        voice.emit(.transcript(transcript()))
        await settle()
        controller.keyPressed()
        model.draft = "abre o Finder"
        voice.emit(.endpointReached)
        await waitUntil("voice event consumer termination") { await voice.eventsTerminated }
        #expect(model.phase == .typing)
        await waitUntil("microphone stop after typing") { await voice.stops == 1 }
        #expect(await coordinator.transcripts.isEmpty)
        // Words in the field: the idle timeout no longer runs, so it cannot throw them away (21/12/2026).
        #expect(!controller.hasIdleTimer)
        model.draft = ""
        #expect(controller.hasIdleTimer, "erased back to empty, the 10 s count is back")
        controller.cancel()
    }

    @Test func voiceSubmitsOnlyTheFinalTranscriptAtEndpoint() async {
        let (controller, model, voice, coordinator) = fixture()
        controller.open()
        voice.emit(.userSpeechStarted)
        voice.emit(.transcript(transcript()))
        voice.emit(.endpointReached)
        await waitUntil("panel to close after voice submission") { model.phase == .hidden }
        #expect(await coordinator.transcripts.map(\.text) == ["abre a Calculadora"])
        #expect(!controller.hasIdleTimer)
    }

    @Test func enterSubmitsTrimmedTextThroughTheSameCoordinator() async {
        let (controller, model, voice, coordinator) = fixture()
        controller.open(voiceSkippedInOnboarding: true)
        model.draft = "  abre o Finder\n"
        model.submit()
        await waitUntil("panel to close after text submission") { model.phase == .hidden }
        #expect(await voice.starts == 0)
        #expect(await coordinator.transcripts.map(\.text) == ["abre o Finder"])
        #expect(!controller.hasIdleTimer)
    }

    @Test func cancelWhileIdleMeansNoTimerMicrophoneOrSubmission() async {
        let (controller, model, voice, coordinator) = fixture()
        #expect(!controller.hasIdleTimer)
        #expect(await voice.starts == 0)
        controller.open()
        await waitUntil("microphone start") { await voice.starts == 1 }
        controller.cancel()
        await waitUntil("microphone stop after cancellation") { await voice.stops == 1 }
        #expect(model.phase == .hidden)
        #expect(!controller.hasIdleTimer)
        #expect(await coordinator.transcripts.isEmpty)
    }

    @Test func timeoutClosesAndStopsEverything() async {
        // Voice was open and nothing was heard: the pill says so for `failureHold`, then closes.
        let (controller, model, voice, coordinator) = fixture(idleTimeout: .milliseconds(1),
                                                              failureHold: .milliseconds(1))
        controller.open()
        await waitWhile(every: .milliseconds(2)) { model.phase != .hidden }
        #expect(model.phase == .hidden)
        #expect(!controller.hasIdleTimer)
        await waitWhile(every: .milliseconds(2)) { await voice.stops != 1 }
        #expect(await voice.stops == 1)
        #expect(await coordinator.transcripts.isEmpty)
    }

    @Test func reopeningStartsWithAnEmptyDraft() async {
        let (controller, model, _, _) = fixture()
        controller.open(voiceSkippedInOnboarding: true)
        model.draft = "comando antigo"
        controller.cancel()
        controller.open(voiceSkippedInOnboarding: true)
        #expect(model.draft.isEmpty)
        #expect(model.phase == .typing)
        controller.cancel()
    }

    @Test func microphoneFailureClosesAndReports() async {
        let model = InvocationPanelModel()
        var message: String?
        let controller = InvocationPanelController(
            model: model, voice: FailingInvocationVoice(), coordinator: InvocationCoordinatorFake(),
            idleTimeout: UnexercisedClocks.idleTimeout, failureHold: .milliseconds(1),
            watchdogSleep: UnexercisedClocks.watchdogSleep,
            present: {}, dismiss: {}, announce: { _ in }, onFailure: { message = $0 })
        controller.open()
        await waitUntil("microphone failure report") { message != nil }
        #expect(message == appText("Não foi possível abrir o microfone.", "Couldn't open the microphone."))
        await waitUntil("panel to close after microphone failure") { model.phase == .hidden }
    }

    @Test func speechAfterTypingCannotSubmitVoice() async {
        let (controller, model, voice, coordinator) = fixture()
        controller.open()
        await waitUntil("microphone start") { await voice.starts == 1 }
        model.draft = "abre o Finder"
        voice.emit(.userSpeechStarted)
        voice.emit(.transcript(transcript()))
        voice.emit(.endpointReached)
        await waitUntil("voice event consumer termination") { await voice.eventsTerminated }
        #expect(model.phase == .typing)
        #expect(await coordinator.transcripts.isEmpty)
        controller.cancel()
    }

    @Test func cancelDuringSubmissionInterruptsTheCoordinator() async {
        let (controller, model, voice, coordinator) = fixture()
        controller.open(voiceSkippedInOnboarding: true)
        model.draft = "abre o Finder"
        model.submit()
        controller.cancel()
        await waitUntil("coordinator interruption") { await coordinator.interruptions == 1 }
        #expect(await coordinator.interruptSources == [.escapeKey])
        #expect(model.phase == .hidden)
        #expect(!controller.hasIdleTimer)
        _ = voice
    }

    /// Field report, 21/12/2026: a tap on the shortcut during a request was logged as `source=escapeKey`.
    @Test func theShortcutDuringASubmissionInterruptsAsTheShortcut() async {
        let (controller, model, _, coordinator) = fixture()
        controller.open(voiceSkippedInOnboarding: true)
        model.draft = "abre o Finder"
        model.submit()
        controller.shortcutPressed()
        await waitUntil("coordinator interruption") { await coordinator.interruptions == 1 }
        #expect(await coordinator.interruptSources == [.shortcut])
        #expect(model.phase == .hidden)
    }

    @Test func escapeDuringASubmissionStillInterruptsAsEscape() async {
        let (controller, model, _, coordinator) = fixture()
        controller.open(voiceSkippedInOnboarding: true)
        model.draft = "abre o Finder"
        model.submit()
        controller.escapePressed()
        await waitUntil("coordinator interruption") { await coordinator.interruptions == 1 }
        #expect(await coordinator.interruptSources == [.escapeKey])
    }

    /// Field test 1.6, 21/12/2026: 3.0 s from the Enter to "thinking" once. The send now says how long the task
    /// took to start (the main thread) and how long the screen took to be given back.
    @Test func theSendSaysWhereItsTimeWent() {
        let entered = ContinuousClock.now
        let line = InvocationPanelController.submitTimingLine(
            entered: entered, started: entered.advanced(by: .milliseconds(3)),
            released: entered.advanced(by: .milliseconds(612)), front: "com.apple.Notes"
        )
        #expect(line == "submit: screen given back after=612 ms (task start 3 ms, release 609 ms) front=com.apple.Notes")
        let unknown = InvocationPanelController.submitTimingLine(
            entered: entered, started: entered, released: entered, front: nil
        )
        #expect(unknown == "submit: screen given back after=0 ms (task start 0 ms, release 0 ms) front=?")
    }

    @Test func onlyTheShortcutsOwnCloseReasonMapsToTheShortcut() {
        #expect(InvocationPanelController.interruptSource(closing: .closed(.interrupted)) == .shortcut)
        #expect(InvocationPanelController.interruptSource(closing: .closed(.escaped)) == .escapeKey)
        #expect(InvocationPanelController.interruptSource(closing: .closed(.timedOut)) == .escapeKey)
        #expect(InvocationPanelController.interruptSource(closing: nil) == .escapeKey)
    }
}

private actor ApplicationGateSpy: StepGate {
    private(set) var bundleIDs: [String?] = []
    func evaluate(step: ActionStep, context: StepGateContext) async -> StepGateDecision {
        bundleIDs.append(context.resolvedApplicationBundleID)
        return .allow
    }
}

private actor FakeInvocationVoice: VoiceIO {
    nonisolated let events = AsyncStream<VoiceEvent> { _ in }
    func startListening(locale: String, format: AudioFormat) async throws {}
    func stopListening() async {}
    func speak(_ text: String, voice: String?, locale: String) async throws {}
    func stopSpeaking() async {}
}

private actor FailingInvocationVoice: InvocationVoiceControlling {
    nonisolated let events = AsyncStream<VoiceEvent> { _ in }
    nonisolated let errors = AsyncStream<VersaillesError> { _ in }
    nonisolated let level = AsyncStream<Float> { _ in }
    func startListening(locale: String, format: AudioFormat) async throws {
        throw VersaillesError.providerUnavailable("microphone")
    }
    func stopListening() async {}
}

private struct InvocationObserverFake: Observer {
    func currentObservation() async throws -> ObservationUpdate {
        ObservationUpdate(snapshot: AccessibilitySnapshot(
            app: AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 1),
            elements: [], capturedAt: Date()))
    }

    func reobserve(after action: Action) async throws -> ObservationUpdate {
        try await currentObservation()
    }
}
