import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
#if canImport(Network) && canImport(Security)
import Network
import Security
#endif

/// Reads untrusted public HTTPS pages without cookies, credentials, JavaScript, or subresources.
/// Connections are made to a validated numeric address, with TLS authenticated for the original host.
public struct WebPageReader: Sendable {
    public struct Result: Sendable, Equatable {
        public let url: URL
        public let text: String
        public let truncated: Bool
    }

    public enum Error: Swift.Error, LocalizedError, Sendable {
        case unsafeURL, unsafeAddress, unavailable, timedOut, networkFailure
        case invalidResponse, unsupportedContent, responseTooLarge, tooManyRedirects

        public var errorDescription: String? {
            switch self {
            case .unsafeURL: "Only public HTTPS page URLs are allowed."
            case .unsafeAddress: "The page address is not on the public internet."
            case .unavailable: "Secure pinned page retrieval is unavailable."
            case .timedOut: "The page request timed out."
            case .networkFailure: "The page could not be retrieved."
            case .invalidResponse: "The page returned an invalid response."
            case .unsupportedContent: "Only uncompressed HTML and plain text pages are supported."
            case .responseTooLarge: "The page exceeds the retrieval size limit."
            case .tooManyRedirects: "The page redirected too many times."
            }
        }
    }

    static let maximumBytes = 512 * 1024
    static let maximumCharacters = 20_000
    static let maximumHeaderBytes = 32 * 1024
    static let resourceTimeout: TimeInterval = 15
    static let requestTimeout: TimeInterval = 8
    static let maximumRedirects = 3

    struct Response: Sendable {
        let status: Int
        let headers: [String: String]
        let body: Data
        let receivedBytes: Int
    }

    // Injection is internal: the public API cannot substitute an unpinned HTTP client.
    typealias Resolver = @Sendable (String, TimeInterval) async throws -> [String]
    typealias Transport = @Sendable (URL, String, String, Int, TimeInterval) async throws -> Response
    private let resolve: Resolver
    private let transport: Transport
    private let resourceDuration: TimeInterval
    private let requestDuration: TimeInterval

    public init() {
        resolve = Self.resolvePublicHost
        transport = Self.pinnedRequest
        resourceDuration = Self.resourceTimeout
        requestDuration = Self.requestTimeout
    }

    init(
        resourceTimeout: TimeInterval = Self.resourceTimeout,
        requestTimeout: TimeInterval = Self.requestTimeout,
        resolve: @escaping Resolver, transport: @escaping Transport
    ) {
        self.resolve = resolve
        self.transport = transport
        resourceDuration = resourceTimeout
        requestDuration = requestTimeout
    }

