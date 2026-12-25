import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import VersaillesCore

/// MiniCPM-o 5.5 realtime input mode. Chosen at connect time and never switched later.
public enum MiniCPMRealtimeMode: String, Hashable, Codable, Sendable, CaseIterable {
    case audio
    case omni
}

/// One ordered system segment for FC duplex `session.init`.
public struct MiniCPMSystemSegment: Hashable, Codable, Sendable {
    public var kind: String
    public var text: String?

    public init(kind: String = "text", text: String? = nil) {
        self.kind = kind
        self.text = text
    }

    public static func text(_ value: String) -> MiniCPMSystemSegment {
        MiniCPMSystemSegment(kind: "text", text: value)
    }
}

/// Function tool declared in `session.init.payload.system.tools`.
public struct MiniCPMToolDeclaration: Hashable, Sendable {
    public var name: String
    public var description: String
    public var parametersJSON: String

    public init(name: String, description: String, parametersJSON: String) {
        self.name = name
        self.description = description
        self.parametersJSON = parametersJSON
    }
}

/// Completed tool call from `response.tool_call.done`.
public struct MiniCPMToolCall: Hashable, Sendable {
    public var id: String
    public var name: String
    public var argumentsJSON: String
    public var errorMessage: String?

    public init(id: String, name: String, argumentsJSON: String, errorMessage: String? = nil) {
        self.id = id
        self.name = name
        self.argumentsJSON = argumentsJSON
        self.errorMessage = errorMessage
    }
}

/// Decoded server event. Unknown types are kept so a newer server does not break the client.
public enum MiniCPMRealtimeEvent: Hashable, Sendable {
    case queueDone
    case created(sessionID: String)
    case error(code: String, message: String)
    case closed(reason: String)
    case unitStarted(unitIndex: Int, inputID: String?)
    case thinkBegin
    case thinkDelta
    case thinkEnd
    case toolCallBegin(id: String)
    case toolCallDelta(id: String, argumentsDelta: String)
    case toolCallDone(MiniCPMToolCall)
    case spokenDelta(text: String, audio: Data?, sampleRate: Double)
    case spokenEnd(reason: String, fullText: String?)
    case nonSpokenEnd(reason: String)
    case unitCommitted(unitIndex: Int)
    case unknown(type: String)
}

/// PCM helpers for MiniCPM-o 5.5: 16 kHz float32 LE in, 24 kHz float32 LE out.
public enum MiniCPMPCM: Sendable {
    public static let inputSampleRate = 16_000
    public static let outputSampleRate = 24_000
    public static let samplesPerUnit = 16_000

    public static func encodeFloat32LE(_ samples: [Float]) -> Data {
        var data = Data(count: samples.count * 4)
        data.withUnsafeMutableBytes { raw in
            let dest = raw.bindMemory(to: UInt32.self)
            for (index, sample) in samples.enumerated() {
                dest[index] = sample.bitPattern.littleEndian
            }
        }
        return data
    }

    public static func decodeFloat32LE(_ data: Data) -> [Float] {
        let usable = data.count - (data.count % 4)
        guard usable > 0 else { return [] }
        return data.prefix(usable).withUnsafeBytes { raw in
            let words = raw.bindMemory(to: UInt32.self)
            return (0..<words.count).map { Float(bitPattern: UInt32(littleEndian: words[$0])) }
        }
    }

    public static func encodeBase64(_ samples: [Float]) -> String {
        encodeFloat32LE(samples).base64EncodedString()
    }

    public static func decodeBase64(_ value: String) -> Data? {
        let trimmed: String
        if let comma = value.firstIndex(of: ",") {
            trimmed = String(value[value.index(after: comma)...])
        } else {
            trimmed = value
        }
        return Data(base64Encoded: trimmed)
    }

    /// Converts a captured chunk to mono 16 kHz float32 samples.
    public static func samples16k(from chunk: AudioChunk) -> [Float] {
        let mono = monoFloats(from: chunk)
        let rate = chunk.format.sampleRate
        if abs(rate - Double(inputSampleRate)) < 0.5 { return mono }
        return resample(mono, from: rate, to: Double(inputSampleRate))
    }

    public static func silenceUnit() -> [Float] {
        Array(repeating: 0, count: samplesPerUnit)
    }

    public static func rms(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sum: Float = 0
        for sample in samples { sum += sample * sample }
        return min(1, sqrt(sum / Float(samples.count)))
    }

