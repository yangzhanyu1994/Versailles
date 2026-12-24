import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import VersaillesCore

enum DoubaoTTSWire {
    enum Event: UInt32 {
        case connect = 1, disconnect = 2, connected = 50
        case start = 100, finish = 102, started = 150, finished = 152
        case text = 200, sentenceStart = 350, sentenceEnd = 351, audio = 352
    }

    static func frame(_ event: Event, session: String? = nil, speaker: String = "", text: String? = nil) throws -> Data {
        var data = Data([0x11, 0x14, 0x10, 0])
        func number(_ value: UInt32) {
            withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) }
        }
        func field(_ bytes: Data) throws {
            guard let count = UInt32(exactly: bytes.count) else { throw VersaillesError.invalidInput("TTS frame too large") }
            number(count)
            data.append(bytes)
        }
        number(event.rawValue)
        if let session { try field(Data(session.utf8)) }
        var payload: [String: Any] = [:]
        if event == .start || event == .text {
            var params: [String: Any] = ["speaker": speaker, "audio_params": ["format": "pcm", "sample_rate": 24000]]
            if let text { params["text"] = text }
            payload = ["event": event.rawValue, "namespace": "BidirectionalTTS", "req_params": params]
        }
        try field(JSONSerialization.data(withJSONObject: payload))
        return data
    }

    static func decode(_ data: Data, session: String) throws -> (Event, Data) {
        let invalid = VersaillesError.decoding("Invalid Doubao TTS response")
        guard data.count >= 12, data.count <= 2_097_152 else { throw invalid }
        let bytes = [UInt8](data)
        guard bytes[0] == 0x11, bytes[2] & 15 == 0 else { throw invalid }
        if bytes[1] >> 4 == 15 { throw VersaillesError.providerUnavailable("Doubao TTS rejected request") }
        var offset = 4
        func number() throws -> UInt32 {
            guard offset + 4 <= bytes.count else { throw invalid }
            defer { offset += 4 }
            return bytes[offset..<(offset + 4)].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        }
        func field() throws -> Data {
            let size = Int(try number())
            guard size <= bytes.count - offset else { throw invalid }
            defer { offset += size }
            return Data(bytes[offset..<(offset + size)])
        }
        guard let event = Event(rawValue: try number()),
              bytes[1] == (event == .audio ? 0xb4 : 0x94) else { throw invalid }
        let id = try field()
        if event == .connected && offset == bytes.count { return (event, id) }
        guard event == .connected || id == Data(session.utf8) else { throw invalid }
        let body = try field()
        guard offset == bytes.count else { throw invalid }
        return (event, body)
    }
}

public struct DoubaoTTS: IncrementalSpeechProvider {
    public static let resource = "seed-tts-2.0"
    public static let defaultVoice = "zh_female_vv_uranus_bigtts"
    public let id: ProviderID
    public let displayName: String
    public let kind = ProviderKind.textToSpeech
    public let capabilities: Set<Capability> = [.textToSpeech, .streamingOutput]
    private let speaker: String
    private let open: @Sendable () throws -> any DoubaoSocket

    public init(id: ProviderID, displayName: String, speaker: String, key: Secret) {
        self.init(id: id, displayName: displayName, speaker: speaker) {
            guard let url = URL(string: "wss://openspeech.bytedance.com/api/v3/tts/bidirection") else {
                throw VersaillesError.invalidInput("Invalid Doubao TTS endpoint")
            }
            var request = URLRequest(url: url, timeoutInterval: 30)
            request.setValue(key.reveal(), forHTTPHeaderField: "X-Api-Key")
            request.setValue(Self.resource, forHTTPHeaderField: "X-Api-Resource-Id")
            request.setValue(UUID().uuidString, forHTTPHeaderField: "X-Api-Connect-Id")
            let task = URLSession.shared.webSocketTask(with: request)
            task.maximumMessageSize = 2_097_152
            task.resume()
            return task
        }
    }

    init(id: ProviderID, displayName: String, speaker: String, open: @escaping @Sendable () throws -> any DoubaoSocket) {
        self.id = id
        self.displayName = displayName
        self.speaker = speaker
        self.open = open
    }

    public func synthesize(_ text: String, voice: String?, locale: String) -> AsyncThrowingStream<AudioChunk, Error> {
        let pieces = AsyncThrowingStream<String, Error> { input in
            var piece = ""
            for character in text {
                piece.append(character)
                if piece.count >= 200 || "。！？!?\n".contains(character) {
                    input.yield(piece)
                    piece = ""
                }
            }
            if !piece.isEmpty { input.yield(piece) }
            input.finish()
        }
        return synthesize(pieces, voice: voice)
    }

    public func synthesize(_ pieces: AsyncThrowingStream<String, Error>, voice: String? = nil)
        -> AsyncThrowingStream<AudioChunk, Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingOldest(128)) { output in
            let task = Task {
                do {
                    try Task.checkCancellation()
                    let socket = try open()
                    defer { socket.close() }
                    try await withTaskCancellationHandler {
                        try await run(socket, pieces: pieces, voice: voice ?? speaker, output: output)
                    } onCancel: { socket.close() }
                    output.finish()
                } catch {
                    output.finish(throwing: Task.isCancelled ? VersaillesError.cancelled : .network("Doubao TTS unavailable"))
                }
            }
            output.onTermination = { _ in task.cancel() }
        }
    }

    private func run(_ socket: any DoubaoSocket, pieces: AsyncThrowingStream<String, Error>, voice: String,
                     output: AsyncThrowingStream<AudioChunk, Error>.Continuation) async throws {
        let session = UUID().uuidString
        let invalid = VersaillesError.decoding("Unexpected Doubao TTS event")
        try await socket.sendFrame(DoubaoTTSWire.frame(.connect))
        guard try DoubaoTTSWire.decode(await socket.nextFrame(), session: session).0 == .connected else { throw invalid }
        try await socket.sendFrame(DoubaoTTSWire.frame(.start, session: session, speaker: voice))
        guard try DoubaoTTSWire.decode(await socket.nextFrame(), session: session).0 == .started else { throw invalid }
        try await withThrowingTaskGroup(of: Bool.self) { group in
            group.addTask {
                for try await piece in pieces where !piece.isEmpty {
                    try Task.checkCancellation()
                    try await socket.sendFrame(DoubaoTTSWire.frame(.text, session: session, speaker: voice, text: piece))
                }
                try Task.checkCancellation()
                try await socket.sendFrame(DoubaoTTSWire.frame(.finish, session: session))
                return false
            }
            group.addTask {
                let format = AudioFormat(sampleRate: 24000, channelCount: 1, encoding: .pcmInt16)
                var received = false
                while true {
                    try Task.checkCancellation()
                    let (event, payload) = try DoubaoTTSWire.decode(await socket.nextFrame(), session: session)
                    switch event {
                    case .audio:
                        guard !payload.isEmpty, payload.count.isMultiple(of: 2) else { throw invalid }
                        let chunk = AudioChunk(format: format, data: payload, hostTimeNanos: 0)
                        guard case .enqueued = output.yield(chunk) else { throw invalid }
                        received = true
                    case .sentenceStart, .sentenceEnd: continue
                    case .finished:
                        guard received else { throw invalid }
                        return true
                    default: throw invalid
                    }
                }
            }
            do {
                for try await done in group where done { group.cancelAll() }
            } catch {
                socket.close()
                group.cancelAll()
                throw error
            }
        }
        if !Task.isCancelled { try? await socket.sendFrame(DoubaoTTSWire.frame(.disconnect)) }
    }
}