    public func read(url: URL) async throws -> Result {
        let deadline = DispatchTime.now().uptimeNanoseconds
            + UInt64(resourceDuration * 1_000_000_000)
        var current = url
        var remainingBytes = Self.maximumBytes
        do {
            for hop in 0...Self.maximumRedirects {
                try Task.checkCancellation()
                let host = try Self.validatedHost(current)
                let addresses: [String]
                if Self.addressBytes(host) != nil {
                    addresses = [host]
                } else {
                    addresses = try await resolve(host, Self.remainingTime(deadline))
                }
                try Task.checkCancellation()
                // Reject mixed public/private answers, not just the address selected for this connection.
                guard !addresses.isEmpty, addresses.allSatisfy(Self.isPublicAddress) else {
                    throw Error.unsafeAddress
                }
                let response = try await transport(
                    current, host, addresses[0], remainingBytes,
                    min(requestDuration, Self.remainingTime(deadline))
                )
                try Task.checkCancellation()
                _ = try Self.remainingTime(deadline)
                guard response.receivedBytes >= response.body.count,
                      response.receivedBytes <= remainingBytes else {
                    throw Error.responseTooLarge
                }
                remainingBytes -= response.receivedBytes
                if [301, 302, 303, 307, 308].contains(response.status) {
                    guard hop < Self.maximumRedirects else { throw Error.tooManyRedirects }
                    guard let location = response.headers["location"],
                          !location.isEmpty, location.utf8.count <= 8_192,
                          let target = URL(string: location, relativeTo: current)?.absoluteURL else {
                        throw Error.invalidResponse
                    }
                    _ = try Self.validatedHost(target)
                    current = target
                    continue
                }
                guard (200...299).contains(response.status) else { throw Error.invalidResponse }
                let kind = try Self.contentKind(response.headers)
                let decoded = try Self.decode(response.body, headers: response.headers)
                let text = Self.readableText(decoded, html: kind == "text/html")
                try Task.checkCancellation()
                _ = try Self.remainingTime(deadline)
                return Result(
                    url: current, text: String(text.prefix(Self.maximumCharacters)),
                    truncated: text.count > Self.maximumCharacters
                )
            }
            throw Error.tooManyRedirects
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as Error {
            throw error
        } catch {
            // Resolver, TLS, and network errors can contain private URLs or other sensitive details.
            throw Error.networkFailure
        }
    }

    private static func remainingTime(_ deadline: UInt64) throws -> TimeInterval {
        let now = DispatchTime.now().uptimeNanoseconds
        guard now < deadline else { throw Error.timedOut }
        return Double(deadline - now) / 1_000_000_000
    }

    static func validatedHost(_ url: URL) throws -> String {
        guard url.absoluteString.utf8.count <= 8_192,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: true),
              parts.scheme?.lowercased() == "https",
              parts.user == nil, parts.password == nil,
              parts.port == nil || parts.port == 443,
              var host = parts.host?.lowercased(), !host.isEmpty,
              !url.absoluteString.unicodeScalars.contains(where: {
                  CharacterSet.controlCharacters.contains($0) || $0 == "\\"
              }) else { throw Error.unsafeURL }
        if host.hasPrefix("[") && host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        guard !host.contains("%") else { throw Error.unsafeURL }
        if addressBytes(host) != nil {
            guard isPublicAddress(host) else { throw Error.unsafeAddress }
            return host
        }
        guard host.utf8.count <= 253, !host.hasSuffix(".") else { throw Error.unsafeURL }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        let forbidden = ["localhost", "local", "internal", "lan", "home", "test", "invalid", "example", "onion", "arpa"]
        guard labels.count >= 2, !forbidden.contains(String(labels.last ?? "")),
              labels.allSatisfy({ label in
                  !label.isEmpty && label.utf8.count <= 63
                      && label.first != "-" && label.last != "-"
                      && label.utf8.allSatisfy {
                          (97...122).contains($0) || (48...57).contains($0) || $0 == 45
                      }
              }),
              labels.last!.utf8.contains(where: { (97...122).contains($0) }) else {
            throw Error.unsafeURL
        }
        return host
    }

    private static func addressBytes(_ value: String) -> [UInt8]? {
        var v4 = in_addr()
        if value.withCString({ inet_pton(AF_INET, $0, &v4) }) == 1 {
            return withUnsafeBytes(of: v4) { Array($0) }
        }
        var v6 = in6_addr()
        if value.withCString({ inet_pton(AF_INET6, $0, &v6) }) == 1 {
            return withUnsafeBytes(of: v6) { Array($0) }
        }
        return nil
    }