    private static func monoFloats(from chunk: AudioChunk) -> [Float] {
        let channels = max(1, chunk.format.channelCount)
        switch chunk.format.encoding {
        case .pcmFloat32:
            let all = decodeFloat32LE(chunk.data)
            if channels == 1 { return all }
            var mono: [Float] = []
            mono.reserveCapacity(all.count / channels)
            var index = 0
            while index + channels <= all.count {
                var sum: Float = 0
                for channel in 0..<channels { sum += all[index + channel] }
                mono.append(sum / Float(channels))
                index += channels
            }
            return mono
        case .pcmInt16:
            let bytes = [UInt8](chunk.data)
            var samples: [Float] = []
            samples.reserveCapacity(bytes.count / (2 * channels))
            var index = 0
            while index + (2 * channels) <= bytes.count {
                var sum: Float = 0
                for channel in 0..<channels {
                    let offset = index + channel * 2
                    let bits = UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
                    sum += Float(Int16(bitPattern: bits)) / 32768
                }
                samples.append(sum / Float(channels))
                index += 2 * channels
            }
            return samples
        }
    }

    private static func resample(_ input: [Float], from: Double, to: Double) -> [Float] {
        guard !input.isEmpty, from > 0, to > 0 else { return input }
        let outLength = max(1, Int((Double(input.count) * to / from).rounded()))
        var output = [Float](repeating: 0, count: outLength)
        let ratio = from / to
        for i in 0..<outLength {
            let position = Double(i) * ratio
            let index = min(input.count - 1, Int(position))
            let next = min(input.count - 1, index + 1)
            let fraction = Float(position - Double(index))
            output[i] = input[index] + (input[next] - input[index]) * fraction
        }
        return output
    }
}

/// Encodes and decodes MiniCPM-o 5.5 realtime JSON messages.
public enum MiniCPMRealtimeProtocol: Sendable {
    public static let officialEndpoint = "wss://api.modelbest.cn/v1/realtime"
    public static let modelID = "MiniCPM-o-5.5"
    public static let defaultMaxSliceNums = 2

    public static func websocketURL(
        endpoint: String,
        mode: MiniCPMRealtimeMode,
        model: String = modelID
    ) throws -> URL {
        let trimmed = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "wss" || scheme == "ws",
              let host = components.host, !host.isEmpty
        else {
            throw VersaillesError.invalidInput("Invalid MiniCPM realtime endpoint")
        }
        if scheme == "ws" {
            let loopback = ["localhost", "127.0.0.1", "::1"].contains(host.lowercased())
            guard loopback else {
                throw VersaillesError.invalidInput("MiniCPM realtime ws is only allowed on loopback")
            }
        }
        var items = components.queryItems ?? []
        items.removeAll { $0.name == "model" || $0.name == "mode" }
        items.append(URLQueryItem(name: "model", value: model))
        items.append(URLQueryItem(name: "mode", value: mode.rawValue))
        components.queryItems = items
        guard let url = components.url else {
            throw VersaillesError.invalidInput("Invalid MiniCPM realtime endpoint")
        }
        return url
    }

