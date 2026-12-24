import Foundation
import Testing
import VersaillesCore
@testable import VersaillesProviders

private final class DoubaoFixture: DoubaoSocket, Sendable {
    let incoming = AsyncStream<Data>.makeStream()
    let outgoing = AsyncStream<Data>.makeStream()

    func sendFrame(_ data: Data) async throws { outgoing.continuation.yield(data) }
    func nextFrame() async throws -> Data {
        var iterator = incoming.stream.makeAsyncIterator()
        guard let data = await iterator.next() else { throw CancellationError() }
        return data
    }
    func close() {
        incoming.continuation.finish()
        outgoing.continuation.finish()
    }
}

struct DoubaoASRTests {
    private func reply(_ text: String, final: Bool) throws -> Data {
        let json = try JSONSerialization.data(withJSONObject: ["result": ["text": text]])
        var frame = try DoubaoWire.frame(json, setup: true)
        frame[1] = final ? 0x93 : 0x91
        frame.insert(contentsOf: final ? [255, 255, 255, 255] : [0, 0, 0, 1], at: 4)
        return frame
    }

    @Test func rejectsMalformedMessages() throws {
        let valid = try reply("测试", final: true)
        for n in 0..<valid.count {
            #expect(throws: VersaillesError.self) { _ = try DoubaoWire.decode(valid.prefix(n)) }
        }
        var compressed = valid
        compressed[2] = 0x11
        #expect(throws: VersaillesError.self) { _ = try DoubaoWire.decode(compressed) }
    }

    @Test func partialFinalAndCancel() async throws {
        let socket = DoubaoFixture()
        let format = AudioFormat(sampleRate: 16000, channelCount: 1, encoding: .pcmInt16)
        let session = DoubaoSession(provider: "fixture", locale: "zh-CN", format: format) { _ in socket }
        var sent = socket.outgoing.stream.makeAsyncIterator()
        var updates = session.transcripts.makeAsyncIterator()
        try await session.append(AudioChunk(format: format, data: Data(repeating: 0, count: 6450), hostTimeNanos: 0))
        let setup = await sent.next()
        #expect(setup?[1] == 0x10)
        let audio = await sent.next()
        #expect(audio?.count == 6408)
        socket.incoming.continuation.yield(try reply("打开", final: false))
        let partial = try await updates.next()
        #expect(partial?.isFinal == false)
        try await session.finishInput()
        let last = await sent.next()
        #expect(last?[1] == 0x22)
        #expect(last?.count == 58)
        socket.incoming.continuation.yield(try reply("打开计算器", final: true))
        let final = try await updates.next()
        #expect(final?.id == partial?.id)
        #expect(final?.isFinal == true)
        #expect(final?.text == "打开计算器")
        await session.cancel()
        let ended = try await updates.next()
        #expect(ended == nil)
    }
}
