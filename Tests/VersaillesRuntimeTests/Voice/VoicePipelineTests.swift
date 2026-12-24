import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
@testable import VersaillesRuntime
@testable import VersaillesTestSupport

// MARK: - Helpers

private let testFormat = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)

private func pcmChunk(amplitude: Int16, hostTimeNanos: UInt64, samples: Int = 160) -> AudioChunk {
    var data = Data(capacity: samples * 2)
    for _ in 0..<samples {
        var value = amplitude.littleEndian
        data.append(Data(bytes: &value, count: 2))
    }
    return AudioChunk(format: testFormat, data: data, hostTimeNanos: hostTimeNanos)
}

private func loudChunk(at nanos: UInt64) -> AudioChunk { pcmChunk(amplitude: 12_000, hostTimeNanos: nanos) }
private func silentChunk(at nanos: UInt64) -> AudioChunk { pcmChunk(amplitude: 0, hostTimeNanos: nanos) }

/// `durationNanos` of speech-level audio as 10 ms chunks starting at host time 0,
/// long enough to count as speech under the default minimum speech time.
private func speechRun(durationNanos: UInt64 = 300_000_000) -> [AudioChunk] {
    stride(from: UInt64(0), to: durationNanos, by: 10_000_000).map { loudChunk(at: $0 + 10_000_000) }
}

private func makeTranscript(text: String, isFinal: Bool) -> Transcript {
    Transcript(
        id: UUID(), text: text, isFinal: isFinal, locale: "pt-BR",
        confidence: nil, startedAt: Date(), updatedAt: Date(), providerID: "fake-stt"
    )
}

/// A TTS fake that yields one chunk and stays open until terminated, so
/// playback is genuinely in flight during cancellation and barge-in tests.
private final class SlowTextToSpeech: TextToSpeechProvider, @unchecked Sendable {
    let id = ProviderID(rawValue: "slow-tts")
    let kind = ProviderKind.textToSpeech
    let displayName = "Slow TTS"
    let capabilities: Set<Capability> = [.textToSpeech]

    func synthesize(_ text: String, voice: String?, locale: String) -> AsyncThrowingStream<AudioChunk, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(loudChunk(at: 0))
            continuation.onTermination = { _ in }
        }
    }
}

/// A controllable audio input fake that lets tests push chunks explicitly at
/// exact moments (e.g. only after playback has started), avoiding scheduler races.
private final class ControlledAudioInput: AudioInput, @unchecked Sendable {
    private let lock = NSLock()
    private var chunkContinuation: AsyncThrowingStream<AudioChunk, Error>.Continuation?
    private var levelContinuation: AsyncStream<Float>.Continuation?
    private var stopped = false
    private let levelStream: AsyncStream<Float>

    init() {
        var captured: AsyncStream<Float>.Continuation?
        self.levelStream = AsyncStream<Float>(bufferingPolicy: .bufferingNewest(64)) { cont in
            captured = cont
        }
        self.levelContinuation = captured
    }

    var level: AsyncStream<Float> { levelStream }

    func start(_ config: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> {
        AsyncThrowingStream { continuation in
            lock.lock()
            self.chunkContinuation = continuation
            lock.unlock()
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                self.lock.lock()
                self.chunkContinuation = nil
                self.lock.unlock()
            }
        }
    }

    func emit(_ chunk: AudioChunk, includeLevel: Bool = true) {
        lock.lock()
        let chunkCont = chunkContinuation
        let levelCont = levelContinuation
        let isStopped = stopped
        lock.unlock()
        guard !isStopped else { return }
        if includeLevel {
            levelCont?.yield(ChunkRMSLevel.level(of: chunk))
        }
        chunkCont?.yield(chunk)
    }

    func finish() {
        lock.lock()
        let chunkCont = chunkContinuation
        let levelCont = levelContinuation
        chunkContinuation = nil
        levelContinuation = nil
        lock.unlock()
        chunkCont?.finish()
        levelCont?.finish()
    }

    func stop() async {
        let (chunkCont, levelCont) = takeContinuationsAndMarkStopped()
        chunkCont?.finish()
        levelCont?.finish()
    }

    private func takeContinuationsAndMarkStopped() -> (
        AsyncThrowingStream<AudioChunk, Error>.Continuation?,
        AsyncStream<Float>.Continuation?
    ) {
        lock.lock()
        defer { lock.unlock() }
        stopped = true
        let chunkCont = chunkContinuation
        let levelCont = levelContinuation
        chunkContinuation = nil
        levelContinuation = nil
        return (chunkCont, levelCont)
    }
}

/// Collects `VoiceEvent`s until `predicate` matches, the stream ends, or
/// `timeout` expires. Fails with `Issue.record` on timeout so no test hangs.
private func collectEvents(
    from stream: AsyncStream<VoiceEvent>,
    timeout: Duration = .seconds(60),
    description: String = "expected voice event",
    sourceLocation: SourceLocation = #_sourceLocation,
    until predicate: @escaping @Sendable (VoiceEvent) -> Bool
) async -> [VoiceEvent] {
    await withTaskGroup(of: (events: [VoiceEvent], timedOut: Bool).self) { group in
        group.addTask {
            var collected: [VoiceEvent] = []
            for await event in stream {
                collected.append(event)
                if predicate(event) { break }
            }
            return (collected, false)
        }
        group.addTask {
            do {
                try await Task.sleep(for: timeout)
                return ([], true)
            } catch {
                return ([], false)
            }
        }
        let first = await group.next() ?? ([], true)
        group.cancelAll()
        if first.timedOut {
            Issue.record("Timed out after \(timeout) waiting for \(description)", sourceLocation: sourceLocation)
        }
        return first.events
    }
}

/// Collects `VoiceEvent`s until `count` events match `target`, the stream ends,
/// or `timeout` expires. Fails with `Issue.record` on timeout so no test hangs.
private func collectEvents(
    from stream: AsyncStream<VoiceEvent>,
    untilCount count: Int,
    of target: VoiceEvent,
    timeout: Duration = .seconds(60),
    description: String = "expected voice events",
    sourceLocation: SourceLocation = #_sourceLocation
) async -> [VoiceEvent] {
    await withTaskGroup(of: (events: [VoiceEvent], timedOut: Bool).self) { group in
        group.addTask {
            var collected: [VoiceEvent] = []
            var seen = 0
            for await event in stream {
                collected.append(event)
                if event == target {
                    seen += 1
                    if seen >= count { break }
                }
            }
            return (collected, false)
        }
        group.addTask {
            do {
                try await Task.sleep(for: timeout)
                return ([], true)
            } catch {
                return ([], false)
            }
        }
        let first = await group.next() ?? ([], true)
        group.cancelAll()
        if first.timedOut {
            Issue.record("Timed out after \(timeout) waiting for \(description)", sourceLocation: sourceLocation)
        }
        return first.events
    }
}

/// STT session wrapper that records the appended chunk count at each
/// `finishInput()` call so noise-rejection tests can verify, by event order
/// rather than a wall-clock sleep, that no endpoint fired during the noise.
private actor RecordingFinishSession: SpeechToTextSession {
    private var appended: [AudioChunk] = []
    private var finishCounts: [Int] = []
    nonisolated let transcripts: AsyncThrowingStream<Transcript, Error>
    private let continuation: AsyncThrowingStream<Transcript, Error>.Continuation

    init() {
        var cont: AsyncThrowingStream<Transcript, Error>.Continuation?
        self.transcripts = AsyncThrowingStream { cont = $0 }
        self.continuation = cont!
    }

    func append(_ chunk: AudioChunk) async throws {
        appended.append(chunk)
    }

    func finishInput() async throws {
        finishCounts.append(appended.count)
    }

    func cancel() async {
        continuation.finish()
    }

    func appendedChunkCount() -> Int { appended.count }
    func chunkCountsAtFinish() -> [Int] { finishCounts }
}

private actor RecordingFinishSTT: SpeechToTextProvider {
    nonisolated let id = ProviderID(rawValue: "recording-finish-stt")
    nonisolated let kind = ProviderKind.speechToText
    nonisolated let displayName = "Recording Finish STT"
    nonisolated let capabilities: Set<Capability> = [.speechToText, .streamingSpeechToText]
    private(set) var sessions: [RecordingFinishSession] = []

    func supportedLocales() async -> [String] { ["pt-BR"] }

    func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
        let session = RecordingFinishSession()
        sessions.append(session)
        return session
    }
}

private func pollingUntil(timeoutNanoseconds: UInt64 = 30_000_000_000, _ condition: () async -> Bool) async -> Bool {
    var waited: UInt64 = 0
    while waited < timeoutNanoseconds {
        if await condition() { return true }
        try? await Task.sleep(nanoseconds: 10_000_000)
        waited += 10_000_000
    }
    return await condition()
}

/// A clock whose `now` moves only by `advance(by:)`. Sleeping is real, as in production.
private final class SteppedVoicePipelineClock: VoicePipelineClock, @unchecked Sendable {
    private let lock = NSLock()
    private let origin = ContinuousClock.now
    private var offset = Duration.zero

    var now: ContinuousClock.Instant {
        lock.lock()
        defer { lock.unlock() }
        return origin.advanced(by: offset)
    }

    func advance(by duration: Duration) {
        lock.lock()
        offset += duration
        lock.unlock()
    }

