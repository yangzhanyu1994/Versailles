import Foundation
import Testing
import VersaillesCore
@testable import VersaillesProviders

@Suite struct MiniCPMRealtimeProtocolTests {
    @Test func officialURLUsesModelAndMode() throws {
        let omni = try MiniCPMRealtimeProtocol.websocketURL(
            endpoint: MiniCPMRealtimeProtocol.officialEndpoint, mode: .omni)
        #expect(omni.absoluteString.contains("wss://api.modelbest.cn/v1/realtime"))
        #expect(omni.absoluteString.contains("model=MiniCPM-o-5.5"))
        #expect(omni.absoluteString.contains("mode=omni"))

        let audio = try MiniCPMRealtimeProtocol.websocketURL(
            endpoint: MiniCPMRealtimeProtocol.officialEndpoint, mode: .audio)
        #expect(audio.absoluteString.contains("mode=audio"))
    }

    @Test func customLoopbackEndpointIsAccepted() throws {
        let url = try MiniCPMRealtimeProtocol.websocketURL(
            endpoint: "ws://127.0.0.1:8080/v1/realtime", mode: .audio)
        #expect(url.host == "127.0.0.1")
        #expect(url.absoluteString.contains("mode=audio"))
    }

    @Test func remotePlainWSIsRejected() {
        #expect(throws: VersaillesError.self) {
            _ = try MiniCPMRealtimeProtocol.websocketURL(
                endpoint: "ws://example.com/v1/realtime", mode: .omni)
        }
    }

    @Test func handshakeUsesBearerHeader() throws {
        let url = try MiniCPMRealtimeProtocol.websocketURL(
            endpoint: MiniCPMRealtimeProtocol.officialEndpoint, mode: .omni)
        let request = MiniCPMRealtimeProtocol.handshakeRequest(url: url, apiKey: Secret("fixture-key"))
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-key")
    }

    @Test func sessionInitFCDuplexOmniIncludesToolsAndSlices() throws {
        let json = try MiniCPMRealtimeProtocol.sessionInit(
            systemPrompt: "You are a fixture assistant.",
            tools: MiniCPMFixture.tools,
            generateAudio: true,
            maxSliceNums: 2,
            mode: .omni
        )
        let object = try jsonObject(json)
        #expect(object["type"] as? String == "session.init")
        let payload = try #require(object["payload"] as? [String: Any])
        #expect(payload["fc_duplex"] as? Bool == true)
        #expect(payload["generate_audio"] as? Bool == true)
        #expect(payload["max_slice_nums"] as? Int == 2)
        let system = try #require(payload["system"] as? [String: Any])
        let segments = try #require(system["segments"] as? [[String: Any]])
        #expect(segments.first?["kind"] as? String == "text")
        #expect(segments.first?["text"] as? String == "You are a fixture assistant.")
        let tools = try #require(system["tools"] as? [[String: Any]])
        #expect((tools.first?["function"] as? [String: Any])?["name"] as? String == "get_weather")
        #expect(payload["system_prompt"] == nil)
    }

    @Test func sessionInitAudioOmitsSliceAndFramesStayOffAppend() throws {
        let json = try MiniCPMRealtimeProtocol.sessionInit(
            systemPrompt: "Fixture.",
            tools: [],
            generateAudio: false,
            maxSliceNums: 4,
            mode: .audio
        )
        let payload = try #require(try jsonObject(json)["payload"] as? [String: Any])
        #expect(payload["fc_duplex"] as? Bool == true)
        #expect(payload["generate_audio"] as? Bool == false)
        #expect(payload["max_slice_nums"] == nil)

        let append = try MiniCPMRealtimeProtocol.inputAppend(
            inputID: "unit_000000",
            audioBase64: "AAAA",
            videoFrames: nil,
            mode: .audio
        )
        let input = try #require(try jsonObject(append)["input"] as? [String: Any])
        #expect(input["audio_base64"] as? String == "AAAA")
        #expect(input["audio"] == nil)
        #expect(input["video_frames"] == nil)
    }

    @Test func omniAppendRequiresExactlyOneFrame() throws {
        let append = try MiniCPMRealtimeProtocol.inputAppend(
            inputID: "unit_000001",
            audioBase64: "AAAA",
            videoFrames: ["ZmFrZQ=="],
            mode: .omni
        )
        let input = try #require(try jsonObject(append)["input"] as? [String: Any])
        #expect((input["video_frames"] as? [String]) == ["ZmFrZQ=="])

        #expect(throws: VersaillesError.self) {
            _ = try MiniCPMRealtimeProtocol.inputAppend(
                inputID: "unit_000002", audioBase64: "AAAA", videoFrames: [], mode: .omni)
        }
        #expect(throws: VersaillesError.self) {
            _ = try MiniCPMRealtimeProtocol.inputAppend(
                inputID: "unit_000003", audioBase64: "AAAA", videoFrames: ["a", "b"], mode: .omni)
        }
    }

    @Test func toolResultAndStandaloneEventEncoding() throws {
        let result = try jsonObject(try MiniCPMRealtimeProtocol.toolResult(id: "tc_000002", content: "ok"))
        #expect(result["type"] as? String == "input.tool_result")
        #expect(result["tool_call_id"] as? String == "tc_000002")
        #expect(result["content"] as? String == "ok")

        let event = try jsonObject(try MiniCPMRealtimeProtocol.standaloneEvent(id: "progress_1", content: "working"))
        #expect(event["type"] as? String == "input.standalone_event")
        #expect(event["event_id"] as? String == "progress_1")
    }

    @Test func decodeCreatedSpokenToolAndQueueDone() throws {
        #expect(try MiniCPMRealtimeProtocol.decodeEvent(#"{"type":"session.queue_done"}"#) == .queueDone)
        #expect(try MiniCPMRealtimeProtocol.decodeEvent(#"{"type":"session.created","session_id":"sess_1"}"#)
            == .created(sessionID: "sess_1"))

        let samples: [Float] = [0, 0.5, -0.25]
        let audio = MiniCPMPCM.encodeBase64(samples)
        let spoken = """
        {"type":"response.spoken.delta","steps":[{"kind":"text","text":"Hello"}],"audio":"\(audio)","sample_rate":24000}
        """
        guard case let .spokenDelta(text, data, rate) = try MiniCPMRealtimeProtocol.decodeEvent(spoken) else {
            Issue.record("expected spoken delta")
            return
        }
        #expect(text == "Hello")
        #expect(rate == 24000)
        #expect(MiniCPMPCM.decodeFloat32LE(try #require(data)) == samples)

        let done = """
        {"type":"response.tool_call.done","tool_call_id":"tc_1","call":{"name":"get_weather","arguments":"{\\"city\\":\\"Beijing\\"}"}}
        """
        guard case let .toolCallDone(call) = try MiniCPMRealtimeProtocol.decodeEvent(done) else {
            Issue.record("expected tool call")
            return
        }
        #expect(call.id == "tc_1")
        #expect(call.name == "get_weather")
        #expect(call.argumentsJSON.contains("Beijing"))
    }

    @Test func pcmRoundTripAndSixteenKilohertzConversion() {
        let original: [Float] = [0, 0.25, -0.5, 1]
        #expect(MiniCPMPCM.decodeFloat32LE(MiniCPMPCM.encodeFloat32LE(original)) == original)

        var int16 = Data()
        for sample: Int16 in [0, 16384, -16384] {
            var little = sample.littleEndian
            withUnsafeBytes(of: &little) { int16.append(contentsOf: $0) }
        }
        let chunk = AudioChunk(
            format: AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16),
            data: int16,
            hostTimeNanos: 0
        )
        let converted = MiniCPMPCM.samples16k(from: chunk)
        #expect(converted.count == 3)
        #expect(abs(converted[1] - 0.5) < 0.01)
    }
}

private enum MiniCPMFixture {
    static let tools = [
        MiniCPMToolDeclaration(
            name: "get_weather",
            description: "Look up weather",
            parametersJSON: #"{"type":"object","properties":{"city":{"type":"string"}},"required":["city"]}"#
        ),
    ]
}

private func jsonObject(_ text: String) throws -> [String: Any] {
    let data = try #require(text.data(using: .utf8))
    return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
}
