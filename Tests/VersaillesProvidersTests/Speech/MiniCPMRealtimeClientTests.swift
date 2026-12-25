import Foundation
import Testing
import VersaillesCore
@testable import VersaillesProviders

final class FakeMiniCPMSocket: MiniCPMRealtimeSocket, @unchecked Sendable {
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

    func sent() -> [String] {
        lock.withLock { outbound }
    }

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
        for waiter in pending {
            waiter.resume(throwing: VersaillesError.cancelled)
        }
    }
}

@Suite struct MiniCPMRealtimeClientTests {
    @Test func connectSendsFCDuplexInitAndIgnoresQueueDone() async throws {
        let socket = FakeMiniCPMSocket()
        socket.enqueue(#"{"type":"session.queue_done"}"#)
        socket.enqueue(#"{"type":"session.created","session_id":"sess_fixture"}"#)
        let client = MiniCPMRealtimeClient(
            configuration: MiniCPMRealtimeConfiguration(
                mode: .audio,
                apiKey: Secret("fixture-key"),
                systemPrompt: "Fixture assistant.",
                tools: [],
                generateAudio: true
            ),
            open: { _ in socket }
        )
        _ = try await client.connect()
        #expect(await client.sessionID == "sess_fixture")
        let sent = socket.sent()
        #expect(sent.count == 1)
        let object = try #require(JSONSerialization.jsonObject(with: Data(sent[0].utf8)) as? [String: Any])
        #expect(object["type"] as? String == "session.init")
        let payload = try #require(object["payload"] as? [String: Any])
        #expect(payload["fc_duplex"] as? Bool == true)
        await client.close()
    }

    @Test func toolCallResultIsSentAsInputToolResult() async throws {
        let socket = FakeMiniCPMSocket()
        socket.enqueue(#"{"type":"session.created","session_id":"sess_tool"}"#)
        let client = MiniCPMRealtimeClient(
            configuration: MiniCPMRealtimeConfiguration(
                mode: .audio,
                apiKey: Secret("fixture-key"),
                systemPrompt: "Fixture assistant."
            ),
            open: { _ in socket }
        )
        let events = try await client.connect()
        socket.enqueue(#"{"type":"response.tool_call.done","tool_call_id":"tc_9","call":{"name":"perform_desktop_request","arguments":"{\"request\":\"open Calculator\"}"}}"#)

        var sawTool = false
        for try await event in events {
            if case let .toolCallDone(call) = event {
                #expect(call.id == "tc_9")
                try await client.sendToolResult(id: call.id, content: #"{"status":"ok"}"#)
                sawTool = true
                break
            }
        }
        #expect(sawTool)
        let sent = socket.sent()
        #expect(sent.contains { $0.contains("input.tool_result") && $0.contains("tc_9") })
        await client.close()
    }

    @Test func probeReportsCreatedSessionWithoutLeakingTheKey() async throws {
        let socket = FakeMiniCPMSocket()
        socket.enqueue(#"{"type":"session.created","session_id":"sess_probe"}"#)
        let diagnostic = await MiniCPMRealtimeProbe.test(
            configuration: MiniCPMRealtimeConfiguration(
                mode: .omni,
                apiKey: Secret("super-secret-fixture"),
                systemPrompt: "Fixture."
            ),
            open: { _ in socket }
        )
        #expect(diagnostic.ok)
        #expect(diagnostic.sessionID == "sess_probe")
        #expect(!diagnostic.message.contains("super-secret-fixture"))
        #expect(!socket.sent().joined().contains("super-secret-fixture"))
    }
}
