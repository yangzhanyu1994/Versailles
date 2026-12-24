import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders

/// Events emitted by ``VoicePipeline`` for the session coordinator and overlay.
public enum VoiceEvent: Hashable, Sendable {
    /// A volatile (partial) or final transcript update.
    case transcript(Transcript)
    /// The user started to speak: speech-level audio lasted at least
    /// ``VoiceEndpointingConfiguration/minimumSpeechDuration``, which most clicks
    /// and bumps are too short for (fast typing and long thuds can still pass).
    /// Published once per turn, before that turn's ``endpointReached``. Not to be
    /// confused with ``speechStarted(_:)``, which is the *assistant's* own speech
    /// (TTS).
    ///
    /// It is raised from the microphone signal. When silence ends the turn (not
    /// held to talk), what the microphone hears while the assistant speaks is held
    /// back (mostly the reply itself, wherever voice processing did not cancel it):
    /// it is raised then only after ``bargeInDetected``, the person talking over
    /// the reply. Held to talk, it is raised from everything the microphone hears.
    case userSpeechStarted
    /// The user finished speaking; the final transcript (if any) was delivered.
    case endpointReached
    /// The user barged in while the assistant was speaking.
    case bargeInDetected
    /// The assistant started speaking `text`.
    case speechStarted(String)
    /// The assistant finished speaking (normally or via cancellation).
    case speechFinished
}

protocol VoicePipelineClock: Sendable {
    var now: ContinuousClock.Instant { get }
    func sleep(for duration: Duration) async throws
}

private struct ContinuousVoicePipelineClock: VoicePipelineClock {
    private let clock = ContinuousClock()

    var now: ContinuousClock.Instant { clock.now }

    func sleep(for duration: Duration) async throws {
        try await Task.sleep(for: duration)
    }
}