    static func isPublicAddress(_ address: String) -> Bool {
        guard let bytes = addressBytes(address) else { return false }
        if bytes.count == 4 {
            let value = bytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            let denied: [(UInt32, UInt32)] = [
                (0x00000000, 8), (0x0a000000, 8), (0x64400000, 10), (0x7f000000, 8),
                (0xa9fe0000, 16), (0xac100000, 12), (0xc0000000, 24), (0xc0000200, 24),
                (0xc01fc400, 24), (0xc034c100, 24), (0xc0586300, 24),
                (0xc0a80000, 16), (0xc0af3000, 24), (0xc6120000, 15),
                (0xc6336400, 24), (0xcb007100, 24), (0xe0000000, 3),
            ]
            return !denied.contains { base, bits in
                let mask = UInt32.max << (32 - bits)
                return value & mask == base & mask
            }
        }
        // Fail closed outside global unicast, and reject transition/special-use/documentation ranges.
        guard bytes[0] & 0xe0 == 0x20 else { return false }
        if bytes[0] == 0x20 && bytes[1] == 0x01 {
            if bytes[2] < 2 { return false } // 2001::/23 includes Teredo and special assignments.
            if bytes[2] == 0x0d && bytes[3] == 0xb8 { return false }
        }
        if bytes[0] == 0x20 && bytes[1] == 0x02 { return false } // 6to4 embeds an IPv4 destination.
        if bytes[0] == 0x3f && bytes[1] == 0xff && bytes[2] & 0xf0 == 0 { return false }
        if Array(bytes.prefix(6)) == [0x26, 0x20, 0x00, 0x4f, 0x80, 0x00] { return false }
        return true
    }

    private static let resolverSlots = DispatchSemaphore(value: 4)

