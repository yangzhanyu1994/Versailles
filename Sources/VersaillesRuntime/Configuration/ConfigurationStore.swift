import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders

// MARK: - Strict RFC 8259 JSON parser (rejects duplicate keys)

enum StrictJSONValue: Sendable {
    case object([(key: String, value: StrictJSONValue)])
    case array([StrictJSONValue])
    case string(String)
    case number(String)
    case bool(Bool)
    case null
}

enum StrictJSONParser {
    private static let maxDepth = 64

    static func parse(_ data: Data) throws -> StrictJSONValue {
        var parser = Parser(bytes: Array(data))
        parser.skipWhitespace()
        let value = try parser.parseValue(path: "$", depth: 0)
        parser.skipWhitespace()
        guard parser.isAtEnd else {
            throw VersaillesError.decoding("Invalid JSON syntax at $: unexpected trailing content")
        }
        return value
    }

    private struct Parser {
        let bytes: [UInt8]
        var index: Int = 0

        var isAtEnd: Bool { index >= bytes.count }

        mutating func skipWhitespace() {
            while index < bytes.count {
                switch bytes[index] {
                case 0x20, 0x09, 0x0A, 0x0D:
                    index += 1
                default:
                    return
                }
            }
        }

        mutating func parseValue(path: String, depth: Int) throws -> StrictJSONValue {
            guard depth <= maxDepth else {
                throw VersaillesError.decoding("JSON nesting exceeds maximum depth at \(path)")
            }
            skipWhitespace()
            guard !isAtEnd else {
                throw VersaillesError.decoding("Invalid JSON syntax at \(path): unexpected end of input")
            }

            switch bytes[index] {
            case 0x7B: // {
                return try parseObject(path: path, depth: depth + 1)
            case 0x5B: // [
                return try parseArray(path: path, depth: depth + 1)
            case 0x22: // "
                return .string(try parseString(path: path))
            case 0x74: // t
                try consumeLiteral([0x74, 0x72, 0x75, 0x65], path: path)
                return .bool(true)
            case 0x66: // f
                try consumeLiteral([0x66, 0x61, 0x6C, 0x73, 0x65], path: path)
                return .bool(false)
            case 0x6E: // n
                try consumeLiteral([0x6E, 0x75, 0x6C, 0x6C], path: path)
                return .null
            case 0x2D, 0x30...0x39:
                return .number(try parseNumber(path: path))
            default:
                throw VersaillesError.decoding("Invalid JSON syntax at \(path)")
            }
        }

        mutating func parseObject(path: String, depth: Int) throws -> StrictJSONValue {
            index += 1 // consume '{'
            skipWhitespace()
            var entries: [(key: String, value: StrictJSONValue)] = []
            var seenKeys: Set<String> = []

            if !isAtEnd && bytes[index] == 0x7D { // '}'
                index += 1
                return .object(entries)
            }

            var entryIndex = 0
            while true {
                skipWhitespace()
                guard !isAtEnd && bytes[index] == 0x22 else {
                    throw VersaillesError.decoding("Invalid JSON syntax at \(path): expected string key")
                }
                let key = try parseString(path: path)
                guard seenKeys.insert(key).inserted else {
                    throw VersaillesError.invalidInput("Duplicate JSON key at \(path)")
                }
                skipWhitespace()
                guard !isAtEnd && bytes[index] == 0x3A else { // ':'
                    throw VersaillesError.decoding("Invalid JSON syntax at \(path): expected ':'")
                }
                index += 1
                let childPath = "\(path).entry[\(entryIndex)]"
                let value = try parseValue(path: childPath, depth: depth)
                entries.append((key: key, value: value))
                entryIndex += 1

                skipWhitespace()
                guard !isAtEnd else {
                    throw VersaillesError.decoding("Invalid JSON syntax at \(path): unterminated object")
                }
                if bytes[index] == 0x2C { // ','
                    index += 1
                    continue
                }
                if bytes[index] == 0x7D { // '}'
                    index += 1
                    return .object(entries)
                }
                throw VersaillesError.decoding("Invalid JSON syntax at \(path): expected ',' or '}'")
            }
        }

        mutating func parseArray(path: String, depth: Int) throws -> StrictJSONValue {
            index += 1 // consume '['
            skipWhitespace()
            var items: [StrictJSONValue] = []

            if !isAtEnd && bytes[index] == 0x5D { // ']'
                index += 1
                return .array(items)
            }

            var itemIndex = 0
            while true {
                let value = try parseValue(path: "\(path)[\(itemIndex)]", depth: depth)
                items.append(value)
                itemIndex += 1

                skipWhitespace()
                guard !isAtEnd else {
                    throw VersaillesError.decoding("Invalid JSON syntax at \(path): unterminated array")
                }
                if bytes[index] == 0x2C { // ','
                    index += 1
                    continue
                }
                if bytes[index] == 0x5D { // ']'
                    index += 1
                    return .array(items)
                }
                throw VersaillesError.decoding("Invalid JSON syntax at \(path): expected ',' or ']'")
            }
        }

        mutating func parseString(path: String) throws -> String {
            index += 1 // consume opening '"'
            var output: [UInt8] = []

            while index < bytes.count {
                let byte = bytes[index]
                if byte == 0x22 { // closing '"'
                    index += 1
                    guard let string = String(bytes: output, encoding: .utf8) else {
                        throw VersaillesError.decoding("Invalid UTF-8 string at \(path)")
                    }
                    return string
                }
                if byte < 0x20 {
                    throw VersaillesError.decoding("Invalid unescaped control character in JSON string at \(path)")
                }
                if byte == 0x5C { // '\'
                    index += 1
                    guard index < bytes.count else {
                        throw VersaillesError.decoding("Unterminated escape sequence in JSON string at \(path)")
                    }
                    switch bytes[index] {
                    case 0x22: output.append(0x22)
                    case 0x5C: output.append(0x5C)
                    case 0x2F: output.append(0x2F)
                    case 0x62: output.append(0x08)
                    case 0x66: output.append(0x0C)
                    case 0x6E: output.append(0x0A)
                    case 0x72: output.append(0x0D)
                    case 0x74: output.append(0x09)
                    case 0x75:
                        index += 1
                        let codeUnit = try parseHex4(path: path)
                        let scalar: Unicode.Scalar
                        if (0xD800...0xDBFF).contains(codeUnit) {
                            guard index + 2 <= bytes.count, bytes[index] == 0x5C, bytes[index + 1] == 0x75 else {
                                throw VersaillesError.decoding("Invalid UTF-16 surrogate pair in JSON string at \(path)")
                            }
                            index += 2
                            let low = try parseHex4(path: path)
                            guard (0xDC00...0xDFFF).contains(low) else {
                                throw VersaillesError.decoding("Invalid UTF-16 low surrogate in JSON string at \(path)")
                            }
                            let combined = 0x10000 + ((UInt32(codeUnit) - 0xD800) << 10) + (UInt32(low) - 0xDC00)
                            guard let valid = Unicode.Scalar(combined) else {
                                throw VersaillesError.decoding("Invalid Unicode scalar in JSON string at \(path)")
                            }
                            scalar = valid
                        } else if (0xDC00...0xDFFF).contains(codeUnit) {
                            throw VersaillesError.decoding("Unexpected UTF-16 low surrogate in JSON string at \(path)")
                        } else {
                            guard let valid = Unicode.Scalar(codeUnit) else {
                                throw VersaillesError.decoding("Invalid Unicode scalar in JSON string at \(path)")
                            }
                            scalar = valid
                        }
                        output.append(contentsOf: String(scalar).utf8)
                        continue
                    default:
                        throw VersaillesError.decoding("Invalid escape sequence in JSON string at \(path)")
                    }
                    index += 1
                } else {
                    output.append(byte)
                    index += 1
                }
            }
            throw VersaillesError.decoding("Unterminated JSON string at \(path)")
        }

