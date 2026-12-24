import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesMac

/// From the sound to the action, with the app's own pieces: microphone pipeline, Parakeet session, held panel, session,
/// router and safety gate. Simulated: the sound (a tone for each word), what the recognizer reads of it, the screen, and
/// a text model that takes 0.9 s to answer.
///
/// The sound plays in real time, since the panel's own waits do. What a scenario needs to have happened before the
/// person goes on, or lets go (a draft asked for, a step run), is waited for with silence going in: a loaded machine
/// makes the wait longer, never the outcome different. The checks are about what ran and in what order, never about how
/// long it took; `VERSAILLES_TIMINGS=1` prints that.
@Suite("Draft at the pause, from the sound to the action", .serialized, .timeLimit(.minutes(3)))
@MainActor
struct SpokenDraftTests {
    private static let request = "organiza os próximos compromissos"

    // MARK: The scenarios

    @Test func theDraftStartsAtThePauseAndIsTheTurnsPlan() async throws {
        let run = try await say([.init(Self.request)], release: 0.5, once: .asked(1)) { _ in "click @organizar\ndone\n" }
        #expect(run.executed == ["click organizar"])
        #expect(run.log.contains { $0.hasPrefix("speculation started draft=1") }, "\(run.log)")
        #expect(run.log.contains { $0.hasPrefix("speculation reused") }, "\(run.log)")
        #expect(run.asked.count == 1, "one call for the whole request")
        #expect(run.firstCallBeforeRelease)
    }

    /// "arquiva a… fatura de dezembro": the hesitation is a pause too, and its draft must come to nothing.
    @Test func halfASentenceNeverActs() async throws {
        let run = try await say(
            [.init("arquiva a"), .init("fatura de dezembro", after: 0.6, once: .asked(1))], release: 0.5, once: .asked(2)
        ) {
            $0.contains("fatura de dezembro") ? "click @arquivar\ndone\n" : "click @enviar\ndone\n"
        }
        #expect(run.executed == ["click arquivar"], "\(run.log)")
        #expect(run.asked.last?.contains("fatura de dezembro") == true)
        #expect(run.log.last { $0.contains("reused") || $0.contains("skipped") } != nil)
    }

    /// The opening runs while the key is held; the deletion is asked about, and the person said no.
    @Test func theFirstPartActsAndTheSecondGoesThroughTheGate() async throws {
        let run = try await say(
            [.init("abre o Notas"), .init("e apaga a última", after: 0.8, once: .steps(1))], release: 0.5
        ) { _ in "click @apagar\ndone\n" }
        #expect(run.executed == ["open Notas"], "\(run.log)")
        #expect(run.actedBeforeRelease)
        #expect(run.judged.last == "click apagar", "the deletion reached the safety gate: \(run.judged)")
        #expect(run.confirmations == 1)
    }

    /// The draft of what came before was already answered and waiting.
    @Test(arguments: ["não, espera", "deixa pra lá"])
    func takingItBackAfterThePauseActsOnNothing(words: String) async throws {
        let run = try await say(
            [.init(Self.request), .init(words, after: 1.3, once: .asked(1))], release: 0.5, once: .asked(2)
        ) {
            $0.contains(words) ? "done\n" : "click @organizar\ndone\n"
        }
        #expect(run.log.contains { $0.hasPrefix("speculation started draft=1") }, "\(run.log)")
        #expect(run.log.contains("speculation discarded reason=changed"), "\(run.log)")
        #expect(run.executed.isEmpty)
    }

    /// The recognizer writes a comma, so the request before "cancela" is a clause of its own: it must not start as a
    /// turn while the stop said right after it waits for its own pause.
    @Test func cancellingAfterThePauseActsOnNothing() async throws {
        let run = try await say(
            [.init(Self.request + ","), .init("cancela", after: 1.3, once: .asked(1))], release: 1.6,
            once: .stopHeard
        ) { _ in "click @organizar\ndone\n" }
        #expect(run.executed.isEmpty, "\(run.log)")
    }

    /// Too low to be a pause's end, or even speech: the final reads it all the same, and the draft goes.
    @Test func aLowNoAtTheEndDropsTheDraft() async throws {
        let run = try await say(
            [.init(Self.request), .init("não", after: 0.7, level: 90, once: .asked(1))], release: 0.5
        ) {
            $0.contains("compromissos não") ? "done\n" : "click @organizar\ndone\n"
        }
        #expect(run.log.contains { $0.hasPrefix("speculation started draft=1") }, "\(run.log)")
        #expect(!run.log.contains { $0.hasPrefix("speculation reused") }, "\(run.log)")
        #expect(run.executed.isEmpty)
    }

