import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import VersaillesCore

/// V3 bidirectional recognition, uncompressed JSON and raw little-endian PCM.
enum DoubaoWire {
    static func frame(_ payload: Data, setup: Bool = false, last: Bool = false) throws -> Data {
        guard let count = UInt32(exactly: payload.count) else { throw VersaillesError.invalidInput("Audio frame too large") }
        var data = Data([0x11, setup ? 0x10 : (last ? 0x22 : 0x20), setup ? 0x10 : 0, 0])
        withUnsafeBytes(of: count.bigEndian) { data.append(contentsOf: $0) }
        data.append(payload)
        return data
    }

    static func setup(id: UUID) throws -> Data {
        let payload: [String: Any] = [
            "user": ["uid": id.uuidString],
            "audio": ["format": "pcm", "codec": "raw", "rate": 16000, "bits": 16, "channel": 1],
            "request": ["model_name": "bigmodel", "enable_itn": true, "enable_punc": true, "result_type": "full"]
        ]
        return try frame(JSONSerialization.data(withJSONObject: payload), setup: true)
    }

    static func decode(_ data: Data) throws -> (text: String, final: Bool) {
        let invalid = VersaillesError.decoding("Invalid Doubao recognition response")
        guard data.count >= 8, data.count <= 2_097_152 else { throw invalid }
        let bytes = [UInt8](data)
        guard bytes[0] == 0x11 else { throw invalid }
        if bytes[1] >> 4 == 15 { throw VersaillesError.providerUnavailable("Doubao ASR rejected request") }
        guard bytes[1] & 0xfc == 0x90, bytes[2] == 0x10 else { throw invalid }
        let offset = bytes[1] & 1 == 1 ? 8 : 4
        guard bytes.count >= offset + 4 else { throw invalid }
        let size = bytes[offset..<(offset + 4)].reduce(0) { ($0 << 8) | Int($1) }
        guard bytes.count == offset + 4 + size,
              let body = try? JSONSerialization.jsonObject(with: Data(bytes.suffix(size))) as? [String: Any]
        else { throw invalid }
        let final = bytes[1] & 2 != 0
        let result = body["result"] as? [String: Any]
        guard let text = result?["text"] as? String else {
            if !final && result == nil { return ("", false) }
            throw invalid
        }
        return (text, final)
    }
}

protocol DoubaoSocket: Sendable {
    func sendFrame(_ data: Data) async throws
    func nextFrame() async throws -> Data
    func close()
}

extension URLSessionWebSocketTask: DoubaoSocket {
    func sendFrame(_ data: Data) async throws { try await send(.data(data)) }
    func nextFrame() async throws -> Data {
        guard case let .data(data) = try await receive() else { throw VersaillesError.decoding("Expected binary audio response") }
        return data
    }
    func close() { cancel(with: .goingAway, reason: nil) }
}

public struct DoubaoASR: SpeechToTextProvider {
    public let id: ProviderID
    public let kind = ProviderKind.speechToText
    public let displayName: String
    public let capabilities: Set<Capability> = [.audioInput, .speechToText, .streamingSpeechToText]
    public static let resources = ["volc.seedasr.sauc.duration", "volc.bigasr.sauc.duration",
                                   "volc.seedasr.sauc.concurrent", "volc.bigasr.sauc.concurrent"]
    private let resource: String
    private let key: Secret

    public init(id: ProviderID, displayName: String, resource: String, key: Secret) {
        self.id = id
        self.displayName = displayName
        self.resource = resource
        self.key = key
    }

    public func supportedLocales() async -> [String] { ["zh-CN", "en-US"] }

    func request(id: UUID) throws -> URLRequest {
        guard Self.resources.contains(resource),
              let url = URL(string: "wss://openspeech.bytedance.com/api/v3/sauc/bigmodel_async")
        else { throw VersaillesError.invalidInput("Invalid Doubao ASR resource") }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue(key.reveal(), forHTTPHeaderField: "X-Api-Key")
        request.setValue(resource, forHTTPHeaderField: "X-Api-Resource-Id")
        request.setValue(id.uuidString, forHTTPHeaderField: "X-Api-Request-Id")
        request.setValue(UUID().uuidString, forHTTPHeaderField: "X-Api-Connect-Id")
        request.setValue("-1", forHTTPHeaderField: "X-Api-Sequence")
        return request
    }