        mutating func parseHex4(path: String) throws -> UInt16 {
            guard index + 4 <= bytes.count else {
                throw VersaillesError.decoding("Truncated unicode escape in JSON string at \(path)")
            }
            var value: UInt16 = 0
            for offset in 0..<4 {
                let byte = bytes[index + offset]
                let digit: UInt16
                switch byte {
                case 0x30...0x39: digit = UInt16(byte - 0x30)
                case 0x41...0x46: digit = UInt16(byte - 0x41 + 10)
                case 0x61...0x66: digit = UInt16(byte - 0x61 + 10)
                default:
                    throw VersaillesError.decoding("Invalid unicode escape in JSON string at \(path)")
                }
                value = (value << 4) | digit
            }
            index += 4
            return value
        }

        mutating func parseNumber(path: String) throws -> String {
            let start = index
            if !isAtEnd && bytes[index] == 0x2D { index += 1 }
            guard !isAtEnd else {
                throw VersaillesError.decoding("Invalid JSON number at \(path)")
            }
            if bytes[index] == 0x30 {
                index += 1
            } else if (0x31...0x39).contains(bytes[index]) {
                index += 1
                while !isAtEnd && (0x30...0x39).contains(bytes[index]) { index += 1 }
            } else {
                throw VersaillesError.decoding("Invalid JSON number at \(path)")
            }
            if !isAtEnd && bytes[index] == 0x2E {
                index += 1
                guard !isAtEnd && (0x30...0x39).contains(bytes[index]) else {
                    throw VersaillesError.decoding("Invalid JSON number fraction at \(path)")
                }
                while !isAtEnd && (0x30...0x39).contains(bytes[index]) { index += 1 }
            }
            if !isAtEnd && (bytes[index] == 0x65 || bytes[index] == 0x45) {
                index += 1
                if !isAtEnd && (bytes[index] == 0x2B || bytes[index] == 0x2D) { index += 1 }
                guard !isAtEnd && (0x30...0x39).contains(bytes[index]) else {
                    throw VersaillesError.decoding("Invalid JSON number exponent at \(path)")
                }
                while !isAtEnd && (0x30...0x39).contains(bytes[index]) { index += 1 }
            }
            guard let string = String(bytes: bytes[start..<index], encoding: .utf8) else {
                throw VersaillesError.decoding("Invalid JSON number at \(path)")
            }
            return string
        }

        mutating func consumeLiteral(_ expected: [UInt8], path: String) throws {
            guard index + expected.count <= bytes.count else {
                throw VersaillesError.decoding("Invalid JSON literal at \(path)")
            }
            for (offset, byte) in expected.enumerated() where bytes[index + offset] != byte {
                throw VersaillesError.decoding("Invalid JSON literal at \(path)")
            }
            index += expected.count
        }
    }
}

// MARK: - Strict Decoding Helpers (never echo raw values)

enum StrictDecoding {
    struct DynamicKey: CodingKey {
        let stringValue: String
        let intValue: Int?

        init?(stringValue: String) {
            self.stringValue = stringValue
            self.intValue = nil
        }

        init?(intValue: Int) {
            self.stringValue = String(intValue)
            self.intValue = intValue
        }
    }

    static func rejectUnknownKeys(in decoder: any Decoder, allowed: [String], path: String) throws {
        let allowedSet = Set(allowed)
        let container = try decoder.container(keyedBy: DynamicKey.self)
        for key in container.allKeys where !allowedSet.contains(key.stringValue) {
            throw VersaillesError.invalidInput("Unknown JSON key at \(path)")
        }
    }

    static func safeCodingPath(_ codingPath: [any CodingKey], allowedKeys: Set<String>) -> String {
        var result = "$"
        for key in codingPath {
            if let index = key.intValue {
                result += "[\(index)]"
            } else if allowedKeys.contains(key.stringValue) {
                result += ".\(key.stringValue)"
            } else {
                result += ".<entry>"
            }
        }
        return result
    }

    static func wrapDecodingError(_ error: any Error, allowedKeys: Set<String>, label: String) -> VersaillesError {
        if let versaillesError = error as? VersaillesError {
            return versaillesError
        }
        if let decodingError = error as? DecodingError {
            switch decodingError {
            case let .typeMismatch(_, context):
                return .decoding("Invalid type at \(safeCodingPath(context.codingPath, allowedKeys: allowedKeys)) in \(label)")
            case let .valueNotFound(_, context):
                return .decoding("Missing value at \(safeCodingPath(context.codingPath, allowedKeys: allowedKeys)) in \(label)")
            case let .keyNotFound(key, context):
                let path = safeCodingPath(context.codingPath + [key], allowedKeys: allowedKeys)
                return .decoding("Missing required field at \(path) in \(label)")
            case let .dataCorrupted(context):
                return .decoding("Corrupted value at \(safeCodingPath(context.codingPath, allowedKeys: allowedKeys)) in \(label)")
            @unknown default:
                return .decoding("Failed to decode \(label)")
            }
        }
        return .decoding("Failed to decode \(label)")
    }

    static func errorCategory(_ error: any Error) -> String {
        if let versaillesError = error as? VersaillesError {
            switch versaillesError {
            case .permissionDenied: return "permissionDenied"
            case .missingCapability: return "missingCapability"
            case .providerUnavailable: return "providerUnavailable"
            case .network: return "network"
            case .http: return "http"
            case .decoding: return "decoding"
            case .timeout: return "timeout"
            case .cancelled: return "cancelled"
            case .unsupported: return "unsupported"
            case .invalidInput: return "invalidInput"
            case .system: return "system"
            case .elementNotFound: return "elementNotFound"
            }
        }
        if error is DecodingError {
            return "decoding"
        }
        return "error"
    }
}

