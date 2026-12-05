import Foundation

/// Network seam so adapters can be tested with canned streams.
public protocol HTTPTransport: Sendable {
    /// Streams the response body line by line. Throws ``AIError/http(status:message:)`` for non-2xx responses.
    func lines(for request: URLRequest) async throws -> AsyncThrowingStream<String, Error>
    func data(for request: URLRequest) async throws -> Data
}

public struct URLSessionTransport: HTTPTransport {
    let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func lines(for request: URLRequest) async throws -> AsyncThrowingStream<String, Error> {
        let (bytes, response) = try await session.bytes(for: request)
        try Self.rejectLoginRedirect(response: response)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            var body = Data()
            for try await byte in bytes {
                body.append(byte)
                if body.count > 64_000 { break }
            }
            throw AIError.http(status: http.statusCode, message: HTTPErrorMessage.extract(from: body))
        }
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await line in bytes.lines { continuation.yield(line) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func data(for request: URLRequest) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        try Self.rejectLoginRedirect(response: response)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw AIError.http(status: http.statusCode, message: HTTPErrorMessage.extract(from: data))
        }
        return data
    }

    static func rejectLoginRedirect(response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { return }
        let responsePath = http.url?.path.lowercased() ?? ""
        if (300..<400).contains(http.statusCode),
           let location = http.value(forHTTPHeaderField: "Location")?.lowercased(),
           location.contains("/login") {
            throw AIError.notSignedIn(
                "The endpoint requires sign-in. Check your authentication in Settings › AI."
            )
        }
        if responsePath.contains("/login") {
            throw AIError.notSignedIn(
                "The endpoint redirected to its web login page. Check your authentication in Settings › AI."
            )
        }
        // Only classify HTML as a login redirect on 2xx responses; non-2xx HTML error pages
        // (e.g. 502/503 proxy errors) should surface as HTTP errors instead.
        guard (200..<300).contains(http.statusCode) else { return }
        let contentType = http.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        if contentType.contains("text/html") {
            throw AIError.notSignedIn(
                "The endpoint returned a web page instead of API data. Check the base URL and authentication in Settings › AI."
            )
        }
    }
}

enum HTTPErrorMessage {
    /// Pulls a human message out of the common `{"error":{"message":…}}` shapes.
    static func extract(from data: Data) -> String {
        let text = String(decoding: data, as: UTF8.self)
        guard let json = JSONValue.parse(text) else { return String(text.prefix(500)) }
        if let message = json["error"]?["message"]?.string { return message }
        if let message = json["error"]?.string { return message }
        if let message = json["message"]?.string { return message }
        if let first = json[0], let message = first["error"]?["message"]?.string { return message }
        return String(text.prefix(500))
    }
}

/// Turns raw response lines into stream events. One instance per response.
protocol StreamEventParser {
    mutating func consume(line: String) throws -> [AIStreamEvent]
    /// Called at end of input; emits anything still buffered.
    mutating func finish() -> [AIStreamEvent]
}

/// Reads `data:` payloads from Server-Sent Events delivered line by line (blank lines already dropped).
struct SSELineReader {
    /// Returns the data payload for a `data:` line, or nil for other fields and comments.
    mutating func payload(from line: String) -> String? {
        if line.hasPrefix(":") { return nil }
        if line.hasPrefix("event:") { return nil }
        guard line.hasPrefix("data:") else { return nil }
        var payload = line.dropFirst(5)
        if payload.first == " " { payload = payload.dropFirst() }
        return String(payload)
    }
}

/// Shared driver for HTTP adapters: request → line stream → parser → events.
protocol HTTPChatAdapter: AIClient {
    associatedtype Parser: StreamEventParser
    var transport: any HTTPTransport { get }
    func makeRequest(_ request: ChatRequest) throws -> URLRequest
    func makeParser() -> Parser
}

extension HTTPChatAdapter {
    public func stream(_ request: ChatRequest) -> AsyncThrowingStream<AIStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let urlRequest = try makeRequest(request)
                    var parser = makeParser()
                    var finished = false
                    for try await line in try await transport.lines(for: urlRequest) {
                        try Task.checkCancellation()
                        for event in try parser.consume(line: line) {
                            continuation.yield(event)
                            if case .done = event { finished = true }
                        }
                    }
                    if !finished {
                        for event in parser.finish() { continuation.yield(event) }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

extension URLRequest {
    static func json(_ url: URL, body: [String: Any], headers: [String: String]) throws -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = try JSONBody.encode(body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.httpShouldHandleCookies = false
        for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
        request.timeoutInterval = 300
        return request
    }

    static func get(_ url: URL, headers: [String: String]) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
        request.timeoutInterval = 30
        return request
    }
}