/// Portable voice pipeline: microphone → STT with endpointing, and
/// TTS → speaker with barge-in.
///
/// Everything goes through the frozen contracts (`AudioInput`,
/// `SpeechToTextProvider`, `TextToSpeechProvider`, `AudioOutput`), so the
/// pipeline is testable with the fakes in `VersaillesTestSupport` and runs
/// unchanged on any platform.
///
/// ## Listening and endpointing
///
/// `start(locale:format:)` opens the microphone and one STT session, then
/// forwards every chunk to the session while publishing transcripts and the
/// input level. Endpointing combines the provider's own final transcripts
/// with measured RMS silence: the detector in `VoiceEndpointing` fires after
/// `configuration.silenceDuration` (700 ms by default) of sub-threshold
/// audio following *qualified* speech (at least
/// `configuration.minimumSpeechDuration` of speech-level audio, which raises
/// ``VoiceEvent/userSpeechStarted`` once), at which point the pipeline calls
/// `finishInput()` on the session and emits ``VoiceEvent/endpointReached``.
/// Audio that never qualifies, such as a soft word below that duration, never
/// endpoints. A provider-final transcript alone does not endpoint while the
/// user is still making sound.
///
/// Note on latency: every millisecond of `silenceDuration` is added to the
/// turn latency between the end of speech and the first action. The 600–800
/// ms band trades a little responsiveness for fewer mid-sentence cuts.
///
/// ## Barge-in and echo suppression
///
/// While TTS audio plays, the microphone keeps running (full duplex must be
/// enabled by the concrete `AudioInput` implementation). Energy arriving during
/// the first `echoSuppressionWindow` after playback starts is treated as echo of
/// the assistant's own voice and never barges in; it seeds an echo reference
/// (see ``BargeInGate``). After the window, if the input level stays above
/// `max(speechThreshold, bargeInEchoMargin × echo reference)` for
/// `bargeInMinimumSpeechDuration`, the pipeline stops playback immediately and
/// emits ``VoiceEvent/bargeInDetected``. The reference comes from the microphone
/// itself because the platform contract exposes no output level (see
///); on the Mac the voice is also played
/// through the microphone's own engine while it listens with voice processing,
/// so the system cancels the echo before it reaches this gate.
///
/// ## Microphone processing
///
/// Every `start` reads the person's choice ("Reduzir ruído") from
/// ``Dependencies/voiceInput``, which by default is the value saved in
/// `UserDefaults` (see ``VoiceInputSettings``), and opens the microphone with
/// the matching `voiceProcessing` flag. With it off, the default, nothing cancels the echo of the
/// assistant's own voice, so barge-in depends only on the level threshold and
/// the echo-suppression window above.
///
/// ## Lifecycle
///
/// `start`, `stop` and `cancel` are idempotent and safe to call concurrently
/// from several tasks: the pipeline is an `actor`, repeated calls are no-ops,
/// and after `stop()` the microphone is closed and no further chunks reach
/// the STT session.
public actor VoicePipeline {
    /// Inputs the pipeline needs, grouped for a single initializer.
    public struct Dependencies: Sendable {
        public var audioInput: any AudioInput
        public var speechToText: any SpeechToTextProvider
        public var textToSpeech: (any TextToSpeechProvider)?
        public var audioOutput: (any AudioOutput)?
        /// The person's microphone choice ("Reduzir ruído"). Called at every `start`, so a
        /// change in Ajustes applies to the next listening session without rebuilding the
        /// pipeline. The default reads what the person saved, see ``VoiceInputSettings/load(from:)``,
        /// so the app needs no wiring: Ajustes only has to write the key. Tests pass a closure.
        public var voiceInput: @Sendable () -> VoiceInputSettings
        /// Now, on the clock of `AudioChunk.hostTimeNanos`. Nil: the end of the last audio heard.
        public var hostTime: (@Sendable () -> UInt64)?
        /// When the shortcut came up, on the same clock. Nil: when ``VoicePipeline/finishUtterance()`` is called.
        public var releasedAt: (@Sendable () -> UInt64?)?
        /// How loud the voice of a request said with the shortcut held was, once it became words (``HeldVoiceLevel``).
        public var voiceHeard: (@Sendable (Float) -> Void)?

        public init(
            audioInput: any AudioInput,
            speechToText: any SpeechToTextProvider,
            textToSpeech: (any TextToSpeechProvider)? = nil,
            audioOutput: (any AudioOutput)? = nil,
            voiceInput: @escaping @Sendable () -> VoiceInputSettings = { VoiceInputSettings.load() },
            hostTime: (@Sendable () -> UInt64)? = nil,
            releasedAt: (@Sendable () -> UInt64?)? = nil,
            voiceHeard: (@Sendable (Float) -> Void)? = nil
        ) {
            self.voiceHeard = voiceHeard
            self.releasedAt = releasedAt
            self.hostTime = hostTime
            self.audioInput = audioInput
            self.speechToText = speechToText
            self.textToSpeech = textToSpeech
            self.audioOutput = audioOutput
            self.voiceInput = voiceInput
        }
    }

    private let dependencies: Dependencies
    private let configuration: VoiceEndpointingConfiguration
    private let eventsContinuation: AsyncStream<VoiceEvent>.Continuation
    private let levelContinuation: AsyncStream<Float>.Continuation
    private let errorsContinuation: AsyncStream<VersaillesError>.Continuation

    /// Transcript/endpoint/barge-in events, in emission order.
    public let events: AsyncStream<VoiceEvent>
    /// Live microphone RMS level (0…1) for the overlay animation.
    public let level: AsyncStream<Float>
    /// Errors raised during listening (STT/audio stream failures or failed
    /// `append`/`finishInput`). Fatal listening errors are emitted only after
    /// listening has returned to `isListeningNow == false` with the microphone
    /// stopped and the session cancelled.
    ///
    /// Kept as a separate stream rather than a new `VoiceEvent` case to avoid
    /// breaking exhaustive switches in `SessionCoordinator` (owned outside
    /// `Voice/`).
    public let errors: AsyncStream<VersaillesError>

    private var session: (any SpeechToTextSession)?
    private var listenTask: Task<Void, Never>?
    private var levelTask: Task<Void, Never>?
    private var speechTask: Task<Void, Never>?
    private var isListening = false
    private var startingListenToken: UInt64?
    private var listenGeneration: UInt64 = 0
    private var isSpeaking = false
    private var isMuted = false
    private var speechGeneration: UInt64 = 0
    private var detector = VoiceEndpointingDetector()
    private var heldVoice = HeldVoiceLevel()
    private var words = WordsEndpoint(marksPauses: false)
    /// `userSpeechStarted` went out for this utterance.
    private var speechAnnounced = false
    /// Echo versus person while the assistant speaks (#29). Active exactly while `isSpeaking`.
    private var bargeIn = BargeInGate()
    /// Barge-ins so far: the listening loop tells a reply the person talked over from one that ended.
    private var bargeIns: UInt64 = 0
    /// How much of what the microphone heard while a reply played is handed on at a barge-in: the
    /// person's first words, which came before the gate could decide (``ReplyHeldAudio``).
    static let heldAudioBeforeBargeIn: Duration = .milliseconds(400)
    private let clock: any VoicePipelineClock
    /// Hold to talk: silence does not end the utterance, `finishUtterance()` does.
    private var manualEndpointing = false
    /// The listening generation `finishUtterance()` asked to end.
    private var finishingGeneration: UInt64?
    private var voiceAtTheRelease = VoiceAtTheRelease()
    /// Where the audio reaches what was said as the shortcut came up. A pause before that ends nothing.
    private var releaseReached: UInt64 = 0
    /// The shortcut came up with the person maybe still talking: nothing heard after this moment counts.
    private var releaseEnds: UInt64?
    /// Closes the microphone then, if they did not pause before.
    private var releaseTask: Task<Void, Never>?
    private var lastHeard: UInt64 = 0

    /// `configuration` defaults to ``VoiceEndpointingConfiguration/load(from:)``: the defaults,
    /// unless a measurement override was saved (#28).
    public init(
        dependencies: Dependencies,
        configuration: VoiceEndpointingConfiguration = .load()
    ) {
        // A remote recognizer has to receive the tail and return a final frame.
        // PendingTranscripts wakes immediately on a final, even with a longer deadline.
        var settings = configuration
        if dependencies.speechToText is DoubaoASR {
            settings.finalDrainTimeout = max(settings.finalDrainTimeout, .seconds(3))
        }
        self.init(
            dependencies: dependencies,
            configuration: settings,
            clock: ContinuousVoicePipelineClock()
        )
    }

    init(
        dependencies: Dependencies,
        configuration: VoiceEndpointingConfiguration,
        clock: any VoicePipelineClock
    ) {
        self.dependencies = dependencies
        self.configuration = configuration
        self.clock = clock
        self.detector = VoiceEndpointingDetector(configuration: configuration)
        self.bargeIn = BargeInGate(configuration: configuration)
        let (events, eventsContinuation) = AsyncStream<VoiceEvent>.makeStream(bufferingPolicy: .bufferingNewest(64))
        let (level, levelContinuation) = AsyncStream<Float>.makeStream(bufferingPolicy: .bufferingNewest(64))
        let (errors, errorsContinuation) = AsyncStream<VersaillesError>.makeStream(bufferingPolicy: .bufferingNewest(64))
        self.events = events
        self.level = level
        self.errors = errors
        self.eventsContinuation = eventsContinuation
        self.levelContinuation = levelContinuation
        self.errorsContinuation = errorsContinuation
    }

    deinit {
        eventsContinuation.finish()
        levelContinuation.finish()
        errorsContinuation.finish()
    }

    // MARK: - Listening

    /// Test-only event injection for integration tests in this package.
    public func emitForInvocationTest(_ event: VoiceEvent) {
        eventsContinuation.yield(event)
    }

    /// Opens the microphone and an STT session and starts forwarding chunks.
    ///
    /// Idempotent: calling `start` while already listening or starting is a no-op.
    /// If `stop()` or `cancel()` arrives mid-start, the in-flight start aborts
    /// cleanly without leaking the session or microphone.
    public func start(locale: String, format: AudioFormat) async throws {
        guard !isListening, startingListenToken == nil else { return }
        listenGeneration &+= 1
        let generation = listenGeneration
        startingListenToken = generation
        defer {
            if startingListenToken == generation {
                startingListenToken = nil
            }
        }

        let session = try await dependencies.speechToText.makeSession(locale: locale, format: format)
        guard listenGeneration == generation else {
            await session.cancel()
            return
        }
        // The caller gave up while the session was being made: never open the microphone for nobody.
        if Task.isCancelled {
            await session.cancel()
            throw CancellationError()
        }

        let stream: AsyncThrowingStream<AudioChunk, Error>
        do {
            stream = try await dependencies.audioInput.start(
                dependencies.voiceInput().inputConfiguration(format: format)
            )
        } catch {
            // Compensate on failure so the STT session never leaks.
            await session.cancel()
            throw error
        }

        guard listenGeneration == generation else {
            // Only stop the shared audio input if no newer start has claimed
            // or published listening state (R1).
            if !isListening, startingListenToken == nil {
                await dependencies.audioInput.stop()
            }
            await session.cancel()
            return
        }

        // The caller gave up while the microphone was opening (a tap on the shortcut), too late for the audio
        // input to abort on its own: close it now instead of listening until the caller's stop (21/12/2026).
        // The generation is still this start's, so no newer capture can be the one stopped.
        if Task.isCancelled {
            await dependencies.audioInput.stop()
            await session.cancel()
            throw CancellationError()
        }

        self.session = session
        isListening = true
        detector.reset()
        heldVoice = HeldVoiceLevel()
        voiceAtTheRelease = VoiceAtTheRelease()
        lastHeard = 0
        endRelease()

        let transcripts = session.transcripts
        listenTask = Task { [weak self] in
            await self?.runListeningLoop(
                stream: stream,
                session: session,
                transcripts: transcripts,
                generation: generation
            )
        }
        levelTask = Task { [weak self] in
            guard let self else { return }
            for await value in dependencies.audioInput.level {
                if Task.isCancelled { break }
                levelContinuation.yield(value)
                _ = await self.noteLevel(value)
            }
        }
    }

    /// Stops listening, stops speaking, closes the microphone and cancels the
    /// STT session.
    ///
    /// Idempotent and safe to call concurrently; after it returns, no
    /// microphone is open, playback is stopped, and no chunk is forwarded to
    /// any session.
    public func stop() async {
        await stopSpeaking()
        await tearDownListening(cancelSession: true)
    }

    /// ``stop()``, with the microphone going on a moment for `next`.
    public func stop(leavingItFor next: MicrophoneHandover) async {
        await stopSpeaking()
        await tearDownListening(cancelSession: true, leavingItFor: next)
    }

    /// Cancels speech and listening; equivalent to `stop()`.
    public func cancel() async {
        await stopSpeaking()
        await tearDownListening(cancelSession: true)
    }

    /// Whether the microphone is currently open.
    public var isListeningNow: Bool { isListening }

    /// Hold to talk. While on, a pause in the speech does not end the utterance (the detector's endpoint is
    /// ignored); the person ends it by releasing the shortcut, which calls ``finishUtterance()``.
    /// `userSpeechStarted` is still emitted, and what the microphone hears while a reply plays still reaches
    /// the detector and the recognizer: the key, not the voice, opened the turn.
    public func setManualEndpointing(_ manual: Bool) {
        manualEndpointing = manual
    }

    /// The person called by name, this loud (``WakeActivation/voiceLevel``): what is much lower does not start their request.
    public func expectVoice(like level: Float?) {
        detector.expectVoice(like: level)
    }

    /// Ends the current utterance now: closes the microphone, lets the audio already captured reach the
    /// recognizer, then emits the final transcript(s) and `.endpointReached`, as a detected endpoint would.
    /// Listening is over afterwards (`isListeningNow == false`). Does nothing when not listening.
    ///
    /// Held to talk, with the person still talking, the microphone closes at their first pause, or
    /// ``VoiceAtTheRelease/limit`` after the shortcut came up; this returns at once. The same when it cannot be told yet:
    /// nothing was heard (the recognizer got ready after the release), or the sound comes late (``AudioInput/latency``).
    /// `stop()` closes it whenever it comes.
    public func finishUtterance() async {
        guard isListening, listenTask != nil, releaseEnds == nil else { return }
        let generation = listenGeneration
        finishingGeneration = generation
        let now = max(lastHeard, dependencies.hostTime?() ?? 0), latency = dependencies.audioInput.latency
        let reached = min(now, dependencies.releasedAt?() ?? now) + UInt64(latency / .nanoseconds(1))
        let ends = reached + UInt64(VoiceAtTheRelease.limit / .nanoseconds(1))
        let mayBeTalking = voiceAtTheRelease.isTalking || lastHeard == 0 || latency > VoiceAtTheRelease.late
        // Past the limit already, all of it waits in the microphone, which gives it as it closes.
        if manualEndpointing, mayBeTalking, now > 0, ends > now {
            (releaseReached, releaseEnds) = (reached, ends)
            releaseTask = Task { [weak self, clock] in
                guard (try? await clock.sleep(for: .nanoseconds(Int64(ends - now)))) != nil, !Task.isCancelled else { return }
                await self?.closeAfterTheRelease(generation)
            }
            return
        }
        // Ends the chunk stream after the chunks it already holds: the listening loop drains them, then sees
        // the request and finishes the recognizer's input.
        await dependencies.audioInput.stop()
    }

    private func closeAfterTheRelease(_ generation: UInt64) async {
        guard listenGeneration == generation, releaseTask != nil else { return }
        releaseTask?.cancel()
        releaseTask = nil
        await dependencies.audioInput.stop()
    }

    private func endRelease() {
        releaseTask?.cancel()
        releaseTask = nil
        releaseEnds = nil
    }

    /// Whether TTS playback is currently running.
    public var isSpeakingNow: Bool { isSpeaking }

    // MARK: - Speaking

    /// Enables or disables silent mode. While muted, `speak` still runs but
    /// produces no audio output and emits no speech events.
    public func setMuted(_ muted: Bool) {
        isMuted = muted
        if muted, isSpeaking || speechTask != nil {
            let nextGeneration = speechGeneration &+ 1
            speechGeneration = nextGeneration
            // Muting stops any in-flight speech immediately and closes the
            // speechStarted/speechFinished pair exactly once.
            let task = speechTask
            speechTask = nil
            isSpeaking = false
            bargeIn.end()
            task?.cancel()
            eventsContinuation.yield(.speechFinished)
            if let output = dependencies.audioOutput {
                Task { [weak self] in
                    await self?.stopOutputIfGeneration(nextGeneration, output: output)
                }
            }
        }
    }

    /// Whether silent mode is on.
    public var isMutedNow: Bool { isMuted }

    /// Synthesizes and plays `text`. Cancellation of the calling task (or a
    /// barge-in) stops playback immediately.
    ///
    /// In silent mode this is a no-op that returns immediately.
    public func speak(_ text: String, voice: String? = nil, locale: String = SpeechLanguage.currentLocale()) async throws {
        guard !isMuted else { return }
        guard let tts = dependencies.textToSpeech, let output = dependencies.audioOutput else {
            throw VersaillesError.unsupported("VoicePipeline was created without TTS/audio output")
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        try await playSpeech(trimmed, output: output) {
            tts.synthesize(trimmed, voice: voice, locale: locale)
        }
    }

    func startReply(_ first: String) -> GrowingReply? {
        guard !isMuted, !Task.isCancelled,
              let tts = dependencies.textToSpeech as? any IncrementalSpeechProvider,
              let output = dependencies.audioOutput else { return nil }
        let input = AsyncThrowingStream<String, Error>.makeStream()
        input.continuation.yield(first)
        let playback = Task {
            guard !Task.isCancelled else { return }
            try? await self.playSpeech(first, output: output) { tts.synthesize(input.stream, voice: nil) }
        }
        return GrowingReply(sent: first, input: input.continuation, playback: playback)
    }

    private func playSpeech(_ trimmed: String, output: any AudioOutput,
                            makeChunks: () -> AsyncThrowingStream<AudioChunk, Error>) async throws {
        guard !Task.isCancelled else { return }
        await stopSpeaking()
        guard !isMuted, !Task.isCancelled else { return }
        speechGeneration &+= 1
        let generation = speechGeneration
        isSpeaking = true
        bargeIn.begin(at: clock.now)
        eventsContinuation.yield(.speechStarted(trimmed))

        let chunks = makeChunks()
        let task = Task { [weak self] in
            do {
                try await output.play(chunks)
            } catch {
                // Playback errors (including cancellation from barge-in or
                // stop()) end speech without failing the pipeline.
                _ = error
            }
            await self?.finishSpeaking(generation: generation)
        }
        speechTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
            Task { [weak self] in
                await self?.stopSpeaking(ifGeneration: generation)
            }
        }
    }

    /// Stops playback immediately. Idempotent.
    ///
    /// Emits `.speechFinished` exactly once when stopping an active utterance.
    public func stopSpeaking() async {
        guard isSpeaking || speechTask != nil else { return }
        await stopSpeakingInternal(emitBargeIn: false)
    }

    private func stopSpeakingInternal(emitBargeIn: Bool) async {
        guard isSpeaking || speechTask != nil else { return }
        speechGeneration &+= 1
        if emitBargeIn { bargeIns &+= 1 }
        let task = speechTask
        speechTask = nil
        isSpeaking = false
        bargeIn.end()
        task?.cancel()
        if let output = dependencies.audioOutput {
            await output.stop()
        }
        if emitBargeIn {
            eventsContinuation.yield(.bargeInDetected)
        }
        eventsContinuation.yield(.speechFinished)
    }

    private func stopSpeaking(ifGeneration generation: UInt64) async {
        guard speechGeneration == generation else { return }
        await stopSpeaking()
    }

    private func stopOutputIfGeneration(_ generation: UInt64, output: any AudioOutput) async {
        guard speechGeneration == generation else { return }
        await output.stop()
    }

    // MARK: - Internals

    private func finishSpeaking(generation: UInt64) {
        guard isSpeaking, speechGeneration == generation else { return }
        isSpeaking = false
        bargeIn.end()
        speechTask = nil
        eventsContinuation.yield(.speechFinished)
    }

    /// Records a level sample for barge-in detection. Returns `true` when a
    /// barge-in fired (playback was stopped and the events emitted).
    ///
    /// The decision is ``BargeInGate``'s: past the echo-suppression window, the level must stay
    /// above both `speechThreshold` and `bargeInEchoMargin` times the echo heard so far in this
    /// utterance, for `bargeInMinimumSpeechDuration`.
    private func noteLevel(_ value: Float) async -> Bool {
        guard isSpeaking, bargeIn.isActive else { return false }
        guard bargeIn.note(level: value, at: clock.now) else { return false }
        await stopSpeakingInternal(emitBargeIn: true)
        return true
    }

    /// Box that lets the transcript forwarder hand transcripts to the audio
    /// pump without actor-isolation hops per chunk, and wake the pump
    /// immediately when a final transcript arrives.
    private final class PendingTranscripts: @unchecked Sendable {
        private let lock = NSLock()
        private var queue: [Transcript] = []
        private var finalSeen = false
        private var streamFinished = false
        private var finalWaiter: CheckedContinuation<Void, Never>?

        func push(_ transcript: Transcript) {
            let waiter: CheckedContinuation<Void, Never>?
            lock.lock()
            queue.append(transcript)
            if transcript.isFinal {
                finalSeen = true
                waiter = finalWaiter
                finalWaiter = nil
            } else {
                waiter = nil
            }
            lock.unlock()
            waiter?.resume()
        }

        func markStreamFinished() {
            let waiter: CheckedContinuation<Void, Never>?
            lock.lock()
            streamFinished = true
            waiter = finalWaiter
            finalWaiter = nil
            lock.unlock()
            waiter?.resume()
        }

        func drain() -> [Transcript] {
            lock.lock()
            defer { lock.unlock() }
            let drained = queue
            queue.removeAll()
            return drained
        }

        func drainAndResetFinal() -> [Transcript] {
            lock.lock()
            defer { lock.unlock() }
            let drained = queue
            queue.removeAll()
            finalSeen = false
            return drained
        }

        func waitForFinal(timeout: Duration) async {
            let shouldWait = isWaitingNeeded()
            guard shouldWait else { return }

            let timer = Task { [weak self] in
                do {
                    try await Task.sleep(for: timeout)
                    self?.resumeWaiter()
                } catch {
                    // Cancelled because final arrived or stream ended first.
                }
            }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let resumeNow = installWaiter(continuation)
                if resumeNow {
                    continuation.resume()
                }
            }
            timer.cancel()
        }

        private func isWaitingNeeded() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return !finalSeen && !streamFinished
        }

        private func installWaiter(_ continuation: CheckedContinuation<Void, Never>) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if finalSeen || streamFinished {
                return true
            }
            finalWaiter = continuation
            return false
        }

        private func resumeWaiter() {
            let waiter: CheckedContinuation<Void, Never>?
            lock.lock()
            waiter = finalWaiter
            finalWaiter = nil
            lock.unlock()
            waiter?.resume()
        }
    }

    private func runListeningLoop(
        stream: AsyncThrowingStream<AudioChunk, Error>,
        session: any SpeechToTextSession,
        transcripts: AsyncThrowingStream<Transcript, Error>,
        generation: UInt64
    ) async {
        // Transcripts arrive on their own task (the session owns its stream),
        // but they are *emitted* from this pump so ordering against
        // endpointReached is deterministic: drain before every chunk, wait
        // (bounded by `finalDrainTimeout`, waking immediately on final) after
        // `finishInput()`, and drain again before leaving the loop.
        let pending = PendingTranscripts()
        let transcriptTask = Task { [weak self] in
            defer { pending.markStreamFinished() }
            do {
                for try await transcript in transcripts {
                    pending.push(transcript)
                }
            } catch {
                // Do not invent fake empty transcripts on stream errors or
                // cancellation. Route terminal failures through
                // the single generation-guarded teardown/publication path (R7).
                await self?.handleListeningFailure(error, session: session, generation: generation)
            }
        }
        defer {
            transcriptTask.cancel()
            for transcript in pending.drain() {
                eventsContinuation.yield(.transcript(transcript))
            }
        }

        do {
            var held = ReplyHeldAudio(limit: Self.heldAudioBeforeBargeIn)
            words = WordsEndpoint(marksPauses: session.marksPauses)
            speechAnnounced = false
            listening: for try await heard in stream {
                if Task.isCancelled { break }
                var chunk = heard
                if let releaseEnds {
                    guard let rest = chunk.until(releaseEnds) else { continue }
                    chunk = rest
                }
                lastHeard = chunk.hostTimeNanos
                voiceAtTheRelease.hear(chunk)
                for transcript in pending.drain() {
                    words.hear(transcript)
                    // Too low for the detector, and still words: the person is talking.
                    if !manualEndpointing, words.hasWords { announceSpeech() }
                    eventsContinuation.yield(.transcript(transcript))
                }
                let level = ChunkRMSLevel.level(of: chunk)
                levelContinuation.yield(level)
                if manualEndpointing { heldVoice.hear(level, for: ReplyHeldAudio.duration(of: chunk)) }
                _ = await noteLevel(level)
                if !manualEndpointing, isSpeaking {
                    // A reply plays and nobody talked over it yet: what the microphone hears is held.
                    held.keep(chunk, bargeIns: bargeIns)
                    continue
                }
                // The person talked over the reply: what was held starts with their first words.
                // The reply ended without that: it was the reply, and it is dropped.
                for next in held.release(bargeIns: bargeIns) + [chunk] {
                    guard await forward(next, session: session, pending: pending, generation: generation) else {
                        break listening
                    }
                }
                if releaseTask != nil, lastHeard >= releaseReached, !voiceAtTheRelease.isTalking { await closeAfterTheRelease(generation) }
            }
            if finishingGeneration == generation, listenGeneration == generation {
                await finishRequestedUtterance(session: session, pending: pending, generation: generation)
            }
        } catch {
            await handleListeningFailure(error, session: session, generation: generation)
        }
    }

    /// Hands one chunk to the detector and the recognizer, and ends the utterance at a detected endpoint
    /// (unless held to talk). False when listening must stop: the recognizer failed.
    private func forward(
        _ chunk: AudioChunk, session: any SpeechToTextSession, pending: PendingTranscripts, generation: UInt64
    ) async -> Bool {
        var activity = detector.ingest(chunk)
        let wordsEnded = words.ends(after: ReplyHeldAudio.duration(of: chunk), in: detector.background)
        if case .endpointReached? = activity, !manualEndpointing, words.areStillComing() {
            detector.waitForAnotherSilence()
            activity = nil
        } else if activity == nil, wordsEnded, !manualEndpointing {
            activity = .endpointReached(hostTimeNanos: chunk.hostTimeNanos)
        }
        if case .userSpeechStarted? = activity { announceSpeech() }
        // The release ends it, and nothing else does.
        let isHeld = manualEndpointing || finishingGeneration == generation
        do {
            try await session.append(chunk)
        } catch {
            await handleListeningFailure(error, session: session, generation: generation)
            return false
        }
        if case .endpointReached? = activity, isHeld {
            // Held to talk: a pause is not the end. The person's release is.
            detector.reset()
            speechAnnounced = false
        } else if case .endpointReached? = activity {
            do {
                try await session.finishInput()
            } catch {
                // Do not swallow finishInput() failures: tear down
                // listening cleanly and publish the error instead of
                // leaving a dead session with isListeningNow == true
                //.
                await handleListeningFailure(error, session: session, generation: generation)
                return false
            }
            // Wake immediately once the provider delivers the final,
            // or after `finalDrainTimeout` if none arrives (B3).
            await pending.waitForFinal(timeout: configuration.finalDrainTimeout)
            for transcript in pending.drainAndResetFinal() {
                eventsContinuation.yield(.transcript(transcript))
            }
            detector.reset()
            words.reset()
            speechAnnounced = false
            eventsContinuation.yield(.endpointReached)
        }
        return true
    }

    private func announceSpeech() {
        guard !speechAnnounced else { return }
        speechAnnounced = true
        eventsContinuation.yield(.userSpeechStarted)
    }

    /// The end of a `finishUtterance()`: the microphone is closed and its last chunks were appended.
    private func finishRequestedUtterance(
        session: any SpeechToTextSession,
        pending: PendingTranscripts,
        generation: UInt64
    ) async {
        finishingGeneration = nil
        do {
            try await session.finishInput()
        } catch {
            await handleListeningFailure(error, session: session, generation: generation)
            return
        }
        await pending.waitForFinal(timeout: configuration.finalDrainTimeout)
        for transcript in pending.drainAndResetFinal() {
            if transcript.isFinal, transcript.text.contains(where: \.isLetter), let level = heldVoice.level {
                dependencies.voiceHeard?(level)
            }
            eventsContinuation.yield(.transcript(transcript))
        }
        // A stop() that crossed the wait already tore listening down and emits nothing more.
        guard listenGeneration == generation, isListening else { return }
        endRelease()
        listenGeneration &+= 1
        startingListenToken = nil
        isListening = false
        let oldLevelTask = levelTask
        listenTask = nil
        levelTask = nil
        self.session = nil
        oldLevelTask?.cancel()
        detector.reset()
        await session.cancel()
        eventsContinuation.yield(.endpointReached)
    }

    private static func wrapError(_ error: any Error) -> VersaillesError {
        if let versailles = error as? VersaillesError {
            return versailles
        }
        if error is CancellationError {
            return .cancelled
        }
        return .providerUnavailable(error.localizedDescription)
    }

    /// Transitions listening back to a coherent stopped state without awaiting
    /// `listenTask` (called from inside `listenTask` itself), closes the mic
    /// and cancels the failed session, then emits the wrapped error (R3b).
    private func handleListeningFailure(
        _ error: any Error,
        session failedSession: any SpeechToTextSession,
        generation: UInt64
    ) async {
        guard listenGeneration == generation, isListening else { return }
        listenGeneration &+= 1
        startingListenToken = nil
        isListening = false
        let oldLevelTask = levelTask
        listenTask = nil
        levelTask = nil
        session = nil
        oldLevelTask?.cancel()
        await dependencies.audioInput.stop()
        await failedSession.cancel()
        errorsContinuation.yield(Self.wrapError(error))
    }

    private func tearDownListening(cancelSession: Bool, leavingItFor next: MicrophoneHandover? = nil) async {
        endRelease()
        listenGeneration &+= 1
        // Release the in-flight start slot so a new start() immediately after
        // stop() is not silently dropped while an aborted start() is still
        // suspended in makeSession/audioInput.start.
        startingListenToken = nil
        let wasListening = isListening
        isListening = false
        let oldListenTask = listenTask
        let oldLevelTask = levelTask
        listenTask = nil
        levelTask = nil
        let oldSession = self.session
        self.session = nil

        oldListenTask?.cancel()
        oldLevelTask?.cancel()
        if wasListening {
            if let next, let shared = dependencies.audioInput as? any HandsOverAudioInput {
                await shared.stop(leavingItFor: next)
            } else {
                await dependencies.audioInput.stop()
            }
        }
        if cancelSession, let oldSession {
            await oldSession.cancel()
        }
        // Wait briefly for cancelled tasks to unwind so no old loop emits
        // chunks or events after stop() returns.
        await awaitTasksWithTimeout([oldListenTask, oldLevelTask].compactMap { $0 }, timeout: .milliseconds(500))
    }

    /// Resume-once box for unstructured teardown timeout races.
    private final class TimeoutGate: @unchecked Sendable {
        private let lock = NSLock()
        private var resumed = false
        private var continuation: CheckedContinuation<Void, Never>?
        private var pending = false
        private var waiterTask: Task<Void, Never>?
        private var timerTask: Task<Void, Never>?

        func attach(
            continuation: CheckedContinuation<Void, Never>,
            waiterTask: Task<Void, Never>,
            timerTask: Task<Void, Never>
        ) {
            let resumeNow: Bool
            lock.lock()
            if pending {
                pending = false
                resumed = true
                resumeNow = true
            } else {
                self.continuation = continuation
                self.waiterTask = waiterTask
                self.timerTask = timerTask
                resumeNow = false
            }
            lock.unlock()
            if resumeNow {
                waiterTask.cancel()
                timerTask.cancel()
                continuation.resume()
            }
        }

        func finish() {
            let target: CheckedContinuation<Void, Never>?
            let otherWaiter: Task<Void, Never>?
            let otherTimer: Task<Void, Never>?
            lock.lock()
            guard !resumed else {
                lock.unlock()
                return
            }
            if let continuation {
                resumed = true
                target = continuation
                self.continuation = nil
                otherWaiter = waiterTask
                otherTimer = timerTask
                waiterTask = nil
                timerTask = nil
            } else {
                pending = true
                target = nil
                otherWaiter = nil
                otherTimer = nil
            }
            lock.unlock()
            otherWaiter?.cancel()
            otherTimer?.cancel()
            target?.resume()
        }
    }

    private func awaitTasksWithTimeout(_ tasks: [Task<Void, Never>], timeout: Duration) async {
        guard !tasks.isEmpty else { return }
        // Unstructured race so a non-cooperative task (e.g. stuck inside a
        // provider's finishInput()) cannot hold stop() past `timeout` (R4).
        let gate = TimeoutGate()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let waiterTask = Task {
                    for task in tasks {
                        await task.value
                    }
                    gate.finish()
                }
                let timerTask = Task {
                    do {
                        try await clock.sleep(for: timeout)
                        gate.finish()
                    } catch {
                        // Cancelled because tasks finished first.
                    }
                }
                gate.attach(continuation: continuation, waiterTask: waiterTask, timerTask: timerTask)
            }
        } onCancel: {
            gate.finish()
        }
    }
}