// MARK: - Defense-in-depth Secret Heuristics

enum SecretHeuristics {
    /// Substrings matched against normalized keys (lowercased, `-`, `_`, `.` removed).
    private static let forbiddenKeySubstrings: [String] = [
        "apikey",
        "secret",
        "token",
        "password",
        "passwd",
        "pwd",
        "authorization",
        "bearer",
        "credential",
        "privatekey",
        "cookie",
        "accesskey",
        "authheader",
    ]

    /// Known plaintext credential patterns (never echoed in errors).
    private static let knownSecretPatterns: [String] = [
        #"(?s)-----BEGIN [A-Z ]*PRIVATE KEY-----"#,
        #"(?i)\bBearer\s+[A-Za-z0-9._~+/=\-]{4,}"#,
        #"(?i)(?:[?&]|^)(?:api[_\-]?key|key|token|access[_\-]?token|secret)=[^&\s]+"#,
        #"\beyJ[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}\b"#,
        #"\b(?:sk-ant-[A-Za-z0-9_\-]{8,}|sk-or-[A-Za-z0-9_\-]{8,}|sk-proj-[A-Za-z0-9_\-]{8,}|sk-live-[A-Za-z0-9_\-]{8,}|sk_live_[A-Za-z0-9]{8,}|rk_live_[A-Za-z0-9]{8,}|sk-[A-Za-z0-9_\-]{8,}|github_pat_[A-Za-z0-9_]{8,}|gh[opusra]_[A-Za-z0-9_]{8,}|glpat-[A-Za-z0-9_\-]{8,}|hf_[A-Za-z0-9]{8,}|npm_[A-Za-z0-9]{8,}|pypi-[A-Za-z0-9_\-]{8,}|AIza[0-9A-Za-z_\-]{8,}|(?:AKIA|ASIA)[0-9A-Z]{8,}|xox[baprs]-[A-Za-z0-9\-]{8,}|gsk_[A-Za-z0-9_\-]{8,}|xai-[A-Za-z0-9_\-]{8,})\b"#,
    ]

    private static let compiledKnownPatterns: [NSRegularExpression] = knownSecretPatterns.compactMap {
        try? NSRegularExpression(pattern: $0)
    }

    private static let longHexRegex = try? NSRegularExpression(pattern: #"\b[0-9A-Fa-f]{32,}\b"#)
    private static let paddedBase64Regex = try? NSRegularExpression(pattern: #"[A-Za-z0-9+/_\-]{18,}={1,2}"#)
    private static let tokenSplitCharacters = CharacterSet(charactersIn: " \t\r\n/?&,;:\"'()[]{}<>")

    static func scan(
        _ node: StrictJSONValue,
        path: String,
        allowedSchemaKeys: Set<String>,
        exemptFromForbiddenNameCheck: Set<String>
    ) throws {
        switch node {
        case let .object(entries):
            for (index, entry) in entries.enumerated() {
                let key = entry.key
                let keyPath = allowedSchemaKeys.contains(key) ? "\(path).\(key)" : "\(path).<entry[\(index)]>"

                // Defense in depth: ALWAYS scan every key with value heuristics (even allowed keys).
                if containsSuspectedSecret(key) {
                    throw VersaillesError.invalidInput(
                        "Suspected credential material in JSON key at \(keyPath)"
                    )
                }

                // Forbidden field-name check runs on all non-exempt keys.
                if !exemptFromForbiddenNameCheck.contains(key) && isForbiddenFieldName(key) {
                    throw VersaillesError.invalidInput(
                        "Forbidden credential field name at \(keyPath)"
                    )
                }

                try scan(
                    entry.value,
                    path: keyPath,
                    allowedSchemaKeys: allowedSchemaKeys,
                    exemptFromForbiddenNameCheck: exemptFromForbiddenNameCheck
                )
            }

        case let .array(items):
            for (index, item) in items.enumerated() {
                try scan(
                    item,
                    path: "\(path)[\(index)]",
                    allowedSchemaKeys: allowedSchemaKeys,
                    exemptFromForbiddenNameCheck: exemptFromForbiddenNameCheck
                )
            }

        case let .string(string):
            if containsSuspectedSecret(string) {
                throw VersaillesError.invalidInput(
                    "Suspected credential material at \(path)"
                )
            }

        case .number, .bool, .null:
            break
        }
    }

    static func isForbiddenFieldName(_ key: String) -> Bool {
        let normalized = key
            .lowercased()
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: ".", with: "")
        return forbiddenKeySubstrings.contains(where: { normalized.contains($0) })
    }

    static func containsSuspectedSecret(_ text: String) -> Bool {
        if matchesKnownPatterns(text) {
            return true
        }
        if let decoded = text.removingPercentEncoding, decoded != text, matchesKnownPatterns(decoded) {
            return true
        }
        if matchesLongHex(text) {
            return true
        }
        if containsEncodedOrHighEntropyToken(text) {
            return true
        }
        if let decoded = text.removingPercentEncoding, decoded != text, containsEncodedOrHighEntropyToken(decoded) {
            return true
        }
        return false
    }

    private static func matchesKnownPatterns(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        for regex in compiledKnownPatterns where regex.firstMatch(in: text, range: range) != nil {
            return true
        }
        return false
    }

    private static func matchesLongHex(_ text: String) -> Bool {
        guard let regex = longHexRegex else { return false }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.firstMatch(in: text, range: range) != nil
    }

    private static func containsEncodedOrHighEntropyToken(_ text: String) -> Bool {
        let rawTokens = text.components(separatedBy: tokenSplitCharacters)
        for token in rawTokens where token.count >= 16 {
            if matchesPaddedBase64(token) {
                return true
            }
            if decodesAsBase64Secret(token) {
                return true
            }
            if isHighEntropyToken(token) {
                return true
            }
            // Also inspect hyphen/dot/underscore-delimited segments (e.g. path or option fragments).
            let subTokens = token.components(separatedBy: CharacterSet(charactersIn: "-_."))
            for sub in subTokens where sub.count >= 20 {
                if decodesAsBase64Secret(sub) || isHighEntropyToken(sub) {
                    return true
                }
            }
        }
        return false
    }

    private static func matchesPaddedBase64(_ token: String) -> Bool {
        guard let regex = paddedBase64Regex else { return false }
        let range = NSRange(token.startIndex..<token.endIndex, in: token)
        return regex.firstMatch(in: token, range: range) != nil
    }

    private static func decodesAsBase64Secret(_ token: String) -> Bool {
        guard token.count >= 16 else { return false }
        let allowedBase64 = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=_-")
        guard token.unicodeScalars.allSatisfy({ allowedBase64.contains($0) }) else { return false }

        // Normalize base64url -> standard base64 and pad to multiple of 4.
        var standard = token
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = standard.count % 4
        if remainder == 1 { return false }
        if remainder > 0 {
            standard += String(repeating: "=", count: 4 - remainder)
        }
        guard let decodedData = Data(base64Encoded: standard),
              let decodedString = String(data: decodedData, encoding: .utf8),
              !decodedString.isEmpty else {
            return false
        }
        return matchesKnownPatterns(decodedString) || matchesLongHex(decodedString)
    }

    private static func isHighEntropyToken(_ token: String) -> Bool {
        guard token.count >= 20 else { return false }

        var hasLower = false
        var hasUpper = false
        var hasDigit = false
        var hasBase64Symbol = false
        for scalar in token.unicodeScalars {
            switch scalar.value {
            case 0x61...0x7A: hasLower = true
            case 0x41...0x5A: hasUpper = true
            case 0x30...0x39: hasDigit = true
            case 0x2B, 0x2F, 0x3D: hasBase64Symbol = true // '+', '/', '='
            default: break
            }
        }

        let classCount = (hasLower ? 1 : 0) + (hasUpper ? 1 : 0) + (hasDigit ? 1 : 0) + (hasBase64Symbol ? 1 : 0)
        let entropy = shannonEntropy(token)

        if hasBase64Symbol && token.count >= 20 && entropy >= 3.5 {
            return true
        }
        if classCount >= 3 && token.count >= 20 && entropy >= 3.6 {
            return true
        }
        if hasDigit && (hasLower || hasUpper) && token.count >= 24 && entropy >= 3.5 {
            return true
        }
        if !token.contains("-") && !token.contains(".") && !token.contains("_") && token.count >= 32 && entropy >= 3.6 {
            return true
        }
        return false
    }

    private static func shannonEntropy(_ text: String) -> Double {
        let count = Double(text.utf8.count)
        guard count > 0 else { return 0 }
        var frequencies: [UInt8: Int] = [:]
        for byte in text.utf8 {
            frequencies[byte, default: 0] += 1
        }
        var entropy = 0.0
        for freq in frequencies.values {
            let p = Double(freq) / count
            entropy -= p * log2(p)
        }
        return entropy
    }
}

// MARK: - Portable Default Directory (Application Support on Darwin, XDG on Linux)

/// Resolves the default Versailles data directory per platform.
///
/// - Linux: `$XDG_CONFIG_HOME/versailles/` when `XDG_CONFIG_HOME` is a
///   non-empty absolute path, otherwise `~/.config/versailles/` (per the
///   XDG Base Directory spec, a relative value is ignored).
/// - Darwin (and any non-Linux OS): `.applicationSupportDirectory` with the
///   historical `~/Library/Application Support` fallback.
///
/// Inputs are injectable so every OS branch is testable on any host.
enum PortableStorageDirectory {
    static func versaillesDirectory(
        environment: [String: String],
        homeDirectory: URL,
        isLinux: Bool,
        applicationSupportDirectory: URL?
    ) -> URL {
        if isLinux {
            let base: URL
            if let xdg = environment["XDG_CONFIG_HOME"], xdg.hasPrefix("/") {
                base = URL(fileURLWithPath: xdg, isDirectory: true)
            } else {
                base = homeDirectory.appendingPathComponent(".config", isDirectory: true)
            }
            return base.appendingPathComponent("versailles", isDirectory: true)
        }
        let base = applicationSupportDirectory
            ?? homeDirectory.appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("Versailles", isDirectory: true)
    }

