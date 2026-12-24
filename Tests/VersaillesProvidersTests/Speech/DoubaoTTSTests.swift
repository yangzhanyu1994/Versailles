import Foundation
import Testing
import VersaillesCore
@testable import VersaillesProviders

private final class SynthesisFixture: DoubaoSocket, Sendable {
    let replies = AsyncStream<Data>.makeStream()
    let closed = AsyncStream<Bool>.makeStream()

    static func response(_ event: DoubaoTTSWire.Event, id: String, body: Data) -> Data {
        var data = Data([0x11, event == .audio ? 0xb4 : 0x94, event == .audio ? 0 : 0x10, 0])
        func number(_ value: UInt32) { withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) } }
        number(event.rawValue)
        number(UInt32(id.utf8.count))
        data.append(Data(id.utf8))
        number(UInt32(body.count))
        data.append(body)
        return data
    }

    func sendFrame(_ data: Data) async throws {
        let bytes = [UInt8](data)
        guard bytes.count >= 12 else { throw VersaillesError.decoding("Incomplete frame") }
        let event = bytes[7]
        if event == 2 { return }
        var id = "connection"
        if event != 1 {
            guard bytes[11] == 36, bytes.count >= 52 else { throw VersaillesError.decoding("Missing session") }
            id = String(decoding: bytes[12..<48], as: UTF8.self)
        }
        let reply: DoubaoTTSWire.Event
        switch event {
        case 1: reply = .connected
        case 100: reply = .started
        case 200: reply = .audio
        case 102: reply = .finished
        default: throw VersaillesError.decoding("Unexpected event")
        }
        replies.continuation.yield(Self.response(reply, id: id, body: reply == .audio ? Data([0, 0]) : Data("{}".utf8)))
    }

    func nextFrame() async throws -> Data {
        var iterator = replies.stream.makeAsyncIterator()
        guard let frame = await iterator.next() else { throw CancellationError() }
        return frame
    }

    func close() {
        replies.continuation.finish()
        closed.continuation.yield(true)
        closed.continuation.finish()
    }
}

struct DoubaoTTSTests {
    @Test func audioBeforeEndOfInput() async throws {
        let socket = SynthesisFixture()
        let provider = DoubaoTTS(id: .init(rawValue: "fixture"), displayName: "Fixture", speaker: "example") { socket }
        let input = AsyncThrowingStream<String, Error>.makeStream()
        var audio = provider.synthesize(input.stream).makeAsyncIterator()
        input.continuation.yield("第一句。")
        let first = try await audio.next()
        #expect(first?.format == AudioFormat(sampleRate: 24000, channelCount: 1, encoding: .pcmInt16))
        input.continuation.yield("第二句。")
        input.continuation.finish()
        let second = try await audio.next()
        #expect(second?.data.count == 2)
        let end = try await audio.next()
        #expect(end == nil)
    }

    @Test func cancellationClosesSocket() async throws {
        let socket = SynthesisFixture()
        let provider = DoubaoTTS(id: .init(rawValue: "fixture"), displayName: "Fixture", speaker: "example") { socket }
        let input = AsyncThrowingStream<String, Error>.makeStream()
        let audio = provider.synthesize(input.stream)
        let consumer = Task {
            for try await _ in audio { withUnsafeCurrentTask { $0?.cancel() } }
        }
        input.continuation.yield("取消测试")
        var closed = socket.closed.stream.makeAsyncIterator()
        let stopped = await closed.next()
        #expect(stopped == true)
        input.continuation.finish()
        _ = await consumer.result
    }

    @Test func rejectsWrongSessionAndTruncatedAudio() {
        let frame = SynthesisFixture.response(.audio, id: "session", body: Data([0, 0]))
        #expect(throws: VersaillesError.self) { _ = try DoubaoTTSWire.decode(frame, session: "old") }
        for length in 0..<frame.count {
            #expect(throws: VersaillesError.self) { _ = try DoubaoTTSWire.decode(frame.prefix(length), session: "session") }
        }
    }
}
