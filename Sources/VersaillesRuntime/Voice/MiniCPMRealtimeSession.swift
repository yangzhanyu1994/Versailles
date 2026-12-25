import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders

/// Events published by a foreground MiniCPM-o 5.5 session. Never carries secrets or raw media.
public enum MiniCPMRealtimeSessionEvent: Hashable, Sendable {
    case connected(sessionID: String)
    case listening
    case speaking
    case interrupted
    case toolFinished
    case failed(String)
    case closed
}

/// Foreground full-duplex session: microphone (and screen in omni) go to MiniCPM-o 5.5,
/// spoken PCM is played locally, barge-in stops playback at once, and tool calls run
/// through ``MiniCPMToolExecuting``. Local TTS is never started here.
public actor MiniCPMRealtimeSession {
    public struct Dependencies: Sendable {
        public var audioInput: any AudioInput
        public var audioOutput: any AudioOutput
        public var screen: (any ScreenSource)?
        public var tools: any MiniCPMToolExecuting
        public var overlay: (any Overlay)?

        public init(
            audioInput: any AudioInput,
            audioOutput: any AudioOutput,
            screen: (any ScreenSource)? = nil,
            tools: any MiniCPMToolExecuting,
            overlay: (any Overlay)? = nil
        ) {
            self.audioInput = audioInput
            self.audioOutput = audioOutput
            self.screen = screen
            self.tools = tools
            self.overlay = overlay
        }
    }

    private let settings: MiniCPMRealtimeSettings
    private let apiKey: Secret
    private let dependencies: Dependencies
    private let locale: String
    private let open: (@Sendable (MiniCPMRealtimeConfiguration) throws -> any MiniCPMRealtimeSocket)?
    /// When false, a unit is sent as soon as 16 000 samples are buffered. Tests use this
    /// so they never wait on the real clock.
    private let paceUnits: Bool
    private let bargeInThreshold: Float

    private var client: MiniCPMRealtimeClient?
    private var captureTask: Task<Void, Never>?
    private var eventTask: Task<Void, Never>?
    private var playbackTask: Task<Void, Never>?
    private var playbackContinuation: AsyncThrowingStream<AudioChunk, Error>.Continuation?
    private var running = false
    private var playing = false
    private var playbackGeneration: UInt64 = 0
    private var unitIndex = 0
    private var pendingSamples: [Float] = []
    private var lastJPEG: Data?
    private var handledTools: Set<String> = []
    private var spokenText = ""
    /// After barge-in, late PCM from the interrupted spoken turn is dropped until that turn ends
    /// or a new thought begins. The FC duplex protocol has no documented response.cancel.
    private var dropInterruptedSpeech = false
    /// Consecutive microphone chunks above the barge-in threshold, and their sample count.
    private var bargeInChunks = 0
    private var bargeInSamples = 0
    /// About 250 ms at 16 kHz, and never a single transient.
    private let bargeInMinimumChunks = 3
    private let bargeInMinimumSamples = 4_000

    private let eventsContinuation: AsyncStream<MiniCPMRealtimeSessionEvent>.Continuation
    public let events: AsyncStream<MiniCPMRealtimeSessionEvent>

    public init(
        settings: MiniCPMRealtimeSettings,
        apiKey: Secret,
        dependencies: Dependencies,
        locale: String = "zh-CN",
        paceUnits: Bool = true,
        bargeInThreshold: Float = 0.08,
        open: (@Sendable (MiniCPMRealtimeConfiguration) throws -> any MiniCPMRealtimeSocket)? = nil
    ) {
        self.settings = settings
        self.apiKey = apiKey
        self.dependencies = dependencies
        self.locale = locale
        self.paceUnits = paceUnits
        self.bargeInThreshold = bargeInThreshold
        self.open = open
        let (events, continuation) = AsyncStream<MiniCPMRealtimeSessionEvent>.makeStream(
            bufferingPolicy: .bufferingNewest(32)
        )
        self.events = events
        self.eventsContinuation = continuation
    }

    deinit {
        eventsContinuation.finish()
    }

    public func start() async throws {
        guard !running else { return }
        _ = try settings.validatedEndpoint()
        if settings.mode == .omni, dependencies.screen == nil {
            throw VersaillesError.invalidInput("Omni mode needs a screen source")
        }
        let prompt = Self.systemPrompt(locale: locale, mode: settings.mode)
        let configuration = MiniCPMRealtimeConfiguration(
            endpoint: settings.endpoint,
            mode: settings.mode,
            apiKey: apiKey,
            systemPrompt: prompt,
            tools: MiniCPMDesktopTools.declarations,
            generateAudio: settings.generateAudio,
            maxSliceNums: settings.maxSliceNums
        )
        let client = MiniCPMRealtimeClient(configuration: configuration, open: open)
        self.client = client
        let stream = try await client.connect()
        running = true
        eventsContinuation.yield(.connected(sessionID: await client.sessionID ?? ""))
        await dependencies.overlay?.show(state: .listening, detail: nil)
        eventsContinuation.yield(.listening)

        eventTask = Task { [weak self] in
            do {
                for try await event in stream {
                    await self?.handle(event)
                }
            } catch {
                await self?.fail("connection failed")
            }
        }
        captureTask = Task { [weak self] in
            await self?.captureLoop()
        }
    }

    public func stop() async {
        guard running || client != nil else { return }
        running = false
        captureTask?.cancel()
        captureTask = nil
        eventTask?.cancel()
        eventTask = nil
        await interruptPlayback()
        await dependencies.audioInput.stop()
        await client?.close()
        client = nil
        await dependencies.overlay?.hide()
        eventsContinuation.yield(.closed)
    }

    /// Stops local playback immediately so the assistant never talks over the person.
    public func interruptPlayback() async {
        playbackGeneration &+= 1
        playing = false
        playbackContinuation?.finish()
        playbackContinuation = nil
        playbackTask?.cancel()
        playbackTask = nil
        await dependencies.audioOutput.stop()
    }

    public var isPlaying: Bool { playing }

    public var localTTSAllowed: Bool {
        MiniCPMSpeechPolicy.localTTSAllowed(generateAudio: settings.generateAudio)
    }

    private func captureLoop() async {
        let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
        let config = AudioInputConfiguration(format: format, voiceProcessing: true)
        do {
            let stream = try await dependencies.audioInput.start(config)
            var lastSend = ContinuousClock.now
            for try await chunk in stream {
                if Task.isCancelled || !running { break }
                let samples = MiniCPMPCM.samples16k(from: chunk)
                if playing, MiniCPMPCM.rms(samples) >= bargeInThreshold {
                    bargeInChunks += 1
                    bargeInSamples += samples.count
                    if bargeInChunks >= bargeInMinimumChunks, bargeInSamples >= bargeInMinimumSamples {
                        bargeInChunks = 0
                        bargeInSamples = 0
                        await interruptPlayback()
                        dropInterruptedSpeech = true
                        spokenText = ""
                        eventsContinuation.yield(.interrupted)
                        await dependencies.overlay?.show(state: .listening, detail: nil)
                    }
                } else if playing {
                    bargeInChunks = 0
                    bargeInSamples = 0
                }
                pendingSamples.append(contentsOf: samples)
                while pendingSamples.count >= MiniCPMPCM.samplesPerUnit {
                    if paceUnits {
                        let elapsed = ContinuousClock.now - lastSend
                        if elapsed < .seconds(1), unitIndex > 0 {
                            break
                        }
                    }
                    let unit = Array(pendingSamples.prefix(MiniCPMPCM.samplesPerUnit))
                    pendingSamples.removeFirst(MiniCPMPCM.samplesPerUnit)
                    try await sendUnit(unit)
                    lastSend = ContinuousClock.now
                }
            }
            // Protocol: keep sending silence units while the session is open.
            while running && !Task.isCancelled {
                if paceUnits {
                    try await Task.sleep(for: .seconds(1))
                } else if pendingSamples.isEmpty && unitIndex > 0 {
                    break
                }
                if pendingSamples.count < MiniCPMPCM.samplesPerUnit {
                    pendingSamples.append(contentsOf: MiniCPMPCM.silenceUnit())
                    pendingSamples = Array(pendingSamples.prefix(MiniCPMPCM.samplesPerUnit))
                }
                let unit = Array(pendingSamples.prefix(MiniCPMPCM.samplesPerUnit))
                pendingSamples.removeFirst(min(pendingSamples.count, MiniCPMPCM.samplesPerUnit))
                try await sendUnit(unit)
            }
        } catch {
            if running { await fail("microphone failed") }
        }
    }

    private func sendUnit(_ samples: [Float]) async throws {
        guard let client else { return }
        var frame: Data?
        if settings.mode == .omni {
            frame = try await nextJPEG()
        }
        let padded: [Float]
        if samples.count == MiniCPMPCM.samplesPerUnit {
            padded = samples
        } else {
            padded = samples + Array(repeating: 0, count: MiniCPMPCM.samplesPerUnit - samples.count)
        }
        try await client.append(
            inputID: MiniCPMRealtimeProtocol.unitID(unitIndex),
            audio: padded,
            jpegFrame: frame
        )
        unitIndex += 1
    }

    private func nextJPEG() async throws -> Data {
        guard let screen = dependencies.screen else {
            throw VersaillesError.invalidInput("Omni mode needs a screen source")
        }
        let configuration = CaptureConfiguration(
            display: nil,
            maxDimension: 640,
            format: .jpeg(quality: 0.72),
            idleFPS: 1,
            activeFPS: 1,
            changeThreshold: 0,
            excludeOwnWindows: true,
            showsCursor: true
        )
        do {
            let captured = try await screen.capture(configuration)
            if captured.image.mimeType == "image/jpeg", !captured.image.data.isEmpty {
                lastJPEG = captured.image.data
            }
        } catch {
            if lastJPEG == nil { throw error }
        }
        guard let lastJPEG else {
            throw VersaillesError.invalidInput("No screen frame for omni mode")
        }
        return lastJPEG
    }

    private func handle(_ event: MiniCPMRealtimeEvent) async {
        switch event {
        case .queueDone, .created, .unknown, .unitStarted, .unitCommitted,
             .thinkDelta, .thinkEnd, .toolCallBegin, .toolCallDelta,
             .nonSpokenEnd:
            break
        case .thinkBegin:
            dropInterruptedSpeech = false
        case .spokenDelta(let text, let audio, let sampleRate):
            guard !dropInterruptedSpeech else { break }
            if !text.isEmpty {
                spokenText += text
                await dependencies.overlay?.show(state: .thinking, detail: spokenText)
            }
            if settings.generateAudio, let audio, !audio.isEmpty {
                await play(audio: audio, sampleRate: sampleRate)
            }
        case .spokenEnd(let reason, let fullText):
            if dropInterruptedSpeech {
                dropInterruptedSpeech = false
                spokenText = ""
                if reason == "listen" {
                    await dependencies.overlay?.show(state: .listening, detail: nil)
                }
                break
            }
            if let fullText, !fullText.isEmpty { spokenText = fullText }
            if reason == "listen" {
                spokenText = ""
                await dependencies.overlay?.show(state: .listening, detail: nil)
            }
        case .toolCallDone(let call):
            await handleTool(call)
        case .error(_, let message):
            await fail(message.isEmpty ? "session error" : "session error")
        case .closed:
            await stop()
        }
    }

    private func handleTool(_ call: MiniCPMToolCall) async {
        guard !call.id.isEmpty, !handledTools.contains(call.id) else { return }
        handledTools.insert(call.id)
        await dependencies.overlay?.show(state: .acting, detail: nil)
        let result = await dependencies.tools.execute(call)
        do {
            try await client?.sendToolResult(id: call.id, content: result)
            eventsContinuation.yield(.toolFinished)
        } catch {
            await fail("tool result failed")
        }
        await dependencies.overlay?.show(state: .listening, detail: nil)
    }

    private func play(audio: Data, sampleRate: Double) async {
        let rate = sampleRate >= 8_000 ? sampleRate : Double(MiniCPMPCM.outputSampleRate)
        let chunk = AudioChunk(
            format: AudioFormat(sampleRate: rate, channelCount: 1, encoding: .pcmFloat32),
            data: audio,
            hostTimeNanos: 0
        )
        if playbackContinuation == nil {
            let (stream, continuation) = AsyncThrowingStream<AudioChunk, Error>.makeStream()
            playbackContinuation = continuation
            playing = true
            playbackGeneration &+= 1
            let generation = playbackGeneration
            eventsContinuation.yield(.speaking)
            await dependencies.overlay?.show(state: .thinking, detail: spokenText.isEmpty ? nil : spokenText)
            playbackTask = Task { [weak self] in
                do {
                    try await self?.dependencies.audioOutput.play(stream)
                } catch {}
                await self?.playbackEnded(generation: generation)
            }
        }
        playbackContinuation?.yield(chunk)
    }

    private func playbackEnded(generation: UInt64) {
        guard playbackGeneration == generation else { return }
        playing = false
        playbackContinuation = nil
        playbackTask = nil
    }

    private func fail(_ message: String) async {
        eventsContinuation.yield(.failed(message))
        await stop()
    }

    static func systemPrompt(locale: String, mode: MiniCPMRealtimeMode) -> String {
        let chinese = locale.lowercased().hasPrefix("zh")
        if chinese {
            if mode == .omni {
                return "你是 Versailles 的语音助手。你可以听、看屏幕并说话。需要操作这台 Mac 时，调用 perform_desktop_request，把用户的请求原文交给本地执行引擎。不要声称已经完成尚未返回结果的操作。不要朗读工具参数。"
            }
            return "你是 Versailles 的语音助手。你可以听和说话。需要操作这台 Mac 时，调用 perform_desktop_request，把用户的请求原文交给本地执行引擎。不要声称已经完成尚未返回结果的操作。不要朗读工具参数。"
        }
        if locale.lowercased().hasPrefix("pt") {
            return "Você é o assistente de voz do Versailles. Quando precisar agir neste Mac, chame perform_desktop_request com o pedido da pessoa. Não diga que uma ação terminou antes do resultado. Não leia parâmetros de ferramenta."
        }
        return "You are the Versailles voice assistant. When you need to act on this Mac, call perform_desktop_request with the person's request. Do not claim an action finished before its result returns. Do not read tool parameters aloud."
    }
}