    /// Platform default, resolved from the real process environment.
    static var defaultVersaillesDirectory: URL {
        #if os(Linux)
            versaillesDirectory(
                environment: ProcessInfo.processInfo.environment,
                homeDirectory: FileManager.default.homeDirectoryForCurrentUser,
                isLinux: true,
                applicationSupportDirectory: nil
            )
        #else
            versaillesDirectory(
                environment: ProcessInfo.processInfo.environment,
                homeDirectory: FileManager.default.homeDirectoryForCurrentUser,
                isLinux: false,
                applicationSupportDirectory: FileManager.default
                    .urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            )
        #endif
    }
}

// MARK: - Secure Atomic Storage (0700 dir + owner check + 0600 file)

enum SecureFileStorage {
    static func writeAtomically(_ data: Data, to fileURL: URL, errorLabel: String) throws {
        let fileManager = FileManager.default
        let directory = fileURL.deletingLastPathComponent()

        if fileManager.fileExists(atPath: directory.path) {
            let attrs = try fileManager.attributesOfItem(atPath: directory.path)
            if let fileType = attrs[.type] as? FileAttributeType {
                guard fileType != .typeSymbolicLink else {
                    throw VersaillesError.invalidInput("\(errorLabel) directory must not be a symbolic link")
                }
                guard fileType == .typeDirectory else {
                    throw VersaillesError.invalidInput("\(errorLabel) parent path is not a directory")
                }
            }
            try verifyOwnedByCurrentUser(attrs, errorLabel: "\(errorLabel) directory")
            let mode = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
            if (mode & 0o777) != 0o700 {
                try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            }
        } else {
            try fileManager.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            // Re-apply explicitly in case process umask affected directory mode.
            try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        }

        if fileManager.fileExists(atPath: fileURL.path) {
            let existingAttrs = try fileManager.attributesOfItem(atPath: fileURL.path)
            if let fileType = existingAttrs[.type] as? FileAttributeType, fileType == .typeSymbolicLink {
                throw VersaillesError.invalidInput("\(errorLabel) file must not be a symbolic link")
            }
            try verifyOwnedByCurrentUser(existingAttrs, errorLabel: "\(errorLabel) file")
        }

        let tempURL = directory.appendingPathComponent(".\(fileURL.lastPathComponent).\(UUID().uuidString).tmp")
        defer {
            if fileManager.fileExists(atPath: tempURL.path) {
                try? fileManager.removeItem(at: tempURL)
            }
        }

        guard fileManager.createFile(
            atPath: tempURL.path,
            contents: data,
            attributes: [.posixPermissions: 0o600]
        ) else {
            throw VersaillesError.invalidInput("Failed to create temporary \(errorLabel) file")
        }
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tempURL.path)

        // Portable atomic replacement: rename(2) over the destination.
        // FileManager.replaceItemAt is absent/unreliable in
        // swift-corelibs-foundation, and remove+move would open a window
        // where the destination does not exist.
        try Self.renameAtomically(tempURL, to: fileURL, errorLabel: errorLabel)
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    /// Atomically replaces `destination` with `source` via rename(2) in the
    /// same directory. Throws on failure; never falls back to a non-atomic
    /// write. POSIX symbols (geteuid/rename/errno) come from Foundation's
    /// re-export of the platform C library (Darwin on macOS, Glibc on
    /// Linux); scripts/check-portable.sh forbids importing Glibc/Darwin
    /// directly in portable targets.
    static func renameAtomically(_ source: URL, to destination: URL, errorLabel: String) throws {
        let result = source.path.withCString { oldPath in
            destination.path.withCString { newPath in
                rename(oldPath, newPath)
            }
        }
        guard result == 0 else {
            throw VersaillesError.system(operation: "\(errorLabel).atomicWrite", code: errno)
        }
    }