    private static func resolvePublicHost(_ host: String, timeout: TimeInterval) async throws -> [String] {
        let completion = WebReadCompletion<[String]>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                completion.install(continuation)
                guard resolverSlots.wait(timeout: .now()) == .success else {
                    completion.finish(.failure(Error.unavailable))
                    return
                }
                // getaddrinfo is not cancellable. Bound concurrent workers as well as caller wait time.
                DispatchQueue.global(qos: .utility).async {
                    defer { resolverSlots.signal() }
                    guard !completion.isFinished else { return }
                    var hints = addrinfo()
                    hints.ai_family = AF_UNSPEC
                    #if canImport(Glibc)
                    hints.ai_socktype = Int32(SOCK_STREAM.rawValue)
                    #else
                    hints.ai_socktype = SOCK_STREAM
                    #endif
                    var result: UnsafeMutablePointer<addrinfo>?
                    guard getaddrinfo(host, "443", &hints, &result) == 0, let first = result else {
                        completion.finish(.failure(Error.networkFailure))
                        return
                    }
                    defer { freeaddrinfo(first) }
                    var addresses: [String] = []
                    var node: UnsafeMutablePointer<addrinfo>? = first
                    while let item = node {
                        let info = item.pointee
                        guard info.ai_family == AF_INET || info.ai_family == AF_INET6,
                              let socketAddress = info.ai_addr else {
                            completion.finish(.failure(Error.unsafeAddress))
                            return
                        }
                        var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                        guard getnameinfo(
                            socketAddress, info.ai_addrlen, &buffer, socklen_t(buffer.count),
                            nil, 0, NI_NUMERICHOST
                        ) == 0 else {
                            completion.finish(.failure(Error.unsafeAddress))
                            return
                        }
                        let address = buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
                        guard isPublicAddress(address) else {
                            completion.finish(.failure(Error.unsafeAddress))
                            return
                        }
                        if !addresses.contains(address) { addresses.append(address) }
                        guard addresses.count <= 32 else {
                            completion.finish(.failure(Error.unsafeAddress))
                            return
                        }
                        node = info.ai_next
                    }
                    completion.finish(.success(addresses))
                }
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) {
                    completion.finish(.failure(Error.timedOut))
                }
            }
        } onCancel: {
            completion.finish(.failure(CancellationError()))
        }
    }

    private static func pinnedRequest(
        url: URL, host: String, address: String, limit: Int, timeout: TimeInterval
    ) async throws -> Response {
        guard isPublicAddress(address), limit > 0 else { throw Error.unsafeAddress }
        #if canImport(Network) && canImport(Security)
        return try await PinnedHTTPSExchange(
            url: url, host: host, address: address, limit: limit, timeout: timeout
        ).run()
        #else
        // URLSession cannot guarantee address pinning; never silently fall back to it.
        throw Error.unavailable
        #endif
    }

    static func contentKind(_ headers: [String: String]) throws -> String {
        guard let value = headers["content-type"] else { throw Error.unsupportedContent }
        let kind = value.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)[0]
            .trimmingCharacters(in: .whitespaces).lowercased()
        guard ["text/html", "text/plain"].contains(kind),
              headers["content-encoding"].map({
                  $0.trimmingCharacters(in: .whitespaces).lowercased() == "identity"
              }) ?? true else { throw Error.unsupportedContent }
        return kind
    }

    private static func decode(_ data: Data, headers: [String: String]) throws -> String {
        let parameters = (headers["content-type"] ?? "").split(separator: ";").dropFirst()
        var encoding = String.Encoding.utf8
        for parameter in parameters {
            let pair = parameter.split(separator: "=", maxSplits: 1)
            guard pair.count == 2,
                  pair[0].trimmingCharacters(in: .whitespaces).lowercased() == "charset" else { continue }
            let charset = pair[1].trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"")).lowercased()
            switch charset {
            case "utf-8", "utf8": encoding = .utf8
            case "us-ascii", "ascii": encoding = .ascii
            case "iso-8859-1", "latin1": encoding = .isoLatin1
            case "windows-1252": encoding = .windowsCP1252
            default: throw Error.unsupportedContent
            }
        }
        if encoding == .utf8 { return String(decoding: data, as: UTF8.self) }
        guard let value = String(data: data, encoding: encoding) else { throw Error.unsupportedContent }
        return value
    }

    static func readableText(_ input: String, html: Bool) -> String {
        var text = input
        if html {
            text = decodeEntities(stripHTML(text))
        }
        // Text is data, not markup. Remove control/format characters and collapse runs of
        // whitespace into single spaces, in one pass so a large page stays cheap.
        var output = String.UnicodeScalarView()
        output.reserveCapacity(text.unicodeScalars.count)
        var pendingSpace = false
        for scalar in text.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar)
                || CharacterSet.controlCharacters.contains(scalar)
                || scalar.properties.generalCategory == .format {
                pendingSpace = !output.isEmpty
                continue
            }
            if pendingSpace {
                output.append(" ")
                pendingSpace = false
            }
            output.append(scalar)
        }
        return String(output)
    }

    private static func stripHTML(_ text: String) -> String {
        let bytes = Array(text.utf8)
        let hidden: Set<String> = ["script", "style", "head", "template", "noscript", "iframe", "object", "svg"]
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count)
        var cursor = 0
        var suppressed: String?
        var depth = 0
        // Single-pass scanning avoids regex backtracking on deliberately malformed large pages.
        while cursor < bytes.count {
            guard bytes[cursor] == 60 else {
                if suppressed == nil { output.append(bytes[cursor]) }
                cursor += 1
                continue
            }
            if bytes.count - cursor >= 4, bytes[cursor..<cursor + 4].elementsEqual([60, 33, 45, 45]) {
                cursor += 4
                while bytes.count - cursor >= 3,
                      !bytes[cursor..<cursor + 3].elementsEqual([45, 45, 62]) {
                    cursor += 1
                }
                guard bytes.count - cursor >= 3 else { break }
                cursor += 3
                if suppressed == nil { output.append(32) }
                continue
            }
            cursor += 1
            let closing = cursor < bytes.count && bytes[cursor] == 47
            if closing { cursor += 1 }
            let start = cursor
            while cursor < bytes.count,
                  (65...90).contains(bytes[cursor]) || (97...122).contains(bytes[cursor])
                    || (48...57).contains(bytes[cursor]) {
                cursor += 1
            }
            let name = String(decoding: bytes[start..<cursor], as: UTF8.self).lowercased()
            var quote: UInt8?
            while cursor < bytes.count {
                let byte = bytes[cursor]
                cursor += 1
                if let activeQuote = quote {
                    if byte == activeQuote { quote = nil }
                } else if byte == 34 || byte == 39 {
                    quote = byte
                } else if byte == 62 {
                    break
                }
            }
            guard cursor > 0, bytes[cursor - 1] == 62, quote == nil else { break }
            if let suppressedName = suppressed {
                if name == suppressedName {
                    if closing {
                        depth -= 1
                        if depth == 0 { suppressed = nil; output.append(32) }
                    } else if name != "script" && name != "style" {
                        depth += 1
                    }
                }
            } else if !closing && hidden.contains(name) {
                suppressed = name
                depth = 1
                output.append(32)
            } else {
                output.append(32)
            }
        }
        return String(decoding: output, as: UTF8.self)
    }

    private static func decodeEntities(_ input: String) -> String {
        let named: [String: String] = [
            "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ",
            "ensp": " ", "emsp": " ", "ndash": "–", "mdash": "—", "hellip": "…",
            "bull": "•", "copy": "©", "reg": "®", "trade": "™",
        ]
        guard let regex = try? NSRegularExpression(pattern: "&(#(?:[xX][0-9a-fA-F]{1,8}|[0-9]{1,10})|[A-Za-z]{2,16});") else {
            return input
        }
        var output = ""
        var cursor = input.startIndex
        for match in regex.matches(in: input, range: NSRange(input.startIndex..., in: input)) {
            guard let range = Range(match.range, in: input),
                  let nameRange = Range(match.range(at: 1), in: input) else { continue }
            output += input[cursor..<range.lowerBound]
            let name = String(input[nameRange])
            if name.hasPrefix("#") {
                let hex = name.dropFirst().hasPrefix("x") || name.dropFirst().hasPrefix("X")
                let digits = name.dropFirst(hex ? 2 : 1)
                if let number = UInt32(digits, radix: hex ? 16 : 10), let scalar = UnicodeScalar(number) {
                    output += String(scalar)
                } else {
                    output += " "
                }
            } else {
                output += named[name] ?? String(input[range])
            }
            cursor = range.upperBound
        }
        output += input[cursor...]
        return output
    }

    /// Strict bounded HTTP/1.1 framing; nil means that more bytes are needed.
    static func parseResponse(_ data: Data, eof: Bool, limit: Int) throws -> Response? {
        guard data.count <= limit else { throw Error.responseTooLarge }
        let separator = Data([13, 10, 13, 10])
        guard let boundary = data.range(of: separator) else {
            guard data.count <= maximumHeaderBytes else { throw Error.responseTooLarge }
            if eof { throw Error.invalidResponse }
            return nil
        }
        guard boundary.upperBound <= maximumHeaderBytes,
              let header = String(data: data[..<boundary.lowerBound], encoding: .utf8) else {
            throw Error.invalidResponse
        }
        let lines = header.components(separatedBy: "\r\n")
        let statusLine = lines[0].split(separator: " ", omittingEmptySubsequences: true)
        guard statusLine.count >= 2, ["HTTP/1.0", "HTTP/1.1"].contains(String(statusLine[0])),
              statusLine[1].count == 3, let status = Int(statusLine[1]), (200...599).contains(status) else {
            throw Error.invalidResponse
        }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { throw Error.invalidResponse }
            let name = String(line[..<colon]).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, name.utf8.allSatisfy({
                (97...122).contains($0) || (48...57).contains($0) || "!#$%&'*+-.^_`|~".utf8.contains($0)
            }), !value.unicodeScalars.contains(where: {
                CharacterSet.controlCharacters.contains($0) && $0 != "\t"
            }) else { throw Error.invalidResponse }
            if let previous = headers[name] {
                // Framing, content type, and redirect location must be unambiguous.
                guard !["content-length", "transfer-encoding", "content-type", "content-encoding", "location"].contains(name) else {
                    throw Error.invalidResponse
                }
                headers[name] = previous + ", " + value
            } else {
                headers[name] = value
            }
        }
        if (200...299).contains(status) { _ = try contentKind(headers) }
        let payload = Data(data[boundary.upperBound...])
        let body: Data
        if let transfer = headers["transfer-encoding"] {
            guard transfer.lowercased() == "chunked", headers["content-length"] == nil else {
                throw Error.invalidResponse
            }
            guard let decoded = try decodeChunks(payload, eof: eof, limit: limit) else { return nil }
            body = decoded
        } else if let length = headers["content-length"] {
            guard !length.isEmpty, length.utf8.allSatisfy({ (48...57).contains($0) }),
                  let count = Int(length) else { throw Error.invalidResponse }
            guard count <= limit - boundary.upperBound else { throw Error.responseTooLarge }
            guard payload.count <= count else { throw Error.invalidResponse }
            guard payload.count == count else {
                if eof { throw Error.invalidResponse }
                return nil
            }
            body = payload
        } else {
            guard eof else { return nil }
            body = payload
        }
        return Response(status: status, headers: headers, body: body, receivedBytes: data.count)
    }

    private static func decodeChunks(_ data: Data, eof: Bool, limit: Int) throws -> Data? {
        var cursor = data.startIndex
        var body = Data()
        let crlf = Data([13, 10])
        while cursor < data.endIndex {
            guard let end = data.range(of: crlf, in: cursor..<data.endIndex) else {
                if eof { throw Error.invalidResponse }
                return nil
            }
            guard end.lowerBound - cursor <= 1_024,
                  let line = String(data: data[cursor..<end.lowerBound], encoding: .ascii),
                  let digits = line.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first,
                  !digits.isEmpty, digits.count <= 8,
                  digits.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }),
                  let size = Int(digits, radix: 16) else { throw Error.invalidResponse }
            cursor = end.upperBound
            if size == 0 {
                guard data.endIndex - cursor >= 2 else {
                    if eof { throw Error.invalidResponse }
                    return nil
                }
                if data[cursor...].starts(with: crlf) {
                    guard cursor + 2 == data.endIndex else { throw Error.invalidResponse }
                    return body
                }
                // Trailers are not used; reject rather than interpreting security-sensitive fields.
                throw Error.invalidResponse
            }
            guard size <= limit - body.count else { throw Error.responseTooLarge }
            guard data.endIndex - cursor >= size + 2 else {
                if eof { throw Error.invalidResponse }
                return nil
            }
            guard data[cursor + size] == 13, data[cursor + size + 1] == 10 else { throw Error.invalidResponse }
            body.append(data[cursor..<cursor + size])
            cursor += size + 2
        }
        if eof { throw Error.invalidResponse }
        return nil
    }
}