    func sleep(for duration: Duration) async throws {
        try await Task.sleep(for: duration)
    }
}

/// Listening while a reply plays, without audio: 20 ms chunks on a clock the test moves, each awaited until
/// the pipeline has handled it (its level came out), as in the barge-in test above.
private final class ReplyOverMicrophone {
    let input = ControlledAudioInput()
    let stt = FakeSpeechToText(script: [])
    let output = FakeAudioOutput()
    let clock = SteppedVoicePipelineClock()
    let pipeline: VoicePipeline
    private var levels: AsyncStream<Float>.Iterator?
    private var nanos: UInt64 = 0

    init() {
        pipeline = VoicePipeline(
            dependencies: .init(audioInput: input, speechToText: stt, textToSpeech: SlowTextToSpeech(), audioOutput: output),
            configuration: .default,
            clock: clock
        )
    }

    /// `heldToTalk`: the person holds the shortcut (the release ends the turn); otherwise silence ends it.
    func startListening(heldToTalk: Bool) async throws {
        await pipeline.setManualEndpointing(heldToTalk)
        try await pipeline.start(locale: "pt-BR", format: testFormat)
        levels = await pipeline.level.makeAsyncIterator()
    }

    func emit(amplitude: Int16, count: Int) async {
        for _ in 0..<count {
            clock.advance(by: .milliseconds(20))
            nanos += 20_000_000
            input.emit(pcmChunk(amplitude: amplitude, hostTimeNanos: nanos, samples: 320), includeLevel: false)
            _ = await levels?.next()
            _ = await pipeline.isSpeakingNow
        }
    }

    /// The reply as the microphone hears it with nothing cancelling it: syllables of 4_000 and 6_000
    /// (0.12 and 0.18 RMS), above `speechThreshold`.
    func emitEcho(chunks: Int) async {
        for index in 0..<chunks {
            await emit(amplitude: index % 6 < 3 ? 4_000 : 6_000, count: 1)
        }
    }

    /// How many chunks of `amplitudes` reached the recognizer.
    func recognizerChunks(of amplitudes: Set<Int16>) async -> Int {
        let sessions = await stt.createdSessions()
        return sessions.flatMap { $0.appendedChunks() }.filter { chunk in
            let bytes = [UInt8](chunk.data.prefix(2))
            guard bytes.count == 2 else { return false }
            return amplitudes.contains(Int16(bitPattern: UInt16(bytes[0]) | (UInt16(bytes[1]) << 8)))
        }.count
    }
}

/// An audio input whose start waits until the test releases it, then hands its stream back whatever happened
/// meanwhile: like a hardware start already under way when the caller gave up.
private final class GatedAudioInput: AudioInput, @unchecked Sendable {
    private let lock = NSLock()
    private var gate: CheckedContinuation<Void, Never>?
    private var released = false
    private var stops = 0

    var level: AsyncStream<Float> { AsyncStream { _ in } }

    var isStarting: Bool {
        lock.lock(); defer { lock.unlock() }
        return gate != nil
    }

    var stopCount: Int {
        lock.lock(); defer { lock.unlock() }
        return stops
    }

    func start(_ config: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if released {
                lock.unlock()
                continuation.resume()
                return
            }
            gate = continuation
            lock.unlock()
        }
        return AsyncThrowingStream { _ in }
    }

    func release() {
        lock.lock()
        released = true
        let gate = self.gate
        self.gate = nil
        lock.unlock()
        gate?.resume()
    }

    func stop() async {
        countStop()
    }

    private func countStop() {
        lock.lock()
        stops += 1
        lock.unlock()
    }
}

private final class ManualVoicePipelineClock: VoicePipelineClock, @unchecked Sendable {
    private let lock = NSLock()
    private var requestedTimeouts: [Duration] = []

    var now: ContinuousClock.Instant { ContinuousClock.now }

    func sleep(for duration: Duration) async throws {
        record(duration)
    }

    private func record(_ duration: Duration) {
        lock.lock()
        requestedTimeouts.append(duration)
        lock.unlock()
    }

    func recordedTimeouts() -> [Duration] {
        lock.lock()
        defer { lock.unlock() }
        return requestedTimeouts
    }
}

// Detector unit tests live in `VoiceEndpointingTests.swift`.

// MARK: - Pipeline tests

@Suite("VoicePipeline")
struct VoicePipelineTests {
    @Test(.timeLimit(.minutes(1)))
    func userSpeechStartIsPublishedOnceBeforeTheEndpointAndNeverAsAssistantSpeech() async throws {
        let chunks = speechRun() + [silentChunk(at: 400_000_000), silentChunk(at: 1_200_000_000)]
        let input = FakeAudioInput(chunks: chunks)
        let stt = FakeSpeechToText(script: [makeTranscript(text: "abre o Safari", isFinal: true)])
        let pipeline = VoicePipeline(dependencies: .init(audioInput: input, speechToText: stt))

        let eventsTask = Task {
            await collectEvents(
                from: pipeline.events,
                description: ".endpointReached",
                until: { $0 == .endpointReached }
            )
        }
        try await pipeline.start(locale: "pt-BR", format: testFormat)
        let events = await eventsTask.value

        #expect(events.filter { $0 == .userSpeechStarted }.count == 1)
        let started = events.firstIndex(of: .userSpeechStarted)
        let endpoint = events.firstIndex(of: .endpointReached)
        #expect(started != nil && endpoint != nil && started! < endpoint!)
        // `.speechStarted(String)` stays the assistant's own speech (TTS).
        #expect(!events.contains { if case .speechStarted = $0 { true } else { false } })
        await pipeline.stop()
    }

    /// A 40 ms click followed by 1.5 s of quiet.
    private static func clickThenQuiet() -> [AudioChunk] {
        (1...4).map { loudChunk(at: UInt64($0) * 10_000_000) }
            + stride(from: UInt64(100_000_000), through: 1_500_000_000, by: 100_000_000).map { silentChunk(at: $0) }
    }

    /// Short drain timeout so an endpoint, if one fires, is published within the observation window.
    private static let quickDrain = Duration.milliseconds(50)

    @Test(.timeLimit(.minutes(1)))
    func aNoiseBurstRaisesNeitherSpeechStartNorEndpoint() async throws {
        // Append a real-speech sentinel turn after the click + quiet window so
        // the test waits for a deterministic event (.endpointReached) instead
        // of a fixed wall-clock window. Because `events` and `finishInput()`
        // are strictly ordered, the sentinel's endpoint proves the click phase
        // was fully ingested without raising .userSpeechStarted or .endpointReached.
        let noiseChunks = Self.clickThenQuiet()
        let sentinelTurn = speechRun().map {
            AudioChunk(format: $0.format, data: $0.data, hostTimeNanos: $0.hostTimeNanos + 2_000_000_000)
        }
        let sentinelChunks = sentinelTurn + [
            silentChunk(at: 2_400_000_000),
            silentChunk(at: 3_200_000_000),
        ]
        let chunks = noiseChunks + sentinelChunks
        let input = FakeAudioInput(chunks: chunks)
        let stt = RecordingFinishSTT()
        let pipeline = VoicePipeline(
            dependencies: .init(audioInput: input, speechToText: stt),
            configuration: VoiceEndpointingConfiguration(finalDrainTimeout: Self.quickDrain)
        )

        let eventsTask = Task {
            await collectEvents(
                from: pipeline.events,
                description: "sentinel .endpointReached",
                until: { $0 == .endpointReached }
            )
        }
        try await pipeline.start(locale: "pt-BR", format: testFormat)
        let events = await eventsTask.value

        let sessions = await stt.sessions
        #expect(sessions.count == 1)
        #expect(await sessions.first?.appendedChunkCount() == chunks.count)
        // Only the sentinel turn ended — never the click burst.
        #expect(await sessions.first?.chunkCountsAtFinish() == [chunks.count])
        #expect(events.filter { $0 == .userSpeechStarted }.count == 1)
        #expect(events.filter { $0 == .endpointReached }.count == 1)
        await pipeline.stop()
    }

