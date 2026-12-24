import Foundation
import VersaillesCore
import VersaillesProviders

/// Persisted MiniCPM-o 5.5 full-duplex settings. The API key lives in the secret store,
/// never in this value.
public struct MiniCPMRealtimeSettings: Hashable, Sendable {
    public static let enabledKey = "Versailles.minicpmRealtime.enabled"
    public static let modeKey = "Versailles.minicpmRealtime.mode"
    public static let endpointKey = "Versailles.minicpmRealtime.endpoint"
    public static let maxSliceNumsKey = "Versailles.minicpmRealtime.maxSliceNums"
    public static let generateAudioKey = "Versailles.minicpmRealtime.generateAudio"
    public static let diagnosticKey = "Versailles.minicpmRealtime.diagnostic"
    public static let secretRef = SecretRef(name: "provider.minicpm-realtime.apiKey")

    public var enabled: Bool
    public var mode: MiniCPMRealtimeMode
    public var endpoint: String
    public var maxSliceNums: Int
    public var generateAudio: Bool

    public init(
        enabled: Bool = false,
        mode: MiniCPMRealtimeMode = .omni,
        endpoint: String = MiniCPMRealtimeProtocol.officialEndpoint,
        maxSliceNums: Int = MiniCPMRealtimeProtocol.defaultMaxSliceNums,
        generateAudio: Bool = true
    ) {
        self.enabled = enabled
        self.mode = mode
        self.endpoint = endpoint
        self.maxSliceNums = min(4, max(1, maxSliceNums))
        self.generateAudio = generateAudio
    }

    public static func load(from defaults: UserDefaults = .standard) -> MiniCPMRealtimeSettings {
        let enabled = defaults.object(forKey: enabledKey) as? Bool ?? false
        let mode = MiniCPMRealtimeMode(rawValue: defaults.string(forKey: modeKey) ?? "") ?? .omni
        let endpoint = defaults.string(forKey: endpointKey)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let slices = defaults.object(forKey: maxSliceNumsKey) as? Int ?? MiniCPMRealtimeProtocol.defaultMaxSliceNums
        let generateAudio = defaults.object(forKey: generateAudioKey) as? Bool ?? true
        return MiniCPMRealtimeSettings(
            enabled: enabled,
            mode: mode,
            endpoint: (endpoint?.isEmpty == false) ? endpoint! : MiniCPMRealtimeProtocol.officialEndpoint,
            maxSliceNums: slices,
            generateAudio: generateAudio
        )
    }

    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: Self.enabledKey)
        defaults.set(mode.rawValue, forKey: Self.modeKey)
        defaults.set(endpoint, forKey: Self.endpointKey)
        defaults.set(maxSliceNums, forKey: Self.maxSliceNumsKey)
        defaults.set(generateAudio, forKey: Self.generateAudioKey)
    }

    public static func loadDiagnostic(from defaults: UserDefaults = .standard) -> String {
        defaults.string(forKey: diagnosticKey) ?? ""
    }

    public static func saveDiagnostic(_ value: String, to defaults: UserDefaults = .standard) {
        defaults.set(value, forKey: diagnosticKey)
    }

    /// Validates the endpoint without contacting the network.
    public func validatedEndpoint() throws -> URL {
        try MiniCPMRealtimeProtocol.websocketURL(endpoint: endpoint, mode: mode)
    }
}

/// Whether a local TTS engine may speak a reply. MiniCPM already generated audio
/// when `generateAudio` is true, so a second voice must stay silent.
public enum MiniCPMSpeechPolicy: Sendable {
    public static func localTTSAllowed(generateAudio: Bool) -> Bool {
        !generateAudio
    }

    public static func sessionSilentMode(existingSilent: Bool, generateAudio: Bool) -> Bool {
        existingSilent || generateAudio
    }
}

/// Desktop tools offered to MiniCPM-o 5.5. The model never executes them.
public enum MiniCPMDesktopTools: Sendable {
    public static let performDesktopRequest = "perform_desktop_request"

    public static var declarations: [MiniCPMToolDeclaration] {
        [
            MiniCPMToolDeclaration(
                name: performDesktopRequest,
                description: "Ask Versailles to carry out a desktop request on this Mac. Use this for opening apps, clicking, typing, and other on-screen actions. Versailles applies its own safety checks and confirmations.",
                parametersJSON: #"{"type":"object","properties":{"request":{"type":"string","description":"The desktop request in the person's language."}},"required":["request"]}"#
            ),
        ]
    }

    public static func requestText(from argumentsJSON: String) -> String? {
        guard let data = argumentsJSON.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let request = object["request"] as? String
        else { return nil }
        let trimmed = request.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// Executes a MiniCPM tool call with the local action engine.
public protocol MiniCPMToolExecuting: Sendable {
    func execute(_ call: MiniCPMToolCall) async -> String
}

/// Runs `perform_desktop_request` through an injected handler and reports failures as text.
public struct MiniCPMDesktopToolExecutor: MiniCPMToolExecuting {
    private let runRequest: @Sendable (String) async -> String

    public init(runRequest: @escaping @Sendable (String) async -> String) {
        self.runRequest = runRequest
    }

    public func execute(_ call: MiniCPMToolCall) async -> String {
        if let error = call.errorMessage, !error.isEmpty {
            return #"{"status":"error","message":"tool call parse failed"}"#
        }
        guard call.name == MiniCPMDesktopTools.performDesktopRequest else {
            return #"{"status":"error","message":"unknown tool"}"#
        }
        guard let request = MiniCPMDesktopTools.requestText(from: call.argumentsJSON) else {
            return #"{"status":"error","message":"missing request"}"#
        }
        let result = await runRequest(request)
        return result
    }
}