    static func verifyOwnedByCurrentUser(_ attrs: [FileAttributeKey: Any], errorLabel: String) throws {
        // Compare against the effective UID, not a user name:
        // ProcessInfo.userName availability/semantics differ in
        // swift-corelibs-foundation on Linux.
        if let ownerID = attrs[.ownerAccountID] as? NSNumber {
            guard ownerID.uint32Value == geteuid() else {
                throw VersaillesError.invalidInput("\(errorLabel) is not owned by the current user")
            }
            return
        }
        if let ownerName = attrs[.ownerAccountName] as? String {
            guard ownerName == ProcessInfo.processInfo.userName else {
                throw VersaillesError.permissionDenied(.accessibility)
            }
        }
    }
}

// MARK: - ConfigurationValidator

/// Validates `ProvidersConfiguration` entries and raw JSON documents using a closed strict schema
/// plus defense-in-depth secret heuristics. Error messages cite only field paths and violated rules,
/// never raw values or unknown keys.
public enum ConfigurationValidator: Sendable {
    static let rootAllowedKeys: Set<String> = ["version", "providers"]
    static let providerAllowedKeys: Set<String> = [
        "id", "type", "displayName", "capabilities", "priority", "enabled",
        "baseURL", "model", "secretRef", "limits", "options",
    ]
    static let limitsAllowedKeys: Set<String> = [
        "maxQuestions", "contextTokens", "maxOutputTokens", "timeoutSeconds",
    ]
    static let allowedOptionKeys: Set<String> = [
        "httpReferer",
        "xTitle",
        "localServer",
        "apiVersion",
        "preset",
        "deepSeekEffort",
        "includeStreamUsage",
        "voice",
        "responseFormat",
        "sampleRate",
        "locales",
    ]
    static let allSchemaKeys: Set<String> = rootAllowedKeys
        .union(providerAllowedKeys)
        .union(limitsAllowedKeys)
        .union(allowedOptionKeys)

    private static let exemptFromForbiddenNameCheck: Set<String> = [
        "secretRef",
        "contextTokens",
        "maxOutputTokens",
    ]

