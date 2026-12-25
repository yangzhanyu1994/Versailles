import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

private final class SessionSocket: MiniCPMRealtimeSocket, @unchecked Sendable {
    private let lock = NSLock()
    private var inbound: [String] = []
    private var outbound: [String] = []
    private var waiters: [CheckedContinuation<String, Error>] = []
    private var closed = false

    func enqueue(_ text: String) {
        let waiter: CheckedContinuation<String, Error>? = lock.withLock {
            if let first = waiters.first {
                waiters.removeFirst()
                return first
            }
            inbound.append(text)
            return nil
        }
        waiter?.resume(returning: text)
    }

    func sent() -> [String] { lock.withLock { outbound } }

    func sendText(_ text: String) async throws {
        lock.withLock { outbound.append(text) }
    }

    func receiveText() async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let result: Result<String, Error>? = lock.withLock {
                if closed { return .failure(VersaillesError.cancelled) }
                if !inbound.isEmpty { return .success(inbound.removeFirst()) }
                waiters.append(continuation)
                return nil
            }
            switch result {
            case .success(let text): continuation.resume(returning: text)
            case .failure(let error): continuation.resume(throwing: error)
            case nil: break
            }
        }
    }

    func shutdown() {
        let pending = lock.withLock { () -> [CheckedContinuation<String, Error>] in
            closed = true
            let pending = waiters
            waiters.removeAll()
            return pending
        }
        for waiter in pending { waiter.resume(throwing: VersaillesError.cancelled) }
    }
}

private actor RecordingTools: MiniCPMToolExecuting {
    private(set) var calls: [MiniCPMToolCall] = []
    func execute(_ call: MiniCPMToolCall) async -> String {
        calls.append(call)
        return #"{"status":"ok","action":"opened"}"#
    }
}