    /// Cmd+W is a local step: at the pause it would be gone before "não" is said.
    @Test func closingWaitsForTheReleaseAndIsTakenBack() async throws {
        let run = try await say([.init("fecha a aba,"), .init("não, cancela", after: 1.4)], release: 0.5) { _ in "done\n" }
        #expect(run.executed.isEmpty, "\(run.executed)")
        let kept = try await say([.init("fecha a aba")], release: 1.5) { _ in "done\n" }
        #expect(kept.executed == ["press cmd+w"])
        #expect(!kept.actedBeforeRelease)
        #expect(kept.asked.isEmpty, "still without a model")
    }

    /// A clause that runs while the key is held makes its own plan: the draft is for the final.
    @Test func aClauseTurnNeverActsWithTheDraft() async throws {
        let run = try await say(
            [.init(Self.request + ","), .init("abre o Notas", after: 1.3, once: .asked(1))], release: 1.5, once: .steps(2)
        ) { _ in "click @organizar\ndone\n" }
        #expect(run.executed == ["click organizar", "open Notas"], "\(run.log)")
        #expect(!run.log.contains { $0.hasPrefix("speculation reused") }, "\(run.log)")
        #expect(run.asked.count == 2)
    }

    @Test func atMostTwoDraftsWithThreePauses() async throws {
        let run = try await say(
            [.init(Self.request), .init("da semana", after: 0.7, once: .asked(1)),
             .init("por data", after: 0.7, once: .asked(2)), .init("no calendário", after: 0.7)],
            release: 0.5
        ) { $0.contains("no calendário") ? "click @organizar\ndone\n" : "click @enviar\ndone\n" }
        #expect(run.log.count { $0.hasPrefix("speculation started") } == 2, "\(run.log)")
        #expect(run.asked.count == 3, "two drafts and the final")
        #expect(run.executed == ["click organizar"])
    }

    // MARK: Saying it

    private struct Words {
        var text: String
        /// Seconds of silence before them.
        var after: Double
        /// Peak of the sound: 4600 is a normal voice, 30 the room.
        var level: Double
        /// What has happened by the time they are said.
        var cue: Cue?
        init(_ text: String, after: Double = 0.3, level: Double = 4_600, once cue: Cue? = nil) {
            self.text = text
            self.after = after
            self.level = level
            self.cue = cue
        }
    }

    /// Something the person waits for, silent, with the key held.
    private enum Cue {
        /// The text model was asked this many times.
        case asked(Int)
        /// This many steps ran.
        case steps(Int)
        /// The pill heard the stop.
        case stopHeard
    }

    private struct Run {
        var executed: [String]
        var judged: [String]
        var confirmations: Int
        var asked: [String]
        var log: [String]
        var firstCallBeforeRelease: Bool
        var actedBeforeRelease: Bool
    }