/// Continuations may race DNS completion, cancellation, and a deadline.
private final class WebReadCompletion<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, any Swift.Error>?
    private var result: Swift.Result<Value, any Swift.Error>?

    var isFinished: Bool {
        lock.lock()
        defer { lock.unlock() }
        return result != nil
    }

    func install(_ continuation: CheckedContinuation<Value, any Swift.Error>) {
        lock.lock()
        if let result {
            lock.unlock()
            continuation.resume(with: result)
        } else {
            self.continuation = continuation
            lock.unlock()
        }
    }

    func finish(_ result: Swift.Result<Value, any Swift.Error>) {
        lock.lock()
        guard self.result == nil else { lock.unlock(); return }
        self.result = result
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(with: result)
    }
}

#if canImport(Network) && canImport(Security)
/// All exchange state is confined to queue. Network never receives an unresolved hostname.
private final class PinnedHTTPSExchange: @unchecked Sendable {
    private let queue = DispatchQueue(label: "nemo.web-page-reader")
    private let completion = WebReadCompletion<WebPageReader.Response>()
    private let url: URL
    private let host: String
    private let address: String
    private let limit: Int
    private let timeout: TimeInterval
    private var connection: NWConnection?
    private var data = Data()
    private var timer: DispatchSourceTimer?