    /// The same audio with the check disabled: proves the test above can see events at all.
    @Test(.timeLimit(.minutes(1)))
    func withTheMinimumDisabledTheSameClickStartsAndEndsATurn() async throws {
        let chunks = Self.clickThenQuiet()
        let input = FakeAudioInput(chunks: chunks)
        let stt = FakeSpeechToText(script: [])
        let pipeline = VoicePipeline(
            dependencies: .init(audioInput: input, speechToText: stt),
            configuration: VoiceEndpointingConfiguration(
                finalDrainTimeout: Self.quickDrain,
                minimumSpeechDuration: .zero
            )
        )

        let eventsTask = Task {
            await collectEvents(
                from: pipeline.events,
                description: ".endpointReached",
                until: { $0 == .endpointReached }
            )
        }
        try await pipeline.start(locale: "pt-BR", format: testFormat)
        let events = await eventsTask.value
        #expect(events.contains(.userSpeechStarted))
        #expect(events.contains(.endpointReached))
        await pipeline.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func eachTurnPublishesItsOwnUserSpeechStart() async throws {
        let secondTurn = speechRun().map {
            AudioChunk(format: $0.format, data: $0.data, hostTimeNanos: $0.hostTimeNanos + 2_000_000_000)
        }
        let chunks = speechRun()
            + [silentChunk(at: 400_000_000), silentChunk(at: 1_200_000_000)]
            + secondTurn
            + [silentChunk(at: 2_400_000_000), silentChunk(at: 3_200_000_000)]
        let input = FakeAudioInput(chunks: chunks)
        let stt = FakeSpeechToText(script: [])
        let pipeline = VoicePipeline(
            dependencies: .init(audioInput: input, speechToText: stt),
            configuration: VoiceEndpointingConfiguration(finalDrainTimeout: Self.quickDrain)
        )

        let eventsTask = Task {
            await collectEvents(
                from: pipeline.events,
                untilCount: 2,
                of: .endpointReached,
                description: "two .endpointReached events"
            )
        }
        try await pipeline.start(locale: "pt-BR", format: testFormat)
        let events = await eventsTask.value
        #expect(events.filter { $0 == .userSpeechStarted }.count == 2)
        #expect(events.filter { $0 == .endpointReached }.count == 2)
        // Each turn's speech start comes before that turn's endpoint.
        #expect(events.filter { $0 == .userSpeechStarted || $0 == .endpointReached } == [
            .userSpeechStarted, .endpointReached, .userSpeechStarted, .endpointReached,
        ])
        await pipeline.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func endpointingBySilenceFinishesInputAndEmitsEvent() async throws {
        // 300 ms of speech, then 800 ms of silence (host timestamps drive the detector).
        let chunks = speechRun() + [
            silentChunk(at: 400_000_000),
            silentChunk(at: 800_000_000),
            silentChunk(at: 1_200_000_000),
        ]
        let input = FakeAudioInput(chunks: chunks)
        let stt = FakeSpeechToText(script: [makeTranscript(text: "olá", isFinal: true)])
        let pipeline = VoicePipeline(dependencies: .init(audioInput: input, speechToText: stt))

        let eventsTask = Task {
            await collectEvents(
                from: pipeline.events,
                description: ".endpointReached",
                until: { $0 == .endpointReached }
            )
        }
        try await pipeline.start(locale: "pt-BR", format: testFormat)
        let events = await eventsTask.value

        #expect(events.contains(.endpointReached))
        let sessions = await stt.createdSessions()
        #expect(sessions.count == 1)
        #expect(sessions.first?.didFinishInput() == true)
        #expect(sessions.first?.appendedChunks().count == chunks.count)
        await pipeline.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func transcriptsAreForwardedInOrderBeforeEndpoint() async throws {
        let chunks = speechRun() + [
            silentChunk(at: 400_000_000),
            silentChunk(at: 1_200_000_000),
        ]
        let input = FakeAudioInput(chunks: chunks)
        let partial = makeTranscript(text: "olá", isFinal: false)
        let final = makeTranscript(text: "olá Versailles", isFinal: true)
        let stt = FakeSpeechToText(script: [partial, final])
        let pipeline = VoicePipeline(dependencies: .init(audioInput: input, speechToText: stt))

        let eventsTask = Task {
            await collectEvents(
                from: pipeline.events,
                description: ".endpointReached",
                until: { $0 == .endpointReached }
            )
        }
        try await pipeline.start(locale: "pt-BR", format: testFormat)
        let events = await eventsTask.value

        let transcriptTexts = events.compactMap { event -> String? in
            guard case let .transcript(t) = event else { return nil }
            return t.text
        }
        #expect(transcriptTexts == ["olá", "olá Versailles"])
        // Endpoint is the last event.
        #expect(events.last == .endpointReached)
        await pipeline.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func startStopAndCancelAreIdempotentAndCloseMicrophone() async throws {
        let input = FakeAudioInput(chunks: [loudChunk(at: 0)])
        let stt = FakeSpeechToText(script: [])
        let pipeline = VoicePipeline(dependencies: .init(audioInput: input, speechToText: stt))

        try await pipeline.start(locale: "pt-BR", format: testFormat)
        try await pipeline.start(locale: "pt-BR", format: testFormat) // no-op
        #expect(await pipeline.isListeningNow)
        #expect(input.recordedConfigurations().count == 1)

        await pipeline.stop()
        await pipeline.stop() // no-op
        await pipeline.cancel() // no-op after stop
        #expect(!(await pipeline.isListeningNow))
        #expect(input.stopCount() == 1)
        let sessions = await stt.createdSessions()
        #expect(sessions.first?.wasCancelled() == true)
    }

    @Test(.timeLimit(.minutes(1)))
    func noChunksAreForwardedAfterStop() async throws {
        let input = FakeAudioInput(chunks: [
            loudChunk(at: 0), loudChunk(at: 100_000_000), loudChunk(at: 200_000_000),
        ])
        let stt = FakeSpeechToText(script: [])
        let pipeline = VoicePipeline(dependencies: .init(audioInput: input, speechToText: stt))

        try await pipeline.start(locale: "pt-BR", format: testFormat)
        let forwarded = await pollingUntil {
            let sessions = await stt.createdSessions()
            return !(sessions.first?.appendedChunks().isEmpty ?? true)
        }
        #expect(forwarded)
        await pipeline.stop()
        let countAtStop = await stt.createdSessions().first?.appendedChunks().count ?? -1
        try? await Task.sleep(nanoseconds: 100_000_000)
        let countLater = await stt.createdSessions().first?.appendedChunks().count ?? -2
        #expect(countAtStop == countLater)
    }

    @Test(.timeLimit(.minutes(1)))
    func speakPlaysChunksAndEmitsSpeechEventsInOrder() async throws {
        let input = FakeAudioInput(chunks: [])
        let stt = FakeSpeechToText(script: [])
        let ttsChunks = [loudChunk(at: 0), loudChunk(at: 100_000_000)]
        let tts = FakeTextToSpeech(chunks: ttsChunks)
        let output = FakeAudioOutput()
        let pipeline = VoicePipeline(
            dependencies: .init(audioInput: input, speechToText: stt, textToSpeech: tts, audioOutput: output)
        )

        let eventsTask = Task {
            await collectEvents(
                from: pipeline.events,
                description: ".speechFinished",
                until: { $0 == .speechFinished }
            )
        }
        try await pipeline.speak("Tudo certo", locale: "pt-BR")
        let events = await eventsTask.value

        #expect(events.first == .speechStarted("Tudo certo"))
        #expect(events.last == .speechFinished)
        #expect(output.playedChunks().count == ttsChunks.count)
        #expect(tts.recordedRequests().first?.text == "Tudo certo")
    }

    @Test(.timeLimit(.minutes(1)))
    func mutedSpeakProducesNoOutput() async throws {
        let input = FakeAudioInput(chunks: [])
        let stt = FakeSpeechToText(script: [])
        let tts = FakeTextToSpeech(chunks: [loudChunk(at: 0)])
        let output = FakeAudioOutput()
        let pipeline = VoicePipeline(
            dependencies: .init(audioInput: input, speechToText: stt, textToSpeech: tts, audioOutput: output)
        )

        await pipeline.setMuted(true)
        try await pipeline.speak("segredo", locale: "pt-BR")
        #expect(output.playCount() == 0)
        #expect(tts.recordedRequests().isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func cancelDuringSpeechStopsPlayback() async throws {
        let input = FakeAudioInput(chunks: [])
        let stt = FakeSpeechToText(script: [])
        let output = FakeAudioOutput()
        let pipeline = VoicePipeline(
            dependencies: .init(audioInput: input, speechToText: stt, textToSpeech: SlowTextToSpeech(), audioOutput: output)
        )

        let speakTask = Task { try? await pipeline.speak("frase longa", locale: "pt-BR") }
        let playing = await pollingUntil { await output.isPlaying }
        #expect(playing)
        await pipeline.cancel()
        _ = await speakTask.value
        #expect(output.stopCount() >= 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func cancellingCallerTaskOfSpeakStopsPlayback() async throws {
        let input = FakeAudioInput(chunks: [])
        let stt = FakeSpeechToText(script: [])
        let output = FakeAudioOutput()
        let pipeline = VoicePipeline(
            dependencies: .init(audioInput: input, speechToText: stt, textToSpeech: SlowTextToSpeech(), audioOutput: output)
        )

        let speakTask = Task { try? await pipeline.speak("frase longa", locale: "pt-BR") }
        let playing = await pollingUntil { await output.isPlaying }
        #expect(playing)
        speakTask.cancel()
        _ = await speakTask.value
        let stopped = await pollingUntil {
            let speaking = await pipeline.isSpeakingNow
            return output.stopCount() >= 1 && !speaking
        }
        #expect(stopped)
    }

    @Test(.timeLimit(.minutes(1)))
    func bargeInDuringTTSSStopsPlaybackAndEmitsEvent() async throws {
        // Controlled microphone + open TTS stream guarantee that the loud
        // barge-in chunk arrives while playback is genuinely in flight,
        // eliminating the race where FakeAudioInput/FakeTextToSpeech both
        // finished before noteLevel() could observe isSpeaking == true.
        let input = ControlledAudioInput()
        let stt = FakeSpeechToText(script: [])
        let output = FakeAudioOutput()
        let config = VoiceEndpointingConfiguration(echoSuppressionWindow: .zero)
        // The sustain time runs on a clock the test moves, and each chunk is awaited until the pipeline has
        // handled it (as in `oneLoudLevelSampleDoesNotBargeInButSustainedSpeechDoes`): the outcome does not
        // depend on real sleeps, so a busy machine cannot make the speech look too short.
        let clock = SteppedVoicePipelineClock()
        let pipeline = VoicePipeline(
            dependencies: .init(audioInput: input, speechToText: stt, textToSpeech: SlowTextToSpeech(), audioOutput: output),
            configuration: config,
            clock: clock
        )

        let eventsStream = await pipeline.events
        let eventsTask = Task {
            await collectEvents(
                from: eventsStream,
                timeout: .seconds(60),
                description: ".speechFinished after .bargeInDetected",
                until: { $0 == .speechFinished }
            )
        }

        try await pipeline.start(locale: "pt-BR", format: testFormat)
        input.emit(silentChunk(at: 0))

        let speakTask = Task { try? await pipeline.speak("estou falando", locale: "pt-BR") }
        let playing = await pollingUntil { await output.isPlaying }
        #expect(playing)

        // Taken once, before any chunk, so no level can be missed.
        var levels = await pipeline.level.makeAsyncIterator()
        for index in 1...3 {
            // 90 ms between chunks, as before: the third one is the first past the 150 ms minimum.
            if index > 1 { clock.advance(by: .milliseconds(90)) }
            input.emit(loudChunk(at: UInt64(index) * 100_000_000))
            while let level = await levels.next() {
                if level > 0.08 { break }
            }
            _ = await pipeline.isSpeakingNow
        }

        let events = await eventsTask.value
        let stopCountAfterBargeIn = output.stopCount()
        // If barge-in failed (e.g. under a mutation), cancel speakTask and
        // tear down the pipeline before awaiting so the test fails promptly
        // instead of hanging on SlowTextToSpeech.
        await pipeline.cancel()
        speakTask.cancel()
        _ = await speakTask.value

        #expect(events.filter { $0 == .bargeInDetected }.count == 1)
        #expect(events.filter { $0 == .speechFinished }.count == 1)
        if let bargeIdx = events.firstIndex(of: .bargeInDetected),
           let finishIdx = events.firstIndex(of: .speechFinished) {
            #expect(bargeIdx < finishIdx)
        }
        #expect(stopCountAfterBargeIn == 1)
        await pipeline.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func oneLoudLevelSampleDoesNotBargeInButSustainedSpeechDoes() async throws {
        // The sustain time is measured on a clock the test moves, and each chunk is awaited until the pipeline has
        // handled it, so the outcome never depends on how busy the machine is (it used to use real sleeps and
        // could hang on a level it started listening for too late).
        let input = ControlledAudioInput()
        let stt = FakeSpeechToText(script: [])
        let output = FakeAudioOutput()
        let clock = SteppedVoicePipelineClock()
        let pipeline = VoicePipeline(
            dependencies: .init(audioInput: input, speechToText: stt, textToSpeech: SlowTextToSpeech(), audioOutput: output),
            configuration: VoiceEndpointingConfiguration(
                echoSuppressionWindow: .zero,
                bargeInMinimumSpeechDuration: .milliseconds(150)
            ),
            clock: clock
        )
        let speakTask = Task { try? await pipeline.speak("estou falando", locale: "pt-BR") }
        try await pipeline.start(locale: "pt-BR", format: testFormat)
        let eventsStream = await pipeline.events
        let eventsTask = Task {
            await collectEvents(from: eventsStream, description: ".bargeInDetected", until: { $0 == .bargeInDetected })
        }
        #expect(await pollingUntil { await output.isPlaying })

        // Taken once, before any chunk, so no level can be missed.
        var levels = await pipeline.level.makeAsyncIterator()
        /// Sends a loud chunk and returns once the pipeline has finished with it. The level is published just
        /// before the barge-in check, with no suspension between them, so a call into the pipeline's own
        /// isolation can only run after that check.
        func emitLoudAndWaitUntilHandled(at nanos: UInt64) async {
            input.emit(loudChunk(at: nanos), includeLevel: false)
            while let level = await levels.next() {
                if level > 0.08 { break }
            }
            _ = await pipeline.isSpeakingNow
        }

        await emitLoudAndWaitUntilHandled(at: 100_000_000)
        #expect(output.stopCount() == 0, "one loud sample must not barge in")

        clock.advance(by: .milliseconds(80))
        await emitLoudAndWaitUntilHandled(at: 200_000_000)
        #expect(output.stopCount() == 0, "80 ms of speech is below the 150 ms minimum")

        clock.advance(by: .milliseconds(80))
        await emitLoudAndWaitUntilHandled(at: 300_000_000)
        let events = await eventsTask.value
        await pipeline.cancel()
        speakTask.cancel()
        _ = await speakTask.value
        #expect(events.contains(.bargeInDetected), "160 ms of sustained speech must barge in")
        await pipeline.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func echoDuringSuppressionWindowDoesNotBargeIn() async throws {
        // Non-vacuous echo suppression test: controlled mic + open TTS stream
        // ensure the loud chunk arrives WHILE output.isPlaying is true inside
        // the suppression window.
        let input = ControlledAudioInput()
        let stt = FakeSpeechToText(script: [])
        let output = FakeAudioOutput()
        let config = VoiceEndpointingConfiguration(
            echoSuppressionWindow: .seconds(60)
        )
        let pipeline = VoicePipeline(
            dependencies: .init(audioInput: input, speechToText: stt, textToSpeech: SlowTextToSpeech(), audioOutput: output),
            configuration: config
        )

        try await pipeline.start(locale: "pt-BR", format: testFormat)
        let speakTask = Task { try? await pipeline.speak("eco eco", locale: "pt-BR") }
        let playing = await pollingUntil { await output.isPlaying }
        #expect(playing)

        input.emit(loudChunk(at: 0))
        input.emit(loudChunk(at: 50_000_000))
        try? await Task.sleep(nanoseconds: 100_000_000)
        #expect(output.stopCount() == 0)
        #expect(await pipeline.isSpeakingNow)

        await pipeline.stop()
        await pipeline.stopSpeaking()
        speakTask.cancel()
        _ = await speakTask.value
        #expect(output.stopCount() == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func echoOfTheOwnVoiceDoesNotBargeInButThePersonTalkingOverDoes() async throws {
        // #29, end to end through the pipeline and without audio: TTS is playing, the microphone hears
        // the reply at 0.12 to 0.18 RMS (above `speechThreshold`, as with "Reduzir ruído" off) for two
        // seconds past the suppression window, and nothing interrupts. Then the person speaks over it
        // at 0.46 RMS and the reply stops. Time runs on a clock the test moves, 20 ms per chunk, and
        // each chunk is awaited until the pipeline has handled it.
        let input = ControlledAudioInput()
        let stt = FakeSpeechToText(script: [])
        let output = FakeAudioOutput()
        let clock = SteppedVoicePipelineClock()
        let pipeline = VoicePipeline(
            dependencies: .init(audioInput: input, speechToText: stt, textToSpeech: SlowTextToSpeech(), audioOutput: output),
            configuration: .default,
            clock: clock
        )
        try await pipeline.start(locale: "pt-BR", format: testFormat)
        let eventsStream = await pipeline.events
        let eventsTask = Task {
            await collectEvents(from: eventsStream, description: ".bargeInDetected", until: { $0 == .bargeInDetected })
        }
        let speakTask = Task { try? await pipeline.speak("vou abrir a Calculadora", locale: "pt-BR") }
        #expect(await pollingUntil { await output.isPlaying })

        var levels = await pipeline.level.makeAsyncIterator()
        var nanos: UInt64 = 0
        func emitAndWaitUntilHandled(amplitude: Int16) async {
            clock.advance(by: .milliseconds(20))
            nanos += 20_000_000
            input.emit(pcmChunk(amplitude: amplitude, hostTimeNanos: nanos, samples: 320), includeLevel: false)
            _ = await levels.next()
            _ = await pipeline.isSpeakingNow
        }

        // Echo: syllables of 4_000 and 6_000 (0.12 and 0.18 RMS), from the first chunk of the reply.
        for index in 0..<115 {
            await emitAndWaitUntilHandled(amplitude: index % 6 < 3 ? 4_000 : 6_000)
        }
        #expect(output.stopCount() == 0, "the echo of the reply must not interrupt it")
        #expect(await pipeline.isSpeakingNow)

        // The person: 15_000 (0.46 RMS), more than twice the loudest echo.
        for _ in 0..<12 {
            await emitAndWaitUntilHandled(amplitude: 15_000)
            if output.stopCount() > 0 { break }
        }
        let events = await eventsTask.value
        #expect(events.contains(.bargeInDetected), "the person talking over the reply must interrupt it")
        #expect(output.stopCount() == 1)
        #expect(await !pipeline.isSpeakingNow)

        await pipeline.cancel()
        speakTask.cancel()
        _ = await speakTask.value
    }

    @Test(.timeLimit(.minutes(1)))
    func theReplyHeardByTheMicrophoneOpensNoTurnButThePersonAfterItDoes() async throws {
        // Residual risk: listening that silence ends (not held to talk), with nothing cancelling
        // the echo, the microphone hears the reply. It must neither open a turn (`userSpeechStarted`, then
        // `endpointReached` at its pauses) nor reach the recognizer. Once the reply is over, a person who
        // speaks opens the turn as before, and the recognizer hears only them.
        let harness = ReplyOverMicrophone()
        try await harness.startListening(heldToTalk: false)
        let eventsStream = await harness.pipeline.events
        let eventsTask = Task {
            await collectEvents(from: eventsStream, description: ".endpointReached", until: { $0 == .endpointReached })
        }
        let pipeline = harness.pipeline
        let speakTask = Task { try? await pipeline.speak("vou abrir a Calculadora", locale: "pt-BR") }
        #expect(await pollingUntil { await harness.output.isPlaying })

        await harness.emitEcho(chunks: 60)
        // A pause between two sentences of the reply, longer than the 700 ms of silence that end a turn.
        await harness.emit(amplitude: 0, count: 50)
        await harness.emitEcho(chunks: 40)
        #expect(harness.output.stopCount() == 0, "the echo of the reply must not interrupt it")
        // The reply ends (stopped here; ending on its own takes the same path: nobody talked over it).
        await harness.pipeline.stopSpeaking()
        await harness.emit(amplitude: 0, count: 10)

        // The person, after the reply: 300 ms of speech at 0.37 RMS, then silence.
        await harness.emit(amplitude: 12_000, count: 15)
        await harness.emit(amplitude: 0, count: 45)

        let events = await eventsTask.value
        #expect(events == [.speechStarted("vou abrir a Calculadora"), .speechFinished, .userSpeechStarted, .endpointReached])
        #expect(await harness.recognizerChunks(of: [4_000, 6_000]) == 0, "the reply must not reach the recognizer")
        #expect(await harness.recognizerChunks(of: [12_000]) == 15, "all of the person's words must")

        await harness.pipeline.cancel()
        speakTask.cancel()
        _ = await speakTask.value
    }

    @Test(.timeLimit(.minutes(1)))
    func aPersonTalkingOverTheReplyOpensTheTurnWithTheirFirstWords() async throws {
        // The gate still lets the person in: talking over the reply interrupts it, and only then does the
        // turn open. What was held while the reply played gives the recognizer the start of their words,
        // which came before the barge-in could be decided, and at most a moment of the reply.
        let harness = ReplyOverMicrophone()
        try await harness.startListening(heldToTalk: false)
        let eventsStream = await harness.pipeline.events
        let eventsTask = Task {
            await collectEvents(from: eventsStream, description: ".endpointReached", until: { $0 == .endpointReached })
        }
        let pipeline = harness.pipeline
        let speakTask = Task { try? await pipeline.speak("vou abrir a Calculadora", locale: "pt-BR") }
        #expect(await pollingUntil { await harness.output.isPlaying })

        await harness.emitEcho(chunks: 115)
        // The person at 0.46 RMS, more than twice the loudest echo, for 400 ms; then silence.
        await harness.emit(amplitude: 15_000, count: 20)
        await harness.emit(amplitude: 0, count: 45)

        let events = await eventsTask.value
        #expect(events == [
            .speechStarted("vou abrir a Calculadora"), .bargeInDetected, .speechFinished, .userSpeechStarted, .endpointReached,
        ])
        #expect(harness.output.stopCount() == 1)
        #expect(await harness.recognizerChunks(of: [15_000]) == 20, "every chunk of the person, the first ones included")
        #expect(await harness.recognizerChunks(of: [4_000, 6_000]) <= 20, "of the reply, at most the 400 ms held last")

        await harness.pipeline.cancel()
        speakTask.cancel()
        _ = await speakTask.value
    }

    @Test(.timeLimit(.minutes(1)))
    func heldToTalkWhatTheMicrophoneHearsDuringTheReplyStillReachesTheRecognizer() async throws {
        // Holding the shortcut, the key opened the turn: nothing is held back while a reply plays, not even a
        // person talking too softly to interrupt it.
        let harness = ReplyOverMicrophone()
        try await harness.startListening(heldToTalk: true)
        let pipeline = harness.pipeline
        let speakTask = Task { try? await pipeline.speak("vou abrir a Calculadora", locale: "pt-BR") }
        #expect(await pollingUntil { await harness.output.isPlaying })

        await harness.emit(amplitude: 3_000, count: 20)
        #expect(await pollingUntil { await harness.recognizerChunks(of: [3_000]) == 20 })
        #expect(harness.output.stopCount() == 0)

        await harness.pipeline.cancel()
        speakTask.cancel()
        _ = await speakTask.value
    }

    @Test(.timeLimit(.minutes(1)))
    func aStartCancelledWhileTheMicrophoneOpensClosesItInsteadOfListening() async throws {
        // 21/12/2026: a tap on the shortcut cancels the start while the audio input is opening. When the cancel
        // comes too late for the input itself (the engine was already starting), its stream comes back anyway;
        // the pipeline must close the microphone at once instead of listening until the caller's stop.
        let input = GatedAudioInput()
        let stt = FakeSpeechToText(script: [])
        let pipeline = VoicePipeline(dependencies: .init(audioInput: input, speechToText: stt), configuration: .default)
        let start = Task { try await pipeline.start(locale: "pt-BR", format: testFormat) }
        #expect(await pollingUntil { input.isStarting })
        start.cancel()
        input.release()

        await #expect(throws: CancellationError.self) { try await start.value }
        #expect(await !pipeline.isListeningNow)
        #expect(input.stopCount == 1, "the microphone the input opened is closed by the start itself")
        #expect(await stt.createdSessions().first?.wasCancelled() == true)
    }

    @Test(.timeLimit(.minutes(1)))
    func concurrentStartOpensOneSessionAndStopDuringStartAborts() async throws {
        actor SlowSTT: SpeechToTextProvider {
            nonisolated let id = ProviderID(rawValue: "slow-stt")
            nonisolated let kind = ProviderKind.speechToText
            nonisolated let displayName = "Slow STT"
            nonisolated let capabilities: Set<Capability> = [.speechToText, .streamingSpeechToText]
            private(set) var makeSessionCalls = 0
            private(set) var sessions: [FakeSpeechToTextSession] = []
            private var gates: [CheckedContinuation<Void, Never>] = []
            private var released = false

            func supportedLocales() async -> [String] { ["pt-BR"] }
            func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
                makeSessionCalls += 1
                if !released {
                    await withCheckedContinuation { gates.append($0) }
                }
                let session = FakeSpeechToTextSession(script: [])
                sessions.append(session)
                return session
            }
            func release() {
                released = true
                let pending = gates
                gates.removeAll()
                for gate in pending {
                    gate.resume()
                }
            }
        }

        // Case 1: two concurrent start() calls open only one session.
        let stt1 = SlowSTT()
        let input1 = FakeAudioInput(chunks: [])
        let pipeline1 = VoicePipeline(dependencies: .init(audioInput: input1, speechToText: stt1))
        let s1 = Task { try? await pipeline1.start(locale: "pt-BR", format: testFormat) }
        let s2 = Task { try? await pipeline1.start(locale: "pt-BR", format: testFormat) }
        let entered = await pollingUntil { await stt1.makeSessionCalls >= 1 }
        #expect(entered)
        await stt1.release()
        _ = await s1.value
        _ = await s2.value
        #expect(await stt1.makeSessionCalls == 1)
        #expect(input1.recordedConfigurations().count == 1)
        await pipeline1.stop()

        // Case 2: stop() during start() aborts without publishing listening state.
        let stt2 = SlowSTT()
        let input2 = FakeAudioInput(chunks: [])
        let pipeline2 = VoicePipeline(dependencies: .init(audioInput: input2, speechToText: stt2))
        let s3 = Task { try? await pipeline2.start(locale: "pt-BR", format: testFormat) }
        let entered2 = await pollingUntil { await stt2.makeSessionCalls >= 1 }
        #expect(entered2)
        await pipeline2.stop()
        await stt2.release()
        _ = await s3.value
        #expect(!(await pipeline2.isListeningNow))
        #expect(input2.recordedConfigurations().isEmpty)
        let sessions2 = await stt2.sessions
        #expect(sessions2.first?.wasCancelled() == true)
    }

    @Test(.timeLimit(.minutes(1)))
    func delayedFinalTranscriptArrivesBeforeEndpoint() async throws {
        // Reproduces probe A (B3): provider delivers final 300 ms
        // after finishInput(); pipeline must wake and emit it BEFORE
        // .endpointReached.
        final class DelayedFinalSession: SpeechToTextSession, @unchecked Sendable {
            let transcripts: AsyncThrowingStream<Transcript, Error>
            private let continuation: AsyncThrowingStream<Transcript, Error>.Continuation
            init() {
                var cont: AsyncThrowingStream<Transcript, Error>.Continuation?
                self.transcripts = AsyncThrowingStream { cont = $0 }
                self.continuation = cont!
            }
            func append(_ chunk: AudioChunk) async throws {}
            func finishInput() async throws {
                let cont = continuation
                Task {
                    try? await Task.sleep(for: .milliseconds(300))
                    cont.yield(makeTranscript(text: "final atrasado", isFinal: true))
                }
            }
            func cancel() async {
                continuation.finish()
            }
        }
        actor DelayedFinalSTT: SpeechToTextProvider {
            nonisolated let id = ProviderID(rawValue: "delayed-stt")
            nonisolated let kind = ProviderKind.speechToText
            nonisolated let displayName = "Delayed STT"
            nonisolated let capabilities: Set<Capability> = [.speechToText, .streamingSpeechToText]
            func supportedLocales() async -> [String] { ["pt-BR"] }
            func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
                DelayedFinalSession()
            }
        }

        let input = FakeAudioInput(chunks: speechRun() + [
            silentChunk(at: 400_000_000),
            silentChunk(at: 1_200_000_000),
        ])
        // The drain limit is not what this test checks (the final does arrive): an hour, so a stalled machine cannot
        // end the wait before the 300 ms task has run. A pipeline that did not wake on the final would hit the
        // test's time limit instead.
        let config = VoiceEndpointingConfiguration(finalDrainTimeout: .seconds(3_600))
        let pipeline = VoicePipeline(
            dependencies: .init(audioInput: input, speechToText: DelayedFinalSTT()),
            configuration: config
        )

        let eventsTask = Task {
            await collectEvents(
                from: pipeline.events,
                timeout: .seconds(60),
                description: ".endpointReached",
                until: { $0 == .endpointReached }
            )
        }
        try await pipeline.start(locale: "pt-BR", format: testFormat)
        let events = await eventsTask.value

        let finals = events.compactMap { event -> String? in
            guard case let .transcript(t) = event, t.isFinal else { return nil }
            return t.text
        }
        #expect(finals == ["final atrasado"])
        #expect(events.last == .endpointReached)
        await pipeline.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func stopDuringSpeechStopsPlaybackAndEmitsSpeechFinishedOnce() async throws {
        let input = ControlledAudioInput()
        let stt = FakeSpeechToText(script: [])
        let output = FakeAudioOutput()
        let pipeline = VoicePipeline(
            dependencies: .init(audioInput: input, speechToText: stt, textToSpeech: SlowTextToSpeech(), audioOutput: output)
        )

        let eventsStream = await pipeline.events
        let eventsTask = Task {
            await collectEvents(
                from: eventsStream,
                timeout: .seconds(60),
                description: ".speechFinished after stop()",
                until: { $0 == .speechFinished }
            )
        }

        let speakTask = Task { try? await pipeline.speak("falando longo", locale: "pt-BR") }
        let playing = await pollingUntil { await output.isPlaying }
        #expect(playing)

        await pipeline.stop()
        let stopCountAfterStop = output.stopCount()
        // Guarantee termination under mutation (e.g. if stop() fails to stop
        // speech) so the test records a failure instead of hanging.
        await pipeline.stopSpeaking()
        speakTask.cancel()
        _ = await speakTask.value
        let events = await eventsTask.value

        #expect(stopCountAfterStop == 1)
        #expect(events.filter { $0 == .speechFinished }.count == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func startFailureInAudioInputCancelsCreatedSession() async throws {
        final class FailingAudioInput: AudioInput, @unchecked Sendable {
            var level: AsyncStream<Float> { AsyncStream { $0.finish() } }
            func start(_ config: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> {
                throw VersaillesError.providerUnavailable("no mic")
            }
            func stop() async {}
        }

        let stt = FakeSpeechToText(script: [])
        let pipeline = VoicePipeline(
            dependencies: .init(audioInput: FailingAudioInput(), speechToText: stt)
        )

        do {
            try await pipeline.start(locale: "pt-BR", format: testFormat)
            Issue.record("Expected start() to throw")
        } catch let error as VersaillesError {
            guard case .providerUnavailable = error else {
                Issue.record("Expected .providerUnavailable, got \(error)")
                return
            }
        }
        let sessions = await stt.createdSessions()
        #expect(sessions.count == 1)
        #expect(sessions.first?.wasCancelled() == true)
        #expect(!(await pipeline.isListeningNow))
    }

    @Test(.timeLimit(.minutes(1)))
    func transcriptStreamErrorDoesNotEmitFakeEmptyTranscript() async throws {
        final class FailingTranscriptSession: SpeechToTextSession, @unchecked Sendable {
            let transcripts: AsyncThrowingStream<Transcript, Error>
            init() {
                self.transcripts = AsyncThrowingStream { cont in
                    cont.finish(throwing: VersaillesError.network("dropped"))
                }
            }
            func append(_ chunk: AudioChunk) async throws {}
            func finishInput() async throws {}
            func cancel() async {}
        }
        actor FailingSTT: SpeechToTextProvider {
            nonisolated let id = ProviderID(rawValue: "failing-stt")
            nonisolated let kind = ProviderKind.speechToText
            nonisolated let displayName = "Failing STT"
            nonisolated let capabilities: Set<Capability> = [.speechToText, .streamingSpeechToText]
            func supportedLocales() async -> [String] { ["pt-BR"] }
            func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
                FailingTranscriptSession()
            }
        }

        let input = FakeAudioInput(chunks: [
            loudChunk(at: 0),
            silentChunk(at: 100_000_000),
            silentChunk(at: 900_000_000),
        ])
        let pipeline = VoicePipeline(dependencies: .init(audioInput: input, speechToText: FailingSTT()))
        let errorsStream = await pipeline.errors
        let errorTask = Task {
            await withTaskGroup(of: (error: VersaillesError?, timedOut: Bool).self) { group in
                group.addTask {
                    for await err in errorsStream {
                        return (err, false)
                    }
                    return (nil, false)
                }
                group.addTask {
                    do {
                        try await Task.sleep(for: .seconds(60))
                        return (nil, true)
                    } catch {
                        return (nil, false)
                    }
                }
                let first = await group.next() ?? (nil, true)
                group.cancelAll()
                if first.timedOut {
                    Issue.record("Timed out waiting for transcript stream error on pipeline.errors")
                }
                return first.error
            }
        }
        try await pipeline.start(locale: "pt-BR", format: testFormat)
        let emittedError = await errorTask.value
        #expect(emittedError == .network("dropped"))
        #expect(!(await pipeline.isListeningNow))
        await pipeline.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func terminalTranscriptFailurePublishesExactlyOnce() async throws {
        final class TerminalFailureSession: SpeechToTextSession, @unchecked Sendable {
            let transcripts: AsyncThrowingStream<Transcript, Error>
            private let continuation: AsyncThrowingStream<Transcript, Error>.Continuation

            init() {
                var continuation: AsyncThrowingStream<Transcript, Error>.Continuation?
                self.transcripts = AsyncThrowingStream { continuation = $0 }
                self.continuation = continuation!
            }

            func append(_ chunk: AudioChunk) async throws {
                continuation.finish(throwing: VersaillesError.network("terminal"))
                try? await Task.sleep(for: .milliseconds(100))
                throw VersaillesError.network("terminal")
            }

            func finishInput() async throws {}

            func cancel() async {}
        }
        actor TerminalFailureSTT: SpeechToTextProvider {
            nonisolated let id = ProviderID(rawValue: "terminal-failure-stt")
            nonisolated let kind = ProviderKind.speechToText
            nonisolated let displayName = "Terminal Failure STT"
            nonisolated let capabilities: Set<Capability> = [.speechToText, .streamingSpeechToText]
            let session = TerminalFailureSession()
            func supportedLocales() async -> [String] { ["pt-BR"] }
            func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession { session }
        }

        let input = ControlledAudioInput()
        let stt = TerminalFailureSTT()
        let pipeline = VoicePipeline(dependencies: .init(audioInput: input, speechToText: stt))
        let errorsStream = await pipeline.errors
        let published = WaitReceivedCounter()
        let errorsTask = Task {
            var errors: [VersaillesError] = []
            for await error in errorsStream {
                errors.append(error)
                published.increment()
                if errors.count == 2 { break }
            }
            return errors
        }

        try await pipeline.start(locale: "pt-BR", format: testFormat)
        input.emit(loudChunk(at: 0))
        // The first failure is awaited, not guessed at with a sleep: stopping before it was published
        // would make "exactly once" fail for being zero. A hang here is cut by the time limit.
        while published.value < 1 { await Task.yield() }
        input.emit(loudChunk(at: 100_000_000))
        // Nothing more must be published: only here is a pause the right tool (it can only let a
        // duplicate show up, never hide the first error).
        try? await Task.sleep(for: .milliseconds(100))
        await pipeline.stop()
        errorsTask.cancel()
        let errors = await errorsTask.value

        #expect(errors == [.network("terminal")])
    }

    @Test(.timeLimit(.minutes(1)))
    func finishInputFailureEmitsErrorAndStopsListening() async throws {
        // Reproduces R3b: when finishInput() throws (e.g. drain
        // timeout), the pipeline must NOT swallow the error with try? — it
        // must stop listening cleanly (isListeningNow == false, mic stopped,
        // session cancelled), emit the error on pipeline.errors, avoid
        // emitting .endpointReached, and allow a fresh start() afterward.
        final class FailingFinishSession: SpeechToTextSession, @unchecked Sendable {
            let transcripts: AsyncThrowingStream<Transcript, Error>
            private let continuation: AsyncThrowingStream<Transcript, Error>.Continuation
            private let lock = NSLock()
            private var cancelled = false
            private var appended = 0
            private let errorToThrow: VersaillesError?

            init(errorToThrow: VersaillesError?) {
                self.errorToThrow = errorToThrow
                var cont: AsyncThrowingStream<Transcript, Error>.Continuation?
                self.transcripts = AsyncThrowingStream { cont = $0 }
                self.continuation = cont!
            }

            func append(_ chunk: AudioChunk) async throws {
                recordAppend()
            }

            func finishInput() async throws {
                if let errorToThrow {
                    throw errorToThrow
                }
            }

            func cancel() async {
                markCancelled()
                continuation.finish()
            }

            private func recordAppend() {
                lock.lock()
                appended += 1
                lock.unlock()
            }

            private func markCancelled() {
                lock.lock()
                cancelled = true
                lock.unlock()
            }

            func wasCancelled() -> Bool {
                lock.lock()
                defer { lock.unlock() }
                return cancelled
            }

            func appendedCount() -> Int {
                lock.lock()
                defer { lock.unlock() }
                return appended
            }
        }

        actor FailFirstFinishSTT: SpeechToTextProvider {
            nonisolated let id = ProviderID(rawValue: "fail-first-finish-stt")
            nonisolated let kind = ProviderKind.speechToText
            nonisolated let displayName = "Fail First Finish STT"
            nonisolated let capabilities: Set<Capability> = [.speechToText, .streamingSpeechToText]
            private(set) var sessions: [FailingFinishSession] = []

            func supportedLocales() async -> [String] { ["pt-BR"] }
            func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
                let err: VersaillesError? = sessions.isEmpty
                    ? .providerUnavailable("SpeechAnalyzer results drain timed out")
                    : nil
                let session = FailingFinishSession(errorToThrow: err)
                sessions.append(session)
                return session
            }
        }

        let input = ControlledAudioInput()
        let stt = FailFirstFinishSTT()
        let pipeline = VoicePipeline(dependencies: .init(audioInput: input, speechToText: stt))

        let eventsStream = await pipeline.events
        let errorsStream = await pipeline.errors
        let errorTask = Task {
            await withTaskGroup(of: (error: VersaillesError?, timedOut: Bool).self) { group in
                group.addTask {
                    for await err in errorsStream {
                        return (err, false)
                    }
                    return (nil, false)
                }
                group.addTask {
                    do {
                        try await Task.sleep(for: .seconds(60))
                        return (nil, true)
                    } catch {
                        return (nil, false)
                    }
                }
                let first = await group.next() ?? (nil, true)
                group.cancelAll()
                if first.timedOut {
                    Issue.record("Timed out waiting for finishInput() error on pipeline.errors")
                }
                return first.error
            }
        }
        let endpointProbe = Task {
            var sawEndpoint = false
            await withTaskGroup(of: Bool.self) { group in
                group.addTask {
                    for await event in eventsStream {
                        if event == .endpointReached { return true }
                    }
                    return false
                }
                group.addTask {
                    try? await Task.sleep(for: .milliseconds(300))
                    return false
                }
                sawEndpoint = await group.next() ?? false
                group.cancelAll()
            }
            return sawEndpoint
        }

        try await pipeline.start(locale: "pt-BR", format: testFormat)
        for chunk in speechRun() { input.emit(chunk) }
        input.emit(silentChunk(at: 400_000_000))
        input.emit(silentChunk(at: 1_200_000_000))

        let emittedError = await errorTask.value
        let isListeningAfterError = await pipeline.isListeningNow
        let sessionsAfterError = await stt.sessions
        let sawEndpoint = await endpointProbe.value

        #expect(emittedError == .providerUnavailable("SpeechAnalyzer results drain timed out"))
        #expect(!isListeningAfterError)
        #expect(sessionsAfterError.count == 1)
        #expect(sessionsAfterError.first?.wasCancelled() == true)
        #expect(!sawEndpoint)

        // Emit another chunk after the error: it must not reach the dead session.
        let countBefore = sessionsAfterError.first?.appendedCount() ?? -1
        input.emit(loudChunk(at: 1_200_000_000))
        try? await Task.sleep(for: .milliseconds(50))
        #expect(sessionsAfterError.first?.appendedCount() == countBefore)

        // Recovery: a fresh start() succeeds cleanly.
        try await pipeline.start(locale: "pt-BR", format: testFormat)
        #expect(await pipeline.isListeningNow)
        #expect(await stt.sessions.count == 2)
        await pipeline.stop()
        #expect(!(await pipeline.isListeningNow))
    }

    @Test(.timeLimit(.minutes(1)))
    func restartAfterStopWhileStartInFlightSucceeds() async throws {
        // Reproduces R1: stop() during a parked makeSession must free
        // the start slot so an immediate second start() succeeds without
        // waiting for the aborted starter, and the aborted starter must not
        // tear down or occupy the new listening session when it completes.
        actor GateFirstSTT: SpeechToTextProvider {
            nonisolated let id = ProviderID(rawValue: "gate-first-stt")
            nonisolated let kind = ProviderKind.speechToText
            nonisolated let displayName = "Gate First STT"
            nonisolated let capabilities: Set<Capability> = [.speechToText, .streamingSpeechToText]
            private(set) var makeSessionCalls = 0
            private(set) var firstSession: FakeSpeechToTextSession?
            private(set) var secondSession: FakeSpeechToTextSession?
            private var firstGate: CheckedContinuation<Void, Never>?
            private var firstReleased = false

            func supportedLocales() async -> [String] { ["pt-BR"] }
            func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
                makeSessionCalls += 1
                let call = makeSessionCalls
                if call == 1 && !firstReleased {
                    await withCheckedContinuation { firstGate = $0 }
                }
                let session = FakeSpeechToTextSession(script: [])
                if call == 1 {
                    firstSession = session
                } else {
                    secondSession = session
                }
                return session
            }
            func releaseFirst() {
                firstReleased = true
                let gate = firstGate
                firstGate = nil
                gate?.resume()
            }
        }

        let stt = GateFirstSTT()
        let input = FakeAudioInput(chunks: [])
        let pipeline = VoicePipeline(dependencies: .init(audioInput: input, speechToText: stt))

        let firstStart = Task { try? await pipeline.start(locale: "pt-BR", format: testFormat) }
        let enteredFirst = await pollingUntil { await stt.makeSessionCalls == 1 }
        #expect(enteredFirst)

        await pipeline.stop()
        // Second start() runs while the first makeSession is still parked.
        try await pipeline.start(locale: "pt-BR", format: testFormat)
        #expect(await pipeline.isListeningNow)
        #expect(await stt.makeSessionCalls == 2)
        #expect(input.recordedConfigurations().count == 1)
        #expect(input.stopCount() == 0)

        // Releasing the stale first start() must cancel only its own session
        // and leave the new active session and microphone untouched.
        await stt.releaseFirst()
        _ = await firstStart.value
        #expect(await pipeline.isListeningNow)
        #expect(input.stopCount() == 0)
        #expect(await stt.firstSession?.wasCancelled() == true)
        #expect(await stt.secondSession?.wasCancelled() == false)

        await pipeline.stop()
        #expect(!(await pipeline.isListeningNow))
        #expect(input.stopCount() == 1)
        #expect(await stt.secondSession?.wasCancelled() == true)
    }