    /// Holds the shortcut, says `words`, keeps it down `release` seconds after the last one (and until `releaseCue`), lets
    /// go, and waits for the panel to close.
    private func say(
        _ words: [Words], release: Double, once releaseCue: Cue? = nil, answer: @escaping @Sendable (String) -> String
    ) async throws -> Run {
        let script = Script()
        let microphone = SpokenMicrophone()
        let model = SlowModel(answer: answer)
        let executor = RecordingExecutor(), log = Lines()
        let overlay = FakeOverlay(defaultConfirmationResponse: false)
        let gate = RecordingGate()
        let notes = InstalledApp(displayName: "Notas", bundleID: "com.apple.Notes", path: "/System/Applications/Notes.app")
        let fastPath = RoutingServices(registry: ProviderRegistry(), applications: InstalledAppsCatalog(initialApps: [notes])).fastPath
        var engine = TurnRouterEngine(fastPath: fastPath, generator: model, plannerSpeculationEnabled: true)
        engine.onSpeculation = { log.append($0.logLine) }
        let pipeline = VoicePipeline(dependencies: .init(
            audioInput: microphone, speechToText: SpokenRecognizer(script: script)))
        let session = SessionCoordinator(dependencies: .init(
            router: InvokedRouter(engine: engine), gate: gate, executor: executor, observer: StillScreen(),
            voice: pipeline, overlay: overlay, journal: ActionJournal(), eventBus: EventBus()))
        let panel = Panel(), pill = InvocationPanelModel()
        let controller = InvocationPanelController(
            model: pill,
            voice: CalledVoice(await InvocationVoiceAdapter(pipeline: pipeline), origin: .shortcut),
            coordinator: InvocationCoordinatorAdapter(session: session),
            idleTimeout: UnexercisedClocks.idleTimeout, watchdogSleep: UnexercisedClocks.watchdogSleep,
            present: {}, dismiss: { panel.isClosed = true }, announce: { _ in }, releaseFocus: {},
            frontmostApplication: { "com.apple.Notes" }, frontmostLimit: UnexercisedClocks.frontmostLimit)
        controller.configureLiveSpeech(fastPath: fastPath, applicationNames: { ["Notas"] })
        await controller.prepareVoice()
        controller.open(hold: true)
        await waitWhile { !controller.microphoneListeningForTesting }

        let clock = ContinuousClock()
        var next = clock.now, at = 0, lastWord = next
        /// One tenth of a second of sound, in real time.
        func push(_ level: Double) async throws {
            next = next.advanced(by: .milliseconds(100))
            try await clock.sleep(until: next)
            microphone.push(from: at, level: level)
            at += 1_600
        }
        func silence(_ seconds: Double, until cue: Cue?) async throws {
            for _ in 0..<Int((seconds * 10).rounded()) { try await push(30) }
            guard let cue else { return }
            try await waitWhile {
                let happened = switch cue {
                case let .asked(times): model.calls.count >= times
                case let .steps(count): await executor.steps.count >= count
                case .stopHeard: pill.announcement == appText("Parei", "Stopped", chinese: "已停止")
                }
                if !happened { try await push(30) }
                return !happened
            }
        }
        for part in words {
            try await silence(part.after, until: part.cue)
            for word in part.text.split(separator: " ") {
                script.add(.init(text: String(word), end: at + 4_800))
                for _ in 0..<3 { try await push(part.level) }
            }
            lastWord = clock.now
        }
        try await silence(release, until: releaseCue)
        let released = clock.now
        controller.endHold(.talk)
        await waitWhile { !panel.isClosed }
        await session.stop()

        let steps = await executor.steps
        if ProcessInfo.processInfo.environment["VERSAILLES_TIMINGS"] != nil {
            let first = steps.first.map { "\(Int(lastWord.duration(to: $0.at) / .milliseconds(1)))" } ?? "-"
            print("TIMING", words.map(\.text).joined(separator: " … "), "| last word to first step ms:", first,
                  "| calls ms:", model.calls.map { Int(lastWord.duration(to: $0.at) / .milliseconds(1)) },
                  "| steps:", steps.map(\.name), "|", log.all)
        }
        return Run(
            executed: steps.map(\.name), judged: await gate.steps, confirmations: await gate.confirmations,
            asked: model.calls.map(\.prompt), log: log.all,
            firstCallBeforeRelease: model.calls.first.map { $0.at < released } ?? false,
            actedBeforeRelease: steps.first.map { $0.at < released } ?? false)
    }

    @MainActor private final class Panel { var isClosed = false }
}

// MARK: - What is simulated

/// The words said so far, and where in the sound each one ends.
private final class Script: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [SpokenRecognizer.Word] = []
    var words: [SpokenRecognizer.Word] { lock.withLock { stored } }
    func add(_ word: SpokenRecognizer.Word) { lock.withLock { stored.append(word) } }
}

/// A tone while a word is said, near silence otherwise.
private final class SpokenMicrophone: AudioInput, @unchecked Sendable {
    private let lock = NSLock()
    private var open: AsyncThrowingStream<AudioChunk, Error>.Continuation?
    private var format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)

    var level: AsyncStream<Float> { AsyncStream { $0.yield(0.1) } }

    func start(_ config: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> {
        let (stream, continuation) = AsyncThrowingStream<AudioChunk, Error>.makeStream()
        lock.withLock { open = continuation }
        return stream
    }

    func stop() async { lock.withLock { open.take() }?.finish() }

    func push(from start: Int, level: Double) {
        let samples = (start..<start + 1_600).map { Int16(level * sin(Double($0) * 2 * .pi * 220 / 16_000)) }
        let chunk = AudioChunk(format: format, data: samples.withUnsafeBytes { Data($0) }, hostTimeNanos: UInt64(start) * 62_500)
        lock.withLock { open }?.yield(chunk)
    }
}

/// The real Parakeet session over a transcriber that reads the words whose sound it was given, in 60 ms, and ends them
/// with a full stop, as Parakeet does.
private struct SpokenRecognizer: SpeechToTextProvider, ParakeetTranscribing {
    struct Word: Sendable {
        var text: String
        var end: Int
    }

    let id = ProviderID(rawValue: "spoken")
    let kind = ProviderKind.speechToText
    let displayName = "Spoken"
    let capabilities: Set<Capability> = []
    let script: Script

