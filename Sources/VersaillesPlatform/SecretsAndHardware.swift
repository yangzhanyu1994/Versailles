import Foundation
import VersaillesCore

/// Reads, writes and removes secrets in a platform-appropriate store.
public protocol SecretStore: Sendable {
    /// Returns a secret for a reference, or nil when absent.
    func secret(for ref: SecretRef) async throws -> Secret?
    /// Stores a secret for a reference.
    func setSecret(_ secret: Secret, for ref: SecretRef) async throws
    /// Removes a secret for a reference.
    func removeSecret(for ref: SecretRef) async throws
}

/// The non-secret diagnostic state of an environment-backed secret reference.
public enum EnvironmentSecretStatus: Hashable, Sendable {
    /// The reference has no entry in the deliberate provider-to-variable map.
    case unmapped
    /// The reference is mapped, but the named variable is absent or empty.
    case missing(variable: String)
    /// The reference is mapped and the named variable contains a value.
    case present(variable: String)
}

/// A read-only secret store backed by process environment variables.
public struct EnvironmentSecretStore: SecretStore, Hashable, Sendable {
    private let environment: [String: String]

    public init(environment: [String: String]? = nil) {
        self.environment = environment ?? ProcessInfo.processInfo.environment
    }

    /// Maps a provider secret reference to the environment variable used by Versailles.
    ///
    /// This deliberately small allowlist is also the diagnostic surface: when `secret(for:)`
    /// returns nil, callers can inspect this method. A nil result means the reference is unmapped
    /// (usually a new provider that needs an entry here); a non-nil result names the variable whose
    /// value is absent or empty in the environment.
    public static func environmentVariable(for ref: SecretRef) -> String? {
        switch ref.name {
        case "provider.jev.apiKey": return "VERSAILLES_TYPESAFE_API_KEY"
        case "provider.gemini.apiKey": return "VERSAILLES_GEMINI_API_KEY"
        case "provider.openrouter.apiKey": return "VERSAILLES_OPENROUTER_API_KEY"
        case "provider.quebragalho.apiKey", "provider.quebragalho-anthropic.apiKey": return "VERSAILLES_QUEBRAGALHO_API_KEY"
        case "provider.opencode.apiKey": return "VERSAILLES_OPENCODE_API_KEY"
        case "provider.openai.apiKey": return "OPENAI_API_KEY"
        case "provider.anthropic.apiKey": return "ANTHROPIC_API_KEY"
        case "provider.minicpm-realtime.apiKey": return "VERSAILLES_MINICPM_API_KEY"
        default: return nil
        }
    }

    /// Returns the non-secret diagnostic state for a reference without exposing any secret value.
    public func status(for ref: SecretRef) -> EnvironmentSecretStatus {
        guard let variable = Self.environmentVariable(for: ref) else { return .unmapped }
        guard let value = environment[variable], !value.isEmpty else { return .missing(variable: variable) }
        return .present(variable: variable)
    }

    /// Returns nil both for unmapped references and for mapped variables that are absent or empty.
    /// Use `status(for:)` or `environmentVariable(for:)` to distinguish those cases when configuring a provider.
    public func secret(for ref: SecretRef) async throws -> Secret? {
        guard let variable = Self.environmentVariable(for: ref),
              let value = environment[variable],
              !value.isEmpty else { return nil }
        return Secret(value)
    }

    public func setSecret(_ secret: Secret, for ref: SecretRef) async throws {
        throw VersaillesError.unsupported("EnvironmentSecretStore is read-only")
    }

    public func removeSecret(for ref: SecretRef) async throws {
        throw VersaillesError.unsupported("EnvironmentSecretStore is read-only")
    }
}

/// A portable operating-system version.
public struct OSVersion: Hashable, Codable, Sendable {
    public var major: Int
    public var minor: Int
    public var patch: Int

    public init(major: Int, minor: Int, patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }
}

/// Hardware and operating-system information used by onboarding decisions.
public struct HardwareInfo: Hashable, Codable, Sendable {
    public var chip: String
    public var architecture: String
    public var physicalMemoryBytes: UInt64
    public var performanceCores: Int?
    public var efficiencyCores: Int?
    public var hasNeuralEngine: Bool
    public var osName: String
    public var osVersion: OSVersion

    public init(
        chip: String,
        architecture: String,
        physicalMemoryBytes: UInt64,
        performanceCores: Int? = nil,
        efficiencyCores: Int? = nil,
        hasNeuralEngine: Bool,
        osName: String,
        osVersion: OSVersion
    ) {
        self.chip = chip
        self.architecture = architecture
        self.physicalMemoryBytes = physicalMemoryBytes
        self.performanceCores = performanceCores
        self.efficiencyCores = efficiencyCores
        self.hasNeuralEngine = hasNeuralEngine
        self.osName = osName
        self.osVersion = osVersion
    }
}

/// Supplies hardware information for local-model onboarding.
public protocol HardwareProfileProvider: Sendable {
    /// Returns the current hardware profile.
    func current() async -> HardwareInfo
}

/// Reads and requests system permissions.
public protocol PermissionsProvider: Sendable {
    /// Returns the current status for a permission.
    func status(_ permission: Permission) async -> PermissionStatus
    /// Requests a permission and returns its resulting status.
    func request(_ permission: Permission) async -> PermissionStatus
    /// Opens the platform settings pane for a permission.
    func openSystemSettings(for permission: Permission) async
}