    init(url: URL, host: String, address: String, limit: Int, timeout: TimeInterval) {
        self.url = url
        self.host = host
        self.address = address
        self.limit = limit
        self.timeout = timeout
    }

    func run() async throws -> WebPageReader.Response {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                completion.install(continuation)
                queue.async { self.start() }
            }
        } onCancel: {
            self.queue.async { self.finish(.failure(CancellationError())) }
        }
    }

    private func start() {
        guard !completion.isFinished else { return }
        let endpoint: NWEndpoint.Host
        if let v4 = IPv4Address(address) {
            endpoint = .ipv4(v4)
        } else if let v6 = IPv6Address(address) {
            endpoint = .ipv6(v6)
        } else {
            finish(.failure(WebPageReader.Error.unsafeAddress))
            return
        }
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions, host)
        let expectedHost = host
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, trust, verified in
            let certificateTrust = sec_trust_copy_ref(trust).takeRetainedValue()
            let policy = SecPolicyCreateSSL(true, expectedHost as CFString)
            guard SecTrustSetPolicies(certificateTrust, policy) == errSecSuccess,
                  SecTrustSetNetworkFetchAllowed(certificateTrust, false) == errSecSuccess else {
                verified(false)
                return
            }
            verified(SecTrustEvaluateWithError(certificateTrust, nil))
        }, queue)
        let connection = NWConnection(
            host: endpoint, port: .https, using: NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        )
        self.connection = connection
        let timer = DispatchSource.makeTimerSource(queue: queue)
        // A fixed wall-clock deadline, never reset by incoming bytes (including slow-drip responses).
        timer.schedule(deadline: .now() + timeout)
        timer.setEventHandler { [weak self] in self?.finish(.failure(WebPageReader.Error.timedOut)) }
        self.timer = timer
        timer.resume()
        connection.stateUpdateHandler = { [weak self] state in
            guard let self, !self.completion.isFinished else { return }
            switch state {
            case .ready: self.send()
            case .failed: self.finish(.failure(WebPageReader.Error.networkFailure))
            default: break
            }
        }
        connection.start(queue: queue)
    }

    private func send() {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: true) else {
            finish(.failure(WebPageReader.Error.unsafeURL))
            return
        }
        var target = components.percentEncodedPath
        if target.isEmpty { target = "/" }
        if let query = components.percentEncodedQuery { target += "?" + query }
        guard target.hasPrefix("/"), target.utf8.allSatisfy({ (33...126).contains($0) }) else {
            finish(.failure(WebPageReader.Error.unsafeURL))
            return
        }
        let authority = host.contains(":") ? "[\(host)]" : host
        let request = "GET \(target) HTTP/1.1\r\nHost: \(authority)\r\nAccept: text/html, text/plain\r\nAccept-Encoding: identity\r\nConnection: close\r\nUser-Agent: Nemo/1\r\n\r\n"
        connection?.send(content: Data(request.utf8), completion: .contentProcessed { [weak self] error in
            guard let self, !self.completion.isFinished else { return }
            if error != nil { self.finish(.failure(WebPageReader.Error.networkFailure)) }
            else { self.receive() }
        })
    }

    private func receive() {
        guard !completion.isFinished else { return }
        connection?.receive(minimumIncompleteLength: 1, maximumLength: min(16_384, limit - data.count + 1)) {
            [weak self] bytes, _, eof, error in
            guard let self, !self.completion.isFinished else { return }
            if let bytes { self.data.append(bytes) }
            do {
                if let response = try WebPageReader.parseResponse(self.data, eof: eof, limit: self.limit) {
                    self.finish(.success(response))
                } else if error != nil {
                    self.finish(.failure(WebPageReader.Error.networkFailure))
                } else {
                    self.receive()
                }
            } catch {
                self.finish(.failure(error))
            }
        }
    }

    private func finish(_ result: Swift.Result<WebPageReader.Response, any Swift.Error>) {
        completion.finish(result)
        timer?.cancel()
        timer = nil
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
    }
}
#endif
