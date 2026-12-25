import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import VersaillesCore

/// Text WebSocket used by the MiniCPM-o 5.5 realtime client. Tests inject a fake.
public protocol MiniCPMRealtimeSocket: Sendable {
    func sendText(_ text: String) async throws
    func receiveText() async throws -> String
    func shutdown()
}

extension URLSessionWebSocketTask: MiniCPMRealtimeSocket {
    public func sendText(_ text: String) async throws {
        try await send(.string(text))
    }

    public func receiveText() async throws -> String {
        switch try await receive() {
        case .string(let text):
            return text
        case .data(let data):
            guard let text = String(data: data, encoding: .utf8) else {
                throw VersaillesError.decoding("MiniCPM realtime sent a non-text frame")
            }
            return text
        @unknown default:
            throw VersaillesError.decoding("MiniCPM realtime sent an unknown frame")
        }
    }

    public func shutdown() {
        cancel(with: .goingAway, reason: nil)
    }
}

/// Configuration for one MiniCPM-o 5.5 FC duplex connection.
public struct MiniCPMRealtimeConfiguration: Sendable {
    public var endpoint: String
    public var mode: MiniCPMRealtimeMode
    public var apiKey: Secret
    public var systemPrompt: String
    public var tools: [MiniCPMToolDeclaration]
    public var generateAudio: Bool
    public var maxSliceNums: Int

    public init(
        endpoint: String = MiniCPMRealtimeProtocol.officialEndpoint,
        mode: MiniCPMRealtimeMode = .omni,
        apiKey: Secret,
        systemPrompt: String,
        tools: [MiniCPMToolDeclaration] = [],
        generateAudio: Bool = true,
        maxSliceNums: Int = MiniCPMRealtimeProtocol.defaultMaxSliceNums
    ) {
        self.endpoint = endpoint
        self.mode = mode
        self.apiKey = apiKey
        self.systemPrompt = systemPrompt
        self.tools = tools
        self.generateAudio = generateAudio
        self.maxSliceNums = min(4, max(1, maxSliceNums))
    }
}