/// What the microphone hears while a reply plays and silence ends the turn. Without echo cancellation it is
/// mostly the reply itself: handed to the detector it would open a turn, to the recognizer it would become
/// the request. So it waits here, and only the last `limit` of it is kept. When the person talks over the
/// reply (a barge-in, decided by ``BargeInGate``), that holds the start of their words and is handed on;
/// when the reply ends without one, it is dropped.
struct ReplyHeldAudio {
    /// Bound for chunks whose length cannot be read (an unknown format): about a second of 20 ms chunks.
    static let maximumChunks = 50

    let limit: Duration
    private var chunks: [AudioChunk] = []
    private var heldDuration: Duration = .zero
    private var bargeInsWhenHoldingBegan: UInt64?

    init(limit: Duration) {
        self.limit = limit
    }

    /// Keeps `chunk`, dropping the oldest beyond `limit`. `bargeIns` is the pipeline's count of barge-ins.
    mutating func keep(_ chunk: AudioChunk, bargeIns: UInt64) {
        if bargeInsWhenHoldingBegan == nil { bargeInsWhenHoldingBegan = bargeIns }
        chunks.append(chunk)
        heldDuration += Self.duration(of: chunk)
        while chunks.count > 1, heldDuration > limit || chunks.count > Self.maximumChunks {
            heldDuration -= Self.duration(of: chunks.removeFirst())
        }
    }

    /// The reply stopped playing: what was held when a barge-in happened since holding began, otherwise
    /// nothing. Empties the holder either way.
    mutating func release(bargeIns: UInt64) -> [AudioChunk] {
        defer {
            chunks = []
            heldDuration = .zero
            bargeInsWhenHoldingBegan = nil
        }
        guard let began = bargeInsWhenHoldingBegan, bargeIns != began else { return [] }
        return chunks
    }

    static func duration(of chunk: AudioChunk) -> Duration {
        let bytesPerSample = chunk.format.encoding == .pcmInt16 ? 2 : 4
        let frames = chunk.data.count / (bytesPerSample * max(1, chunk.format.channelCount))
        let rate = chunk.format.sampleRate
        guard rate.isFinite, rate >= 1 else { return .zero }
        return .nanoseconds(Int64((Double(frames) / rate * 1e9).rounded()))
    }
}
