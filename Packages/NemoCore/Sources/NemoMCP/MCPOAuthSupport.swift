import CryptoKit
import Foundation

/// Everything that can go wrong while signing in to an MCP server.
public enum MCPAuthError: LocalizedError, Sendable, Equatable {
    case insecureURL(URL)
    case invalidResponse
    case discoveryFailed(String)
    case needsClientID
    case registrationFailed(String)
    case tokenRequestFailed(String)
    case callbackInvalid(String)
    case denied(String)
    case timedOut
    case browserUnavailable
    case notRequired
    /// The refresh token was refused: the user has to sign in again.
    case sessionExpired

    public var errorDescription: String? {
        switch self {
        case .insecureURL(let url):
            "Nemo won't sign in over an insecure or untrusted address (\(url.host ?? "unknown host"))."
        case .invalidResponse:
            "The server sent a response Nemo couldn't read."
        case .discoveryFailed(let detail):
            "Couldn't find this server's sign-in settings. \(detail)"
        case .needsClientID:
            "This server doesn't allow automatic registration. Enter the client ID (and secret) from your own app in the connector's settings, then sign in again."
        case .registrationFailed(let detail):
            "The server refused Nemo's registration. \(detail)"
        case .tokenRequestFailed(let detail):
            "Signing in failed. \(detail)"
        case .callbackInvalid(let detail):
            "The sign-in response wasn't valid. \(detail)"
        case .denied(let detail):
            "Sign-in was declined. \(detail)"
        case .timedOut:
            "Sign-in timed out. Try again."
        case .browserUnavailable:
            "Nemo couldn't open your browser."
        case .notRequired:
            "This server didn't ask for a sign-in."
        case .sessionExpired:
            "The sign-in expired. Sign in again."
        }
    }
}

/// Thrown by the HTTP transport when the server wants a sign-in Nemo doesn't have (or no longer has).
public struct MCPAuthRequired: LocalizedError, Sendable, Equatable {
    public var challenge: WWWAuthenticate?
    public var message: String

    public init(challenge: WWWAuthenticate? = nil, message: String = "Sign-in required.") {
        self.challenge = challenge
        self.message = message
    }

    public var errorDescription: String? { message }
}

/// A parsed `WWW-Authenticate: Bearer …` challenge (RFC 6750, RFC 9728).
public struct WWWAuthenticate: Sendable, Equatable {
    public var parameters: [String: String]

    public init(parameters: [String: String] = [:]) { self.parameters = parameters }

    public var resourceMetadata: URL? { parameters["resource_metadata"].flatMap(URL.init(string:)) }
    public var scope: String? { parameters["scope"].flatMap { $0.isEmpty ? nil : $0 } }
    public var error: String? { parameters["error"] }
    public var realm: String? { parameters["realm"] }

    /// The first Bearer challenge in a header value, or nil when there is none. A header can carry
    /// several challenges for different schemes, so the scan stops at the next scheme.
    public static func parse(_ header: String) -> WWWAuthenticate? {
        var scanner = Scanner(header)
        var params: [String: String] = [:]
        var inBearer = false
        var found = false
        while let token = scanner.token() {
            if scanner.peek() == "=" {
                scanner.advance()
                let value = scanner.value()
                if inBearer, params[token.lowercased()] == nil { params[token.lowercased()] = value }
            } else if token.lowercased() == "bearer" {
                if found { break }
                inBearer = true
                found = true
            } else if inBearer {
                // Another scheme (or a token68 blob) starts here: this challenge is over.
                break
            }
            scanner.skipSeparators()
        }
        return found ? WWWAuthenticate(parameters: params) : nil
    }

    private struct Scanner {
        private let chars: [Character]
        private var index = 0

        init(_ text: String) { chars = Array(text) }

        mutating func skipSeparators() {
            while index < chars.count, chars[index] == "," || chars[index].isWhitespace { index += 1 }
        }

        func peek() -> Character? { index < chars.count ? chars[index] : nil }
        mutating func advance() { index += 1 }

        mutating func token() -> String? {
            skipSeparators()
            let start = index
            while index < chars.count, !chars[index].isWhitespace, chars[index] != ",", chars[index] != "=" { index += 1 }
            return index > start ? String(chars[start..<index]) : nil
        }

        mutating func value() -> String {
            if peek() == "\"" {
                index += 1
                var result = ""
                while index < chars.count, chars[index] != "\"" {
                    if chars[index] == "\\", index + 1 < chars.count { index += 1 }
                    result.append(chars[index])
                    index += 1
                }
                index += 1
                return result
            }
            let start = index
            while index < chars.count, chars[index] != ",", !chars[index].isWhitespace { index += 1 }
            return String(chars[start..<index])
        }
    }
}

/// Proof Key for Code Exchange (RFC 7636), S256 only.
public struct PKCE: Sendable, Equatable {
    public var verifier: String
    public var challenge: String
    public static let method = "S256"

    public init(verifier: String) {
        self.verifier = verifier
        challenge = Self.challenge(for: verifier)
    }

    /// A fresh verifier from 32 random bytes (43 URL-safe characters).
    public static func generate() -> PKCE { PKCE(verifier: randomToken(bytes: 32)) }

    public static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    public static func randomToken(bytes: Int) -> String {
        var generator = SystemRandomNumberGenerator()
        let data = Data((0..<bytes).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
        return base64URL(data)
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

extension Dictionary where Key == String, Value == String {
    /// `application/x-www-form-urlencoded`, with keys sorted so requests are reproducible.
    var formEncoded: Data {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        func encode(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: allowed) ?? "" }
        return Data(sorted { $0.key < $1.key }.map { "\(encode($0.key))=\(encode($0.value))" }.joined(separator: "&").utf8)
    }
}