    public static func handshakeRequest(url: URL, apiKey: Secret) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("Bearer \(apiKey.reveal())", forHTTPHeaderField: "Authorization")
        return request
    }

    public static func sessionInit(
        systemPrompt: String,
        tools: [MiniCPMToolDeclaration],
        generateAudio: Bool,
        maxSliceNums: Int?,
        mode: MiniCPMRealtimeMode
    ) throws -> String {
        var system: [String: Any] = [
            "segments": [["kind": "text", "text": systemPrompt]],
        ]
        if !tools.isEmpty {
            system["tools"] = tools.map { tool -> [String: Any] in
                let parameters = (try? JSONSerialization.jsonObject(with: Data(tool.parametersJSON.utf8)))
                    ?? ["type": "object", "properties": [String: Any]()]
                return [
                    "type": "function",
                    "function": [
                        "name": tool.name,
                        "description": tool.description,
                        "parameters": parameters,
                    ],
                ]
            }
        }
        var payload: [String: Any] = [
            "fc_duplex": true,
            "system": system,
            "generate_audio": generateAudio,
        ]
        if mode == .omni, let maxSliceNums {
            payload["max_slice_nums"] = min(4, max(1, maxSliceNums))
        }
        return try encode(["type": "session.init", "payload": payload])
    }

    public static func inputAppend(
        inputID: String,
        audioBase64: String,
        videoFrames: [String]?,
        mode: MiniCPMRealtimeMode
    ) throws -> String {
        var input: [String: Any] = [
            "input_id": inputID,
            "audio_base64": audioBase64,
        ]
        if mode == .omni {
            guard let videoFrames, videoFrames.count == 1, !videoFrames[0].isEmpty else {
                throw VersaillesError.invalidInput("Omni mode requires exactly one JPEG frame")
            }
            input["video_frames"] = videoFrames
        } else if videoFrames != nil {
            throw VersaillesError.invalidInput("Audio mode cannot send video frames")
        }
        return try encode(["type": "input.append", "input": input])
    }

    public static func toolResult(id: String, content: String) throws -> String {
        try encode(["type": "input.tool_result", "tool_call_id": id, "content": content])
    }

    public static func standaloneEvent(id: String, content: String) throws -> String {
        try encode(["type": "input.standalone_event", "event_id": id, "content": content])
    }

    public static func sessionClose() throws -> String {
        try encode(["type": "session.close"])
    }

    public static func decodeEvent(_ text: String) throws -> MiniCPMRealtimeEvent {
        guard let data = text.data(using: .utf8),
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = object["type"] as? String
        else {
            throw VersaillesError.decoding("Invalid MiniCPM realtime event")
        }
        switch type {
        case "session.queue_done":
            return .queueDone
        case "session.created":
            return .created(sessionID: object["session_id"] as? String ?? "")
        case "error":
            let nested = object["error"] as? [String: Any]
            let code = (nested?["code"] as? String) ?? (object["code"] as? String) ?? "error"
            let message = (nested?["message"] as? String) ?? (object["message"] as? String) ?? ""
            return .error(code: code, message: message)
        case "session.closed":
            return .closed(reason: object["reason"] as? String ?? "closed")
        case "response.unit.started":
            return .unitStarted(
                unitIndex: intValue(object["unit_index"]) ?? 0,
                inputID: object["input_id"] as? String
            )
        case "response.think.begin":
            return .thinkBegin
        case "response.think.delta":
            return .thinkDelta
        case "response.think.end":
            return .thinkEnd
        case "response.tool_call.begin":
            return .toolCallBegin(id: object["tool_call_id"] as? String ?? "")
        case "response.tool_call.delta":
            let call = object["call"] as? [String: Any]
            let delta = (call?["arguments"] as? String) ?? (object["delta"] as? String) ?? ""
            return .toolCallDelta(id: object["tool_call_id"] as? String ?? "", argumentsDelta: delta)
        case "response.tool_call.done":
            return .toolCallDone(decodeToolCall(object))
        case "response.spoken.delta":
            let text = spokenText(object["steps"])
            let audio = (object["audio"] as? String).flatMap(MiniCPMPCM.decodeBase64)
            let rate = doubleValue(object["sample_rate"]) ?? Double(MiniCPMPCM.outputSampleRate)
            return .spokenDelta(text: text, audio: audio, sampleRate: rate)
        case "response.spoken.end":
            return .spokenEnd(reason: object["reason"] as? String ?? "", fullText: object["full_text"] as? String)
        case "response.non_spoken.end":
            return .nonSpokenEnd(reason: object["reason"] as? String ?? "")
        case "response.unit.committed":
            return .unitCommitted(unitIndex: intValue(object["unit_index"]) ?? 0)
        default:
            return .unknown(type: type)
        }
    }

    public static func unitID(_ index: Int) -> String {
        String(format: "unit_%06d", index)
    }

    private static func decodeToolCall(_ object: [String: Any]) -> MiniCPMToolCall {
        let id = object["tool_call_id"] as? String ?? ""
        let call = object["call"] as? [String: Any] ?? [:]
        let name = (call["name"] as? String) ?? (object["name"] as? String) ?? ""
        let arguments: String
        let rawArguments = call["arguments"] ?? object["arguments"]
        if let text = rawArguments as? String {
            arguments = text.isEmpty ? "{}" : text
        } else if let nested = rawArguments,
                  let data = try? JSONSerialization.data(withJSONObject: nested),
                  let text = String(data: data, encoding: .utf8) {
            arguments = text
        } else {
            arguments = "{}"
        }
        var errorMessage: String?
        if let error = object["error"] as? [String: Any] {
            errorMessage = (error["message"] as? String) ?? (error["code"] as? String)
        } else if let error = object["error"] as? String {
            errorMessage = error
        }
        return MiniCPMToolCall(id: id, name: name, argumentsJSON: arguments, errorMessage: errorMessage)
    }

    private static func spokenText(_ steps: Any?) -> String {
        guard let steps = steps as? [[String: Any]] else { return "" }
        return steps.compactMap { step in
            guard (step["kind"] as? String) == "text" else { return nil }
            return step["text"] as? String
        }.joined()
    }

    private static func encode(_ object: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        guard let text = String(data: data, encoding: .utf8) else {
            throw VersaillesError.decoding("Could not encode MiniCPM realtime message")
        }
        return text
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let number = value as? Int { return number }
        if let number = value as? NSNumber { return number.intValue }
        return nil
    }

    private static func doubleValue(_ value: Any?) -> Double? {
        if let number = value as? Double { return number }
        if let number = value as? NSNumber { return number.doubleValue }
        return nil
    }
}