    func supportedLocales() async -> [String] { ["pt-BR"] }

    func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
        // A clock that stands still: what a transcription took never puts off the next one, so a loaded machine reads the
        // same partials.
        ParakeetSpeechSession(locale: locale, format: format, providerID: "parakeet-local", inference: self,
                              partials: .standard, clock: RecordingClock())
    }

    func transcribe(_ samples: [Float]) async throws -> (text: String, confidence: Double?) {
        try await Task.sleep(for: .milliseconds(60))
        let text = script.words.filter { $0.end <= samples.count }.map(\.text).joined(separator: " ")
        guard !text.isEmpty else { return ("", nil) }
        let bare = text.hasSuffix(",") ? String(text.dropLast()) : text
        return (bare.prefix(1).uppercased() + bare.dropFirst() + ".", 0.9)
    }
}

/// Answers 0.9 s after it was asked.
private final class SlowModel: GeneratorProvider, @unchecked Sendable {
    let id = ProviderID(rawValue: "slow-model")
    let kind = ProviderKind.generator
    let displayName = "Slow"
    let capabilities: Set<Capability> = [.textInput, .textGeneration, .streamingOutput]
    private let answer: @Sendable (String) -> String
    private let lock = NSLock()
    private var stored: [(prompt: String, at: ContinuousClock.Instant)] = []

    init(answer: @escaping @Sendable (String) -> String) { self.answer = answer }

    var calls: [(prompt: String, at: ContinuousClock.Instant)] { lock.withLock { stored } }

    func generate(_ request: GenerationRequest) -> AsyncThrowingStream<GenerationEvent, Error> {
        let prompt = request.messages.flatMap(\.content)
            .compactMap { if case let .text(text) = $0 { text } else { nil } }.joined(separator: "\n")
        lock.withLock { stored.append((prompt, .now)) }
        let text = answer(prompt)
        return AsyncThrowingStream { continuation in
            let task = Task {
                try await Task.sleep(for: .milliseconds(900))
                continuation.yield(.textDelta(text))
                continuation.yield(.finished(GenerationUsage(model: "slow", total: .zero)))
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

private struct StillScreen: Observer {
    private static let app = AppRef(bundleID: "com.example.agenda", name: "Agenda", pid: 42)

    private static func button(_ id: String, _ label: String, y: Double) -> ScreenElement {
        ScreenElement(
            id: ElementID(rawValue: id), role: .button, rawRole: "AXButton", title: label, label: label,
            frame: Rect(x: 100, y: y, width: 80, height: 32), isEnabled: true, isFocused: false, actions: ["AXPress"],
            depth: 1, app: app)
    }

    func currentObservation() async throws -> ObservationUpdate {
        ObservationUpdate(snapshot: AccessibilitySnapshot(
            app: Self.app, windowTitle: "Agenda",
            elements: [Self.button("organizar", "Organizar", y: 100), Self.button("arquivar", "Arquivar", y: 200),
                       Self.button("enviar", "Atualizar", y: 300), Self.button("apagar", "Apagar permanentemente", y: 400)],
            capturedAt: Date()), generation: 1)
    }

    func reobserve(after action: Action) async throws -> ObservationUpdate { try await currentObservation() }
}

/// What the action is, in two words.
private func name(of action: Action) -> String {
    switch action {
    case let .click(.element(id), _, _): "click \(id.rawValue)"
    case let .openApplication(name): "open \(name)"
    default: (try? action.line) ?? "?"
    }
}

private actor RecordingExecutor: StepExecutor {
    private(set) var steps: [(name: String, at: ContinuousClock.Instant)] = []

    func executeStep(_ step: ActionStep, approvedTarget: ScreenElement?) async -> ActionExecutionResult {
        steps.append((name(of: step.action), .now))
        return ActionExecutionResult(step: step, outcome: .success, duration: .zero)
    }
    func resetInterruptState() async {}
    nonisolated func stopMonitoring() {}
}

/// The app's own gate, with what it was asked and how often it wanted the person's word.
private actor RecordingGate: StepGate {
    private let base = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())
    private(set) var steps: [String] = []
    private(set) var confirmations = 0

    func evaluate(step: ActionStep, context: StepGateContext) async -> StepGateDecision {
        steps.append(name(of: step.action))
        let decision = await base.evaluate(step: step, context: context)
        if case .confirm = decision { confirmations += 1 }
        return decision
    }
}

private final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []
    var all: [String] { lock.withLock { stored } }
    func append(_ line: String) { lock.withLock { stored.append(line) } }
}