    public func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
        guard format == AudioFormat(sampleRate: 16000, channelCount: 1, encoding: .pcmInt16) else {
            throw VersaillesError.unsupported("Doubao ASR requires 16 kHz mono PCM16")
        }
        return DoubaoSession(provider: id.rawValue, locale: locale, format: format) { id in
            let socket = URLSession.shared.webSocketTask(with: try request(id: id))
            socket.maximumMessageSize = 2_097_152
            socket.resume()
            return socket
        }
    }
}

actor DoubaoSession: SpeechToTextSession {
    nonisolated let transcripts: AsyncThrowingStream<Transcript, Error>
    private let continuation: AsyncThrowingStream<Transcript, Error>.Continuation
    private let open: @Sendable (UUID) throws -> any DoubaoSocket
    private let provider: String
    private let locale: String
    private let format: AudioFormat
    private var socket: (any DoubaoSocket)?
    private var receiver: Task<Void, Never>?
    private var utterance = UUID()
    private var started = Date()
    private var pending = Data()
    private var closed = false
    private var finishing = false
    private var sending = false

    init(provider: String, locale: String, format: AudioFormat,
         open: @escaping @Sendable (UUID) throws -> any DoubaoSocket) {
        self.provider = provider
        self.locale = locale
        self.format = format
        self.open = open
        (transcripts, continuation) = AsyncThrowingStream.makeStream()
    }

    deinit {
        receiver?.cancel()
        socket?.close()
        continuation.finish()
    }

    func append(_ chunk: AudioChunk) async throws {
        guard !closed, !finishing, !sending else { throw VersaillesError.cancelled }
        guard chunk.format == format, chunk.data.count.isMultiple(of: 2) else {
            throw VersaillesError.invalidInput("Unexpected audio format")
        }
        guard !chunk.data.isEmpty else { return }
        sending = true
        defer { sending = false }
        do {
            if socket == nil {
                started = Date()
                let id = UUID()
                utterance = id
                let connection = try open(id)
                socket = connection
                try await connection.sendFrame(DoubaoWire.setup(id: id))
                guard !closed else { throw CancellationError() }
                receiver = Task { [weak self] in
                    do {
                        while !Task.isCancelled {
                            let result = try DoubaoWire.decode(await connection.nextFrame())
                            await self?.publish(result, id: id)
                            if result.final { return }
                        }
                    } catch {
                        await self?.failed(id: id)
                    }
                }
            }
            pending.append(chunk.data)
            // Keep one sample for the last packet even at exact chunk boundaries.
            while pending.count > 6400, let socket {
                let frame = try DoubaoWire.frame(pending.prefix(6400))
                pending.removeFirst(6400)
                try await socket.sendFrame(frame)
            }
        } catch {
            failed(id: utterance)
            throw VersaillesError.network("Doubao ASR stream unavailable")
        }
    }

    func finishInput() async throws {
        guard !closed, !finishing, !sending, let socket else { return }
        finishing = true
        do {
            let frame = try DoubaoWire.frame(pending, last: true)
            pending.removeAll()
            try await socket.sendFrame(frame)
        } catch {
            failed(id: utterance)
            throw VersaillesError.network("Doubao ASR stream unavailable")
        }
    }

    private func publish(_ result: (text: String, final: Bool), id: UUID) {
        guard !closed, id == utterance, socket != nil else { return }
        if result.final {
            guard finishing else { failed(id: id); return }
            socket?.close()
            socket = nil
            finishing = false
            receiver = nil
        }
        guard result.final || !result.text.isEmpty else { return }
        continuation.yield(Transcript(id: id, text: result.text, isFinal: result.final, locale: locale,
                                      startedAt: started, updatedAt: Date(), providerID: provider))
    }

    private func failed(id: UUID) {
        guard id == utterance, !closed else { return }
        end(VersaillesError.network("Doubao ASR stream unavailable"))
    }

    func cancel() { end(nil) }

    private func end(_ error: Error?) {
        closed = true
        receiver?.cancel()
        receiver = nil
        socket?.close()
        socket = nil
        pending.removeAll()
        continuation.finish(throwing: error)
    }
}