/// Opens a MiniCPM-o 5.5 FC duplex WebSocket, sends `session.init` immediately, and
/// yields decoded events after `session.created`. `session.queue_done` is ignored.
public actor MiniCPMRealtimeClient {
    public let configuration: MiniCPMRealtimeConfiguration
    private let open: @Sendable (MiniCPMRealtimeConfiguration) throws -> any MiniCPMRealtimeSocket
    private var socket: (any MiniCPMRealtimeSocket)?
    private var receiver: Task<Void, Never>?
    private var continuation: AsyncThrowingStream<MiniCPMRealtimeEvent, Error>.Continuation?
    public private(set) var sessionID: String?
    public private(set) var requestID: String?
    private var created = false
    private var closed = false

    public init(
        configuration: MiniCPMRealtimeConfiguration,
        open: (@Sendable (MiniCPMRealtimeConfiguration) throws -> any MiniCPMRealtimeSocket)? = nil
    ) {
        self.configuration = configuration
        self.open = open ?? { config in
            let url = try MiniCPMRealtimeProtocol.websocketURL(endpoint: config.endpoint, mode: config.mode)
            let request = MiniCPMRealtimeProtocol.handshakeRequest(url: url, apiKey: config.apiKey)
            let task = URLSession.shared.webSocketTask(with: request)
            task.maximumMessageSize = 8_388_608
            task.resume()
            return task
        }
    }

    /// Connects, sends `session.init`, and waits until `session.created`.
    public func connect() async throws -> AsyncThrowingStream<MiniCPMRealtimeEvent, Error> {
        guard socket == nil else {
            throw VersaillesError.invalidInput("MiniCPM realtime session already started")
        }
        let socket = try open(configuration)
        self.socket = socket
        let initMessage = try MiniCPMRealtimeProtocol.sessionInit(
            systemPrompt: configuration.systemPrompt,
            tools: configuration.tools,
            generateAudio: configuration.generateAudio,
            maxSliceNums: configuration.maxSliceNums,
            mode: configuration.mode
        )
        try await socket.sendText(initMessage)

        let (stream, continuation) = AsyncThrowingStream<MiniCPMRealtimeEvent, Error>.makeStream()
        self.continuation = continuation

        // session.created may be delayed while the server prefills the system prompt.
        let deadline = ContinuousClock.now + .seconds(30)
        while !created {
            if ContinuousClock.now > deadline {
                await close()
                throw VersaillesError.timeout
            }
            let text = try await socket.receiveText()
            let event = try MiniCPMRealtimeProtocol.decodeEvent(text)
            switch event {
            case .queueDone:
                continue
            case .created(let sessionID):
                self.sessionID = sessionID
                created = true
            case .error(let code, let message):
                await close()
                throw VersaillesError.providerUnavailable("MiniCPM realtime \(code)\(message.isEmpty ? "" : ": \(message)")")
            case .closed(let reason):
                await close()
                throw VersaillesError.providerUnavailable("MiniCPM realtime closed: \(reason)")
            default:
                continuation.yield(event)
            }
        }

        receiver = Task { [weak self] in
            await self?.receiveLoop()
        }
        return stream
    }

    public func append(inputID: String, audio: [Float], jpegFrame: Data?) async throws {
        guard created, let socket else {
            throw VersaillesError.invalidInput("MiniCPM realtime session is not ready")
        }
        let frames: [String]?
        if configuration.mode == .omni {
            guard let jpegFrame, !jpegFrame.isEmpty else {
                throw VersaillesError.invalidInput("Omni mode requires a JPEG frame")
            }
            frames = [jpegFrame.base64EncodedString()]
        } else {
            frames = nil
        }
        let message = try MiniCPMRealtimeProtocol.inputAppend(
            inputID: inputID,
            audioBase64: MiniCPMPCM.encodeBase64(audio),
            videoFrames: frames,
            mode: configuration.mode
        )
        try await socket.sendText(message)
    }

    public func sendToolResult(id: String, content: String) async throws {
        guard let socket else { throw VersaillesError.invalidInput("MiniCPM realtime session is closed") }
        try await socket.sendText(try MiniCPMRealtimeProtocol.toolResult(id: id, content: content))
    }

    public func sendStandaloneEvent(id: String, content: String) async throws {
        guard let socket else { throw VersaillesError.invalidInput("MiniCPM realtime session is closed") }
        try await socket.sendText(try MiniCPMRealtimeProtocol.standaloneEvent(id: id, content: content))
    }

    public func close() async {
        guard !closed else { return }
        closed = true
        receiver?.cancel()
        receiver = nil
        if let socket {
            try? await socket.sendText(try MiniCPMRealtimeProtocol.sessionClose())
            socket.shutdown()
        }
        socket = nil
        continuation?.finish()
        continuation = nil
    }

    private func receiveLoop() async {
        guard let socket else { return }
        do {
            while !Task.isCancelled && !closed {
                let text = try await socket.receiveText()
                let event = try MiniCPMRealtimeProtocol.decodeEvent(text)
                if case .queueDone = event { continue }
                continuation?.yield(event)
                if case .closed = event { break }
                if case .error = event { break }
            }
            continuation?.finish()
        } catch {
            if !closed {
                continuation?.finish(throwing: error)
            }
        }
    }
}

/// Result of a MiniCPM realtime connection check. Never includes the API key.
public struct MiniCPMRealtimeDiagnostic: Hashable, Sendable {
    public var ok: Bool
    public var sessionID: String
    public var message: String

    public init(ok: Bool, sessionID: String = "", message: String) {
        self.ok = ok
        self.sessionID = sessionID
        self.message = message
    }
}

/// Connects, waits for `session.created`, then closes. Used by Settings diagnostics.
public enum MiniCPMRealtimeProbe: Sendable {
    public static func test(
        configuration: MiniCPMRealtimeConfiguration,
        open: (@Sendable (MiniCPMRealtimeConfiguration) throws -> any MiniCPMRealtimeSocket)? = nil
    ) async -> MiniCPMRealtimeDiagnostic {
        let client = MiniCPMRealtimeClient(configuration: configuration, open: open)
        do {
            _ = try await client.connect()
            let sessionID = await client.sessionID ?? ""
            await client.close()
            return MiniCPMRealtimeDiagnostic(
                ok: true,
                sessionID: sessionID,
                message: sessionID.isEmpty ? "connected" : "connected \(sessionID)"
            )
        } catch {
            await client.close()
            return MiniCPMRealtimeDiagnostic(ok: false, message: diagnosticMessage(error))
        }
    }

    private static func diagnosticMessage(_ error: Error) -> String {
        if let error = error as? VersaillesError {
            switch error {
            case .timeout: return "timeout"
            case .invalidInput(let message), .providerUnavailable(let message),
                 .network(let message), .decoding(let message), .unsupported(let message):
                return message
            default:
                return "connection failed"
            }
        }
        return "connection failed"
    }
}