    private static let identifierRegex = try? NSRegularExpression(pattern: #"^[a-z0-9][a-z0-9._-]{0,63}$"#)
    private static let modelRegex = try? NSRegularExpression(pattern: #"^[A-Za-z0-9][A-Za-z0-9._:/@+\-]{0,127}$"#)
    private static let geminiModelSegmentRegex = try? NSRegularExpression(pattern: #"^[A-Za-z0-9][A-Za-z0-9._:\-]{0,127}$"#)
    private static let displayNameRegex = try? NSRegularExpression(pattern: #"^[A-Za-z0-9À-ÖØ-öø-ÿ][A-Za-z0-9À-ÖØ-öø-ÿ ._()\-+/]{0,63}$"#)
    private static let optionIdentifierRegex = try? NSRegularExpression(pattern: #"^[a-z0-9][a-z0-9._-]{0,31}$"#)
    private static let apiVersionRegex = try? NSRegularExpression(pattern: #"^[A-Za-z0-9._\-]{1,32}$"#)
    private static let sampleRateRegex = try? NSRegularExpression(pattern: #"^[0-9]{4,6}$"#)
    private static let localesRegex = try? NSRegularExpression(
        pattern: #"^[A-Za-z]{2,3}(-[A-Za-z0-9]{2,8})*(,[A-Za-z]{2,3}(-[A-Za-z0-9]{2,8})*)*$"#
    )

    static func matches(_ regex: NSRegularExpression?, _ text: String) -> Bool {
        guard let regex else { return false }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.firstMatch(in: text, range: range) != nil
    }

    /// True when `value` matches the closed identifier format `^[a-z0-9][a-z0-9._-]{0,63}$`.
    public static func isValidIdentifier(_ value: String) -> Bool {
        matches(identifierRegex, value) && !SecretHeuristics.containsSuspectedSecret(value)
    }

    /// True when `ref` matches the closed identifier format or is one of the frozen
    /// `EnvironmentSecretStore` contract references (`provider.*.apiKey`).
    ///
    /// User-added compatible providers get generated references of the form
    /// `provider.<provider-id>.apiKey`; those are accepted too because the id segment
    /// itself must satisfy the closed lowercase identifier format. This only widens
    /// the naming rule — the secret-like-material scan above still runs first.
    public static func isValidSecretRef(_ ref: SecretRef) -> Bool {
        if SecretHeuristics.containsSuspectedSecret(ref.name) {
            return false
        }
        if matches(identifierRegex, ref.name) {
            return true
        }
        if matches(generatedSecretRefRegex, ref.name) {
            return true
        }
        return EnvironmentSecretStore.environmentVariable(for: ref) != nil
    }

    /// `provider.<id>.apiKey` references generated for user-added compatible providers
    /// (the `<id>` segment is a closed lowercase identifier, total length at most 63).
    private static let generatedSecretRefRegex = try? NSRegularExpression(
        pattern: #"^provider\.[a-z0-9][a-z0-9._-]{0,46}\.apiKey$"#
    )

    /// True when `host` (lowercased) is an exact allowed loopback address.
    static func isLoopbackHost(_ host: String) -> Bool {
        let lower = host.lowercased()
        return lower == "localhost" || lower == "localhost." || lower == "127.0.0.1" || lower == "::1" || lower == "[::1]"
    }

    /// Scans raw JSON data for duplicate keys, suspected plaintext secrets (in both keys and values),
    /// and unknown schema keys. Never echoes offending values or unknown keys.
    public static func rejectPlaintextSecrets(in data: Data) throws {
        let root = try StrictJSONParser.parse(data)
        try SecretHeuristics.scan(
            root,
            path: "$",
            allowedSchemaKeys: allSchemaKeys,
            exemptFromForbiddenNameCheck: exemptFromForbiddenNameCheck
        )
    }

    /// Checks strict JSON structure, rejecting duplicate keys, unknown keys at every level,
    /// and suspected secrets in both keys and values.
    static func validateStrictJSON(_ root: StrictJSONValue) throws {
        try SecretHeuristics.scan(
            root,
            path: "$",
            allowedSchemaKeys: allSchemaKeys,
            exemptFromForbiddenNameCheck: exemptFromForbiddenNameCheck
        )

        guard case let .object(rootEntries) = root else {
            throw VersaillesError.decoding("Expected JSON object at $")
        }
        for (key, value) in rootEntries {
            guard rootAllowedKeys.contains(key) else {
                throw VersaillesError.invalidInput("Unknown JSON key at $")
            }
            if key == "providers", case let .array(providers) = value {
                for (index, item) in providers.enumerated() {
                    let path = "$.providers[\(index)]"
                    guard case let .object(providerEntries) = item else {
                        throw VersaillesError.decoding("Expected JSON object at \(path)")
                    }
                    for (pKey, pValue) in providerEntries {
                        guard providerAllowedKeys.contains(pKey) else {
                            throw VersaillesError.invalidInput("Unknown JSON key at \(path)")
                        }
                        if pKey == "limits", case let .object(limitEntries) = pValue {
                            for (lKey, _) in limitEntries where !limitsAllowedKeys.contains(lKey) {
                                throw VersaillesError.invalidInput("Unknown JSON key at \(path).limits")
                            }
                        }
                        if pKey == "options", case let .object(optionEntries) = pValue {
                            for (oKey, _) in optionEntries where !allowedOptionKeys.contains(oKey) {
                                throw VersaillesError.invalidInput("Unknown option key at \(path).options")
                            }
                        }
                    }
                }
            }
            if key == "version", case let .number(numberText) = value, let versionInt = Int(numberText),
               versionInt != ProvidersConfiguration.currentVersion {
                throw VersaillesError.unsupported(
                    "Unsupported providers configuration version \(versionInt); expected version \(ProvidersConfiguration.currentVersion)"
                )
            }
        }
    }

    /// Validates an entire `ProvidersConfiguration` value. Never echoes field values.
    public static func validate(_ configuration: ProvidersConfiguration) throws {
        guard configuration.version == ProvidersConfiguration.currentVersion else {
            throw VersaillesError.unsupported(
                "Unsupported providers configuration version \(configuration.version); expected version \(ProvidersConfiguration.currentVersion)"
            )
        }

        var seenKeys: Set<String> = []
        for (index, entry) in configuration.providers.enumerated() {
            let path = "providers[\(index)]"
            if let error = validate(entry, path: path) {
                throw VersaillesError.invalidInput(error)
            }
            let key = "\(entry.effectiveKind.rawValue):\(entry.id.rawValue)"
            guard seenKeys.insert(key).inserted else {
                throw VersaillesError.invalidInput("Duplicate provider at \(path)")
            }
        }
    }

    /// Validates a single provider entry, returning a non-echoing path-scoped error or `nil` when valid.
    public static func validate(_ entry: ConfiguredProvider) -> String? {
        validate(entry, path: "provider")
    }

    /// Validates a single provider entry with an explicit field path prefix (e.g. `providers[2]`).
    public static func validate(_ entry: ConfiguredProvider, path: String) -> String? {
        if !isValidIdentifier(entry.id.rawValue) {
            return "\(path).id must match ^[a-z0-9][a-z0-9._-]{0,63}$ and contain no secret-like material"
        }

        if !matches(modelRegex, entry.model) ||
            entry.model.contains("..") ||
            entry.model.contains("//") ||
            entry.model.hasSuffix("/") ||
            SecretHeuristics.containsSuspectedSecret(entry.model) {
            return "\(path).model must match closed model format (no spaces, max 128 chars, no secret-like material)"
        }

        if entry.type == .gemini {
            let modelName = entry.model.hasPrefix("models/")
                ? String(entry.model.dropFirst("models/".count))
                : entry.model
            if !matches(geminiModelSegmentRegex, modelName) || modelName.contains("..") {
                return "\(path).model must be a single valid Gemini model segment"
            }
        }

        if let displayName = entry.displayName {
            if !matches(displayNameRegex, displayName) || SecretHeuristics.containsSuspectedSecret(displayName) {
                return "\(path).displayName violates closed label format"
            }
        }

        if let secretRef = entry.secretRef {
            if !isValidSecretRef(secretRef) {
                return "\(path).secretRef must match ^[a-z0-9][a-z0-9._-]{0,63}$ (or a contract EnvironmentSecretStore ref) and contain no secret-like material"
            }
        }

        if let issue = ChatGPTSubscriptionSupport.validate(entry, path: path) {
            return issue
        }
        if let issue = ClaudeCodeSubscriptionSupport.validate(entry, path: path) {
            return issue
        }

        if entry.type == .doubaoTTS {
            let preset = ConfiguredProvider.doubaoTTS()
            guard entry.id == preset.id, entry.secretRef == preset.secretRef, entry.baseURL == nil,
                  entry.capabilities == preset.capabilities, entry.model == DoubaoTTS.resource,
                  entry.options["voice"]?.isEmpty == false else {
                return "Invalid Doubao TTS configuration"
            }
        }
        if entry.type == .doubaoASR {
            let preset = ConfiguredProvider.doubaoASR()
            guard entry.id == preset.id, entry.secretRef == preset.secretRef, entry.baseURL == nil,
                  entry.capabilities == preset.capabilities, DoubaoASR.resources.contains(entry.model) else {
                return "Invalid Doubao ASR configuration"
            }
        }
        if entry.isModelBestPreset {
            guard entry.baseURL?.absoluteString == ProvidersConfiguration.modelBestEndpoint,
                  entry.options["deepSeekEffort"] == nil,
                  entry.capabilities.contains(.imageInput) == ConfiguredProvider.modelBestSupportsImages(entry.model) else {
                return "Invalid ModelBest preset"
            }
        } else if entry.options["preset"] != nil || entry.options["deepSeekEffort"] != nil {
            guard entry.isDeepSeekPreset, entry.baseURL?.absoluteString == ProvidersConfiguration.deepSeekEndpoint else {
                return "Invalid DeepSeek preset endpoint"
            }
        }
        for (optionKey, optionValue) in entry.options.sorted(by: { $0.key < $1.key }) {
            guard allowedOptionKeys.contains(optionKey) else {
                return "\(path).options contains an unknown option key"
            }
            if let optionIssue = validateOption(key: optionKey, value: optionValue, path: "\(path).options.\(optionKey)") {
                return optionIssue
            }
        }

        if let baseURL = entry.baseURL {
            if let urlIssue = validateBaseURL(baseURL, for: entry.type, path: "\(path).baseURL") {
                return urlIssue
            }
        } else if entry.type == .openAICompatible {
            return "\(path).baseURL is required for openAICompatible providers"
        }

        if let limits = entry.limits {
            if let maxQuestions = limits.maxQuestions, maxQuestions <= 0 {
                return "\(path).limits.maxQuestions must be positive"
            }
            if let contextTokens = limits.contextTokens, contextTokens <= 0 {
                return "\(path).limits.contextTokens must be positive"
            }
            if let maxOutputTokens = limits.maxOutputTokens, maxOutputTokens <= 0 {
                return "\(path).limits.maxOutputTokens must be positive"
            }
            if let timeoutSeconds = limits.timeoutSeconds, (!timeoutSeconds.isFinite || timeoutSeconds <= 0) {
                return "\(path).limits.timeoutSeconds must be finite and positive"
            }
        }

        return nil
    }

    private static func validateOption(key: String, value: String, path: String) -> String? {
        if SecretHeuristics.containsSuspectedSecret(value) {
            return "\(path) appears to contain secret-like material"
        }
        switch key {
        case "httpReferer":
            guard let url = URL(string: value),
                  validateBaseURL(url, for: .gemini, path: path) == nil else {
                return "\(path) must be an HTTPS URL without userinfo, query, or fragment"
            }
            return nil
        case "xTitle":
            guard matches(displayNameRegex, value) else {
                return "\(path) violates closed label format"
            }
            return nil
        case "localServer":
            guard value == "ollama" || value == "lmstudio" else {
                return "\(path) must be 'ollama' or 'lmstudio'"
            }
            return nil
        case "apiVersion":
            guard matches(apiVersionRegex, value) else {
                return "\(path) violates closed apiVersion format"
            }
            return nil
        case "preset":
            return ["deepseek", "modelbest"].contains(value) ? nil : "Invalid provider preset"
        case "deepSeekEffort":
            return ["none", "low", "high", "max"].contains(value) ? nil : "Invalid DeepSeek reasoning effort"
        case "includeStreamUsage":
            guard value == "true" || value == "false" else {
                return "\(path) must be 'true' or 'false'"
            }
            return nil
        case "voice", "responseFormat":
            guard matches(optionIdentifierRegex, value) else {
                return "\(path) violates closed identifier format"
            }
            return nil
        case "sampleRate":
            guard matches(sampleRateRegex, value), let rate = Int(value), (8_000...192_000).contains(rate) else {
                return "\(path) must be an integer sample rate between 8000 and 192000"
            }
            return nil
        case "locales":
            guard value.count <= 128, matches(localesRegex, value) else {
                return "\(path) must be a comma-separated list of BCP-47 locale tags"
            }
            return nil
        default:
            return "\(path) is not an allowed option key"
        }
    }

    /// Maximum allowed length (in UTF-8 bytes) for a provider `baseURL` path.
    ///
    /// Custom proxy and self-hosted gateway paths are inherent to the BYOK schema and remain
    /// open rather than enumerated; this cap bounds path size alongside normalization,
    /// structural checks (no `..`, query, fragment, or userinfo), and `SecretHeuristics`.
    public static let maxBaseURLPathLength = 256

    /// Validates a provider base URL against HTTPS-only policy (allowing HTTP only on loopback
    /// `localhost`, `localhost.`, `127.0.0.1`, or `::1` for local OpenAI-compatible servers).
    ///
    /// Note: the URL path remains open because custom proxies and gateways require arbitrary
    /// prefixes — an explicit, inherent exception to the closed-field schema. It is still
    /// normalized and bounded by: no `..` traversal segments, no query/fragment, no userinfo,
    /// valid percent-encoding, `maxBaseURLPathLength`, and `SecretHeuristics`.
    public static func validateBaseURL(_ url: URL, for type: ConfiguredProviderType) -> String? {
        validateBaseURL(url, for: type, path: "baseURL")
    }

    /// Normalizes a valid provider `baseURL` by lowercasing scheme/host, collapsing redundant
    /// `.` segments and duplicate `/` separators, and removing a trailing `/` from non-root paths.
    /// Returns `nil` when the URL is malformed, uses an IPv6 zone identifier, contains invalid or
    /// double percent-encoding, or contains decoded path segments starting with `..`.
    public static func normalizeBaseURL(_ url: URL) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(), !scheme.isEmpty,
              let host = components.host?.lowercased(), !host.isEmpty else {
            return nil
        }
        guard !hasIPv6ZoneIdentifier(in: url.absoluteString, host: host, percentEncodedHost: components.percentEncodedHost) else {
            return nil
        }

        let encodedPath = components.percentEncodedPath
        guard hasValidPercentEncoding(encodedPath),
              !hasDoublePercentEncoding(encodedPath),
              let decodedPath = encodedPath.removingPercentEncoding else {
            return nil
        }
        guard !hasParentTraversalSegment(in: encodedPath),
              !hasParentTraversalSegment(in: decodedPath) else {
            return nil
        }

        components.scheme = scheme
        components.host = host

        if encodedPath.isEmpty {
            components.percentEncodedPath = ""
        } else {
            let segments = encodedPath
                .split(separator: "/", omittingEmptySubsequences: true)
                .filter { $0 != "." }
            if segments.isEmpty {
                components.percentEncodedPath = "/"
            } else {
                components.percentEncodedPath = "/" + segments.joined(separator: "/")
            }
        }
        // OpenCode's addresses have no capitals, and one typed with them would be no address of its own.
        if host == SharedKeyService.openCode.host { components.percentEncodedPath = components.percentEncodedPath.lowercased() }
        return components.url
    }

    static func hasValidPercentEncoding(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        var index = 0
        while index < bytes.count {
            if bytes[index] == 0x25 { // '%'
                guard index + 2 < bytes.count,
                      isASCIIHexDigit(bytes[index + 1]),
                      isASCIIHexDigit(bytes[index + 2]) else {
                    return false
                }
                index += 3
            } else {
                index += 1
            }
        }
        return text.removingPercentEncoding != nil
    }

    /// Rejects double percent-encoding: any `%25` followed by two ASCII hex digits.
    static func hasDoublePercentEncoding(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        guard bytes.count >= 5 else { return false }
        for index in 0...(bytes.count - 5) {
            if bytes[index] == 0x25, // '%'
               bytes[index + 1] == 0x32, // '2'
               bytes[index + 2] == 0x35, // '5'
               isASCIIHexDigit(bytes[index + 3]),
               isASCIIHexDigit(bytes[index + 4]) {
                return true
            }
        }
        return false
    }

    /// Rejects IPv6 zone identifiers (`%25` or `%` inside bracketed IPv6 hosts) in any scheme.
    static func hasIPv6ZoneIdentifier(in raw: String, host: String, percentEncodedHost: String?) -> Bool {
        if host.contains("%") {
            return true
        }
        if let encodedHost = percentEncodedHost,
           encodedHost.contains("%25") || (encodedHost.contains("[") && encodedHost.contains("%")) {
            return true
        }
        if let schemeEnd = raw.range(of: "://")?.upperBound {
            let afterScheme = raw[schemeEnd...]
            let authority = afterScheme.prefix { $0 != "/" && $0 != "?" && $0 != "#" }
            if let open = authority.firstIndex(of: "["),
               let close = authority[open...].firstIndex(of: "]"),
               authority[open...close].contains("%") {
                return true
            }
        }
        return false
    }

    private static func isASCIIHexDigit(_ byte: UInt8) -> Bool {
        (0x30...0x39).contains(byte) || (0x41...0x46).contains(byte) || (0x61...0x66).contains(byte)
    }

    static func hasParentTraversalSegment(in path: String) -> Bool {
        path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).contains { $0.hasPrefix("..") }
    }

    static func validateBaseURL(_ url: URL, for type: ConfiguredProviderType, path: String) -> String? {
        let raw = url.absoluteString
        if raw.contains(where: \.isWhitespace) || raw.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
            return "\(path) must not contain whitespace or control characters"
        }
        if raw.contains("?") || raw.contains("#") {
            return "\(path) must not contain query parameters or fragments"
        }

        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return "\(path) is not a valid URL"
        }
        guard let scheme = components.scheme?.lowercased(), !scheme.isEmpty else {
            return "\(path) must include a URL scheme"
        }
        guard let host = components.host?.lowercased(), !host.isEmpty else {
            return "\(path) must include a host"
        }
        if let port = components.port, !(1...65535).contains(port) {
            return "\(path) port must be between 1 and 65535"
        }
        if hasIPv6ZoneIdentifier(in: raw, host: host, percentEncodedHost: components.percentEncodedHost) {
            return "\(path) must not contain an IPv6 zone identifier"
        }
        if components.user != nil || components.password != nil ||
            components.percentEncodedUser != nil || components.percentEncodedPassword != nil {
            return "\(path) must not contain embedded userinfo"
        }
        if components.query != nil || components.fragment != nil {
            return "\(path) must not contain query parameters or fragments"
        }

        let encodedPath = components.percentEncodedPath
        if encodedPath.utf8.count > maxBaseURLPathLength {
            return "\(path) path exceeds maximum length of \(maxBaseURLPathLength) bytes"
        }
        guard hasValidPercentEncoding(encodedPath),
              let decodedPath = encodedPath.removingPercentEncoding else {
            return "\(path) path contains invalid percent-encoding"
        }
        if hasDoublePercentEncoding(encodedPath) {
            return "\(path) path must not contain double percent-encoding"
        }

        // Reject percent-encoded query/fragment delimiters, NUL, and backslashes inside the path.
        let encodedPathUpper = encodedPath.uppercased()
        if encodedPathUpper.contains("%3F") || encodedPathUpper.contains("%23") ||
            encodedPathUpper.contains("%26") || encodedPathUpper.contains("%3D") ||
            encodedPathUpper.contains("%00") || encodedPathUpper.contains("%5C") ||
            decodedPath.contains("\\") {
            return "\(path) path must not contain encoded query, fragment, NUL, or backslash characters"
        }

        // Reject segments that start with `..` (including `..;` and percent-encoded forms) before normalizing.
        if hasParentTraversalSegment(in: encodedPath) || hasParentTraversalSegment(in: decodedPath) {
            return "\(path) path must not contain segments starting with '..'"
        }

        guard let normalized = normalizeBaseURL(url) else {
            return "\(path) could not be normalized"
        }

        // Scan raw, decoded, and normalized paths for secret-like tokens (base64, hex, high-entropy, known prefixes).
        if SecretHeuristics.containsSuspectedSecret(encodedPath) ||
            SecretHeuristics.containsSuspectedSecret(decodedPath) ||
            SecretHeuristics.containsSuspectedSecret(components.path) ||
            SecretHeuristics.containsSuspectedSecret(normalized.path) {
            return "\(path) path appears to contain secret-like material"
        }

        if scheme == "https" {
            return nil
        }

        if scheme == "http" {
            if type == .openAICompatible && isLoopbackHost(host) {
                return nil
            }
            return "\(path) HTTP is only allowed on loopback hosts (localhost, 127.0.0.1, ::1) for openAICompatible providers"
        }

        return "\(path) scheme is unsupported; expected https"
    }
}

// MARK: - ConfigurationStore

/// Persists and loads `ProvidersConfiguration` from an injected file path using atomic `0600` writes.
public struct ConfigurationStore: Sendable {
    /// Default configuration path (`~/Library/Application Support/Versailles/providers.json`
    /// on macOS; `$XDG_CONFIG_HOME/versailles/providers.json` or
    /// `~/.config/versailles/providers.json` on Linux).
    public static var defaultURL: URL {
        PortableStorageDirectory.defaultVersaillesDirectory
            .appendingPathComponent("providers.json", isDirectory: false)
    }

    public let fileURL: URL

    public init(fileURL: URL = defaultURL) {
        self.fileURL = fileURL
    }

    /// Reads, scans for plaintext secrets, strictly decodes, and validates `ProvidersConfiguration`.
    public func load() throws -> ProvidersConfiguration {
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            throw VersaillesError.decoding("Failed to read providers configuration")
        }
        return try Self.decode(data)
    }

    /// Strictly decodes and validates raw JSON configuration data (usable without filesystem I/O).
    public static func decode(_ data: Data) throws -> ProvidersConfiguration {
        let root = try StrictJSONParser.parse(data)
        try ConfigurationValidator.validateStrictJSON(root)

        let configuration: ProvidersConfiguration
        do {
            configuration = try JSONDecoder().decode(ProvidersConfiguration.self, from: data)
        } catch {
            throw StrictDecoding.wrapDecodingError(
                error,
                allowedKeys: ConfigurationValidator.allSchemaKeys,
                label: "providers configuration"
            )
        }
        try ConfigurationValidator.validate(configuration)
        return normalizeBaseURLs(in: configuration)
    }

    /// Validates, normalizes base URLs, encodes, re-validates the encoded JSON, and atomically writes
    /// `ProvidersConfiguration` with POSIX mode `0600` inside a `0700` user-owned directory.
    /// Writes nothing if validation fails.
    public func save(_ configuration: ProvidersConfiguration) throws {
        try ConfigurationValidator.validate(configuration)
        let normalized = Self.normalizeBaseURLs(in: configuration)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(normalized)

        // Defense in depth: verify the exact bytes to be written pass strict decoding and secret scans.
        _ = try Self.decode(data)

        try SecureFileStorage.writeAtomically(data, to: fileURL, errorLabel: "providers configuration")
    }

    private static func normalizeBaseURLs(in configuration: ProvidersConfiguration) -> ProvidersConfiguration {
        var copy = configuration
        for index in copy.providers.indices {
            if let url = copy.providers[index].baseURL,
               let normalized = ConfigurationValidator.normalizeBaseURL(url) {
                copy.providers[index].baseURL = normalized
            }
        }
        return copy
    }

    /// Returns the loaded configuration if the file exists, or `nil` when missing.
    public func loadIfPresent() throws -> ProvidersConfiguration? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return nil
        }
        return try load()
    }
}