    @Test(.timeLimit(.minutes(1)))
    func restartAfterStopWhileAudioInputStartInFlightDoesNotStopNewMic() async throws {
        // Companion to R1 for the second await window (audioInput.start):
        // when the aborted first start() returns from audioInput.start after
        // a second start() has already claimed or published listening, it must
        // cancel only its own STT session and must not call audioInput.stop().
        final class GateFirstAudioInput: AudioInput, @unchecked Sendable {
            private let lock = NSLock()
            private var startCalls = 0
            private var stopCalls = 0
            private var firstGate: CheckedContinuation<Void, Never>?
            private var firstReleased = false
            var level: AsyncStream<Float> { AsyncStream { $0.finish() } }

            func start(_ config: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> {
                let call = nextStartCall()
                if call == 1 {
                    await withCheckedContinuation { continuation in
                        lock.lock()
                        if firstReleased {
                            lock.unlock()
                            continuation.resume()
                        } else {
                            firstGate = continuation
                            lock.unlock()
                        }
                    }
                }
                return AsyncThrowingStream { $0.finish() }
            }

            func stop() async {
                incrementStopCalls()
            }

            private func incrementStopCalls() {
                lock.lock()
                stopCalls += 1
                lock.unlock()
            }

            func startCount() -> Int {
                lock.lock()
                defer { lock.unlock() }
                return startCalls
            }

            func stopCount() -> Int {
                lock.lock()
                defer { lock.unlock() }
                return stopCalls
            }

            func releaseFirst() {
                lock.lock()
                firstReleased = true
                let gate = firstGate
                firstGate = nil
                lock.unlock()
                gate?.resume()
            }

            private func nextStartCall() -> Int {
                lock.lock()
                defer { lock.unlock() }
                startCalls += 1
                return startCalls
            }
        }

        let input = GateFirstAudioInput()
        let stt = FakeSpeechToText(script: [])
        let pipeline = VoicePipeline(dependencies: .init(audioInput: input, speechToText: stt))

        let firstStart = Task { try? await pipeline.start(locale: "pt-BR", format: testFormat) }
        let enteredMic = await pollingUntil { input.startCount() == 1 }
        #expect(enteredMic)

        await pipeline.stop()
        try await pipeline.start(locale: "pt-BR", format: testFormat)
        #expect(await pipeline.isListeningNow)
        #expect(input.startCount() == 2)
        #expect(input.stopCount() == 0)

        input.releaseFirst()
        _ = await firstStart.value
        #expect(await pipeline.isListeningNow)
        #expect(input.stopCount() == 0)
        let sessions = await stt.createdSessions()
        #expect(sessions.count == 2)
        #expect(sessions[0].wasCancelled() == true)
        #expect(sessions[1].wasCancelled() == false)

        await pipeline.stop()
        #expect(input.stopCount() == 1)
        #expect(sessions[1].wasCancelled() == true)
    }

    @Test(.timeLimit(.minutes(1)))
    func restartAfterStopWhileSecondStartParkedInAudioInputDoesNotStopNewMic() async throws {
        // Promotes probe B (R5): releases the aborted first start()
        // while the second start() is STILL parked in audioInput.start (so
        // isListening == false and startingListenToken != nil). This exercises
        // the `startingListenToken == nil` guard directly and kills mutation M2.
        final class GateBothStartsAudioInput: AudioInput, @unchecked Sendable {
            private let lock = NSLock()
            private var startCalls = 0
            private var stopCalls = 0
            private var gates: [Int: CheckedContinuation<Void, Never>] = [:]
            private var released: Set<Int> = []
            var level: AsyncStream<Float> { AsyncStream { $0.finish() } }

            func start(_ config: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> {
                let call = nextStartCall()
                await withCheckedContinuation { continuation in
                    lock.lock()
                    if released.contains(call) {
                        lock.unlock()
                        continuation.resume()
                    } else {
                        gates[call] = continuation
                        lock.unlock()
                    }
                }
                return AsyncThrowingStream { $0.finish() }
            }

            func stop() async {
                recordStop()
            }

            private func recordStop() {
                lock.lock()
                stopCalls += 1
                lock.unlock()
            }

            func startCount() -> Int {
                lock.lock()
                defer { lock.unlock() }
                return startCalls
            }

            func stopCount() -> Int {
                lock.lock()
                defer { lock.unlock() }
                return stopCalls
            }

            func release(_ call: Int) {
                lock.lock()
                released.insert(call)
                let gate = gates.removeValue(forKey: call)
                lock.unlock()
                gate?.resume()
            }

            private func nextStartCall() -> Int {
                lock.lock()
                defer { lock.unlock() }
                startCalls += 1
                return startCalls
            }
        }

        let input = GateBothStartsAudioInput()
        let stt = FakeSpeechToText(script: [])
        let pipeline = VoicePipeline(dependencies: .init(audioInput: input, speechToText: stt))

        let firstStart = Task { try? await pipeline.start(locale: "pt-BR", format: testFormat) }
        let enteredFirst = await pollingUntil { input.startCount() == 1 }
        #expect(enteredFirst)

        await pipeline.stop()
        let secondStart = Task { try? await pipeline.start(locale: "pt-BR", format: testFormat) }
        let enteredSecond = await pollingUntil { input.startCount() == 2 }
        #expect(enteredSecond)
        // Second start is still parked: isListening == false, startingListenToken != nil.
        #expect(!(await pipeline.isListeningNow))

        // Release the aborted first start while the second is STILL parked.
        input.release(1)
        _ = await firstStart.value
        // Mutation M2 (dropping `startingListenToken == nil`) fails right here.
        #expect(input.stopCount() == 0)
        let sessionsMid = await stt.createdSessions()
        #expect(sessionsMid.count == 2)
        #expect(sessionsMid[0].wasCancelled() == true)
        #expect(sessionsMid[1].wasCancelled() == false)

        // Now let the second start publish listening normally.
        input.release(2)
        _ = await secondStart.value
        #expect(await pipeline.isListeningNow)
        #expect(input.stopCount() == 0)
        #expect(sessionsMid[1].wasCancelled() == false)

        await pipeline.stop()
        #expect(!(await pipeline.isListeningNow))
        #expect(input.stopCount() == 1)
        #expect(sessionsMid[1].wasCancelled() == true)
    }

    @Test(.timeLimit(.minutes(1)))
    func stopReturnsPromptlyWhenFinishInputIsStuck() async throws {
        // Reproduces R4: an uncooperative finishInput() inside
        // listenTask must not hold stop() past the 500 ms teardown budget.
        final class StuckFinishSession: SpeechToTextSession, @unchecked Sendable {
            let transcripts: AsyncThrowingStream<Transcript, Error>
            let finishLatch = LoopLatch()
            private let continuation: AsyncThrowingStream<Transcript, Error>.Continuation
            init() {
                var cont: AsyncThrowingStream<Transcript, Error>.Continuation?
                self.transcripts = AsyncThrowingStream { cont = $0 }
                self.continuation = cont!
            }
            func append(_ chunk: AudioChunk) async throws {}
            func finishInput() async throws {
                // Ignore cancellation until the test explicitly releases the provider.
                await finishLatch.enterAndWait()
            }
            func cancel() async {
                continuation.finish()
            }
        }
        actor StuckFinishSTT: SpeechToTextProvider {
            nonisolated let id = ProviderID(rawValue: "stuck-finish-stt")
            nonisolated let kind = ProviderKind.speechToText
            nonisolated let displayName = "Stuck Finish STT"
            nonisolated let capabilities: Set<Capability> = [.speechToText, .streamingSpeechToText]
            let session = StuckFinishSession()
            func supportedLocales() async -> [String] { ["pt-BR"] }
            func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
                session
            }
        }

        let stt = StuckFinishSTT()
        defer { Task { await stt.session.finishLatch.open() } }
        let input = FakeAudioInput(chunks: speechRun() + [
            silentChunk(at: 400_000_000),
            silentChunk(at: 1_200_000_000),
        ])
        let clock = ManualVoicePipelineClock()
        let pipeline = VoicePipeline(
            dependencies: .init(audioInput: input, speechToText: stt),
            configuration: .default,
            clock: clock
        )

        try await pipeline.start(locale: "pt-BR", format: testFormat)
        #expect(await stt.session.finishLatch.waitUntilEntered())

        let stopReturned = await withTaskGroup(of: Bool.self) { group in
            group.addTask { await pipeline.stop(); return true }
            group.addTask {
                try? await Task.sleep(for: .seconds(60))
                return false
            }
            let returned = await group.next() ?? false
            group.cancelAll()
            return returned
        }
        // The provider remains stuck: returning here proves stop() did not await it.
        #expect(stopReturned)
        #expect(!(await pipeline.isListeningNow))
        #expect(clock.recordedTimeouts().contains(.milliseconds(500)))
        await stt.session.finishLatch.open()
    }

    @Test(.timeLimit(.minutes(1)))
    func levelStreamPublishesInputLevels() async throws {
        let input = FakeAudioInput(chunks: [loudChunk(at: 0), silentChunk(at: 100_000_000)])
        let stt = FakeSpeechToText(script: [])
        let pipeline = VoicePipeline(dependencies: .init(audioInput: input, speechToText: stt))

        let levelStream = await pipeline.level
        // Wait until both loud and silent levels are observed because both
        // `audioInput.level` and chunk RMS feed `pipeline.level`.
        let collect = Task {
            await withTaskGroup(of: (levels: [Float], timedOut: Bool).self) { group in
                group.addTask {
                    var levels: [Float] = []
                    for await value in levelStream {
                        levels.append(value)
                        if levels.contains(where: { $0 > 0.1 }) && levels.contains(where: { $0 == 0 }) {
                            break
                        }
                    }
                    return (levels, false)
                }
                group.addTask {
                    do {
                        try await Task.sleep(for: .seconds(60))
                        return ([], true)
                    } catch {
                        return ([], false)
                    }
                }
                let first = await group.next() ?? ([], true)
                group.cancelAll()
                if first.timedOut {
                    Issue.record("Timed out waiting for both loud and silent level samples")
                }
                return first.levels
            }
        }
        try await pipeline.start(locale: "pt-BR", format: testFormat)
        let levels = await collect.value
        #expect(levels.count >= 2)
        #expect(levels.contains { $0 > 0.1 })
        #expect(levels.contains { $0 == 0 })
        await pipeline.stop()
    }
}

private struct GrowingReplyFixture: IncrementalSpeechProvider {
    let id = ProviderID(rawValue: "fixture")
    let kind = ProviderKind.textToSpeech
    let displayName = "Fixture"
    let capabilities: Set<Capability> = [.textToSpeech, .streamingOutput]

    func synthesize(_ text: String, voice: String?, locale: String) -> AsyncThrowingStream<AudioChunk, Error> {
        AsyncThrowingStream { $0.finish(throwing: VersaillesError.unsupported("Expected incremental input")) }
    }

    func synthesize(_ pieces: AsyncThrowingStream<String, Error>, voice: String?) -> AsyncThrowingStream<AudioChunk, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await _ in pieces {
                        continuation.yield(pcmChunk(amplitude: 0, hostTimeNanos: 0))
                    }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

@Test func growingReplyReusesPlayback() async throws {
    let output = FakeAudioOutput()
    let pipeline = VoicePipeline(dependencies: .init(audioInput: FakeAudioInput(chunks: []),
        speechToText: FakeSpeechToText(script: []), textToSpeech: GrowingReplyFixture(), audioOutput: output))
    let started = await pipeline.startReply("示例一。")
    var reply = try #require(started)
    reply.extend("示例一。示例二。")
    reply.extend("示例一。示例二。")
    await reply.finish()
    #expect(output.playedChunks().count == 2)
}