@Suite struct MiniCPMRealtimeSessionTests {
    @Test func omniSessionSendsAudioAndOneJPEGThenReturnsToolResult() async throws {
        let socket = SessionSocket()
        socket.enqueue(#"{"type":"session.created","session_id":"sess_omni"}"#)
        let input = FakeAudioInput(staysOpen: true)
        let output = FakeAudioOutput()
        let screen = FakeScreenSource(frames: [jpegFrame()])
        let tools = RecordingTools()
        var settings = MiniCPMRealtimeSettings()
        settings.enabled = true
        settings.mode = .omni
        let session = MiniCPMRealtimeSession(
            settings: settings,
            apiKey: Secret("fixture-key"),
            dependencies: .init(audioInput: input, audioOutput: output, screen: screen, tools: tools),
            locale: "en-US",
            paceUnits: false,
            open: { _ in socket }
        )
        try await session.start()
        try await waitUntil { !input.recordedConfigurations().isEmpty }
        try await waitUntil {
            input.deliver(pcmChunk(samples: 16_000, amplitude: 0))
            return socket.sent().contains { $0.contains("input.append") }
        }

        let append = try #require(socket.sent().first { $0.contains("input.append") })
        let object = try #require(JSONSerialization.jsonObject(with: Data(append.utf8)) as? [String: Any])
        let payload = try #require(object["input"] as? [String: Any])
        #expect(payload["audio_base64"] is String)
        #expect((payload["video_frames"] as? [String])?.count == 1)

        socket.enqueue(#"{"type":"response.tool_call.done","tool_call_id":"tc_desk","call":{"name":"perform_desktop_request","arguments":"{\"request\":\"open Calculator\"}"}}"#)
        try await waitUntil { socket.sent().contains { $0.contains("input.tool_result") && $0.contains("tc_desk") } }
        let recorded = await tools.calls
        #expect(recorded.count == 1)
        #expect(recorded.first?.name == "perform_desktop_request")
        await session.stop()
    }

    @Test func audioModeDoesNotSendFrames() async throws {
        let socket = SessionSocket()
        socket.enqueue(#"{"type":"session.created","session_id":"sess_audio"}"#)
        let input = FakeAudioInput(staysOpen: true)
        var settings = MiniCPMRealtimeSettings()
        settings.mode = .audio
        let session = MiniCPMRealtimeSession(
            settings: settings,
            apiKey: Secret("fixture-key"),
            dependencies: .init(
                audioInput: input,
                audioOutput: FakeAudioOutput(),
                tools: RecordingTools()
            ),
            paceUnits: false,
            open: { _ in socket }
        )
        try await session.start()
        try await waitUntil { !input.recordedConfigurations().isEmpty }
        try await waitUntil {
            input.deliver(pcmChunk(samples: 16_000, amplitude: 0))
            return socket.sent().contains { $0.contains("input.append") }
        }
        let append = try #require(socket.sent().first { $0.contains("input.append") })
        #expect(!append.contains("video_frames"))
        await session.stop()
    }

    @Test func bargeInStopsPlaybackAndGenerateAudioSkipsLocalTTS() async throws {
        let socket = SessionSocket()
        socket.enqueue(#"{"type":"session.created","session_id":"sess_barge"}"#)
        let input = FakeAudioInput(staysOpen: true)
        let output = FakeAudioOutput()
        var settings = MiniCPMRealtimeSettings()
        settings.mode = .audio
        settings.generateAudio = true
        let session = MiniCPMRealtimeSession(
            settings: settings,
            apiKey: Secret("fixture-key"),
            dependencies: .init(audioInput: input, audioOutput: output, tools: RecordingTools()),
            paceUnits: false,
            bargeInThreshold: 0.05,
            open: { _ in socket }
        )
        try await session.start()
        try await waitUntil { !input.recordedConfigurations().isEmpty }
        #expect(await session.localTTSAllowed == false)

        let spoken = MiniCPMPCM.encodeBase64(Array(repeating: Float(0.1), count: 240))
        socket.enqueue("""
        {"type":"response.spoken.delta","steps":[{"kind":"text","text":"Hi"}],"audio":"\(spoken)","sample_rate":24000}
        """)
        try await waitUntil { output.playCount() >= 1 }

        let appendsBefore = socket.sent().filter { $0.contains("input.append") }.count
        input.deliver(pcmChunk(samples: 1_600, amplitude: 0.4))
        try await waitUntil {
            input.deliver(pcmChunk(samples: 16_000, amplitude: 0))
            return socket.sent().filter { $0.contains("input.append") }.count > appendsBefore
        }
        #expect(output.stopCount() == 0)
        #expect(await session.isPlaying == true)

        try await waitUntil {
            input.deliver(pcmChunk(samples: 1_600, amplitude: 0.4))
            return output.stopCount() >= 1
        }
        #expect(await session.isPlaying == false)
        #expect(output.playCount() == 1)

        socket.enqueue("""
        {"type":"response.spoken.delta","steps":[{"kind":"text","text":" still going"}],"audio":"\(spoken)","sample_rate":24000}
        """)
        var staleSpins = 0
        try await waitUntil {
            staleSpins += 1
            input.deliver(pcmChunk(samples: 16_000, amplitude: 0))
            return staleSpins > 40
        }
        #expect(output.playCount() == 1)
        #expect(await session.isPlaying == false)

        socket.enqueue(#"{"type":"response.think.begin"}"#)
        socket.enqueue("""
        {"type":"response.spoken.delta","steps":[{"kind":"text","text":"Opening Chrome"}],"audio":"\(spoken)","sample_rate":24000}
        """)
        try await waitUntil { output.playCount() >= 2 }
        #expect(await session.isPlaying == true)
        await session.stop()
    }
}

private func pcmChunk(samples: Int, amplitude: Float) -> AudioChunk {
    var data = Data()
    let value = Int16((max(-1, min(1, amplitude)) * 32767).rounded())
    for _ in 0..<samples {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }
    return AudioChunk(
        format: AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16),
        data: data,
        hostTimeNanos: 0
    )
}

private func jpegFrame() -> ScreenFrame {
    // Minimal JPEG SOI/EOI so the payload is non-empty fixture bytes, not a real capture.
    let jpeg = Data([0xFF, 0xD8, 0xFF, 0xD9])
    return ScreenFrame(
        id: 1,
        display: DisplayID(rawValue: 1),
        capturedAt: Date(timeIntervalSince1970: 0),
        frameInPoints: Rect(origin: Point(x: 0, y: 0), size: Size(width: 640, height: 480)),
        scale: 1,
        image: ImagePayload(data: jpeg, mimeType: "image/jpeg", pixelWidth: 640, pixelHeight: 480)
    )
}

private func waitUntil(_ predicate: @escaping () async -> Bool) async throws {
    for _ in 0..<2_000 {
        if await predicate() { return }
        await Task.yield()
    }
    Issue.record("condition not reached")
}
