import Foundation
import Network
import NemoMCP

/// Catches the OAuth redirect on `http://127.0.0.1:<port>/callback`. It listens on the loopback
/// interface only, answers the browser with a small page, and hands the redirect URL to the sign-in.
actor LoopbackOAuthReceiver: OAuthRedirectReceiver {
    private var listener: NWListener?
    private var port: UInt16 = 0
    private var outcome: Result<URL, Error>?
    private var waiter: CheckedContinuation<URL, Error>?
    private var timeoutTask: Task<Void, Never>?
    private var expectedState: String?

    func start(port requested: UInt16?) async throws -> URL {
        await stop()
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: requested.flatMap(NWEndpoint.Port.init(rawValue:)) ?? .any)
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            Task { await self.accept(connection) }
        }

        let bound: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let gate = ResumeOnce(continuation)
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if let port = listener.port?.rawValue { gate.resume(returning: port) } else { gate.resume(throwing: MCPAuthError.callbackInvalid("No port was assigned.")) }
                case .failed(let error):
                    gate.resume(throwing: MCPAuthError.callbackInvalid("Couldn't listen for the sign-in redirect: \(error.localizedDescription)"))
                case .cancelled:
                    gate.resume(throwing: CancellationError())
                default: break
                }
            }
            listener.start(queue: .global(qos: .userInitiated))
        }
        self.listener = listener
        port = bound
        outcome = nil
        expectedState = nil
        return URL(string: "http://127.0.0.1:\(bound)/callback")!
    }

    func waitForCallback(timeout: TimeInterval) async throws -> URL {
        if let outcome { return try outcome.get() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
                if Task.isCancelled { continuation.resume(throwing: CancellationError()); return }
                waiter = continuation
                timeoutTask = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(timeout))
                    guard !Task.isCancelled else { return }
                    await self?.finish(.failure(MCPAuthError.timedOut))
                }
            }
        } onCancel: {
            Task { await self.finish(.failure(CancellationError())) }
        }
    }

    func expect(state: String) async { expectedState = state }

    func stop() async {
        listener?.cancel()
        listener = nil
        timeoutTask?.cancel()
        timeoutTask = nil
        if let waiter {
            self.waiter = nil
            waiter.resume(throwing: CancellationError())
        }
    }

    private func finish(_ result: Result<URL, Error>) {
        timeoutTask?.cancel()
        timeoutTask = nil
        if let waiter {
            self.waiter = nil
            waiter.resume(with: result)
        } else if outcome == nil {
            outcome = result
        }
    }

    // MARK: - Connections

    private func accept(_ connection: NWConnection) {
        guard Self.isLoopback(connection.endpoint) else { connection.cancel(); return }
        connection.start(queue: .global(qos: .userInitiated))
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, _, _ in
            guard let self else { connection.cancel(); return }
            Task { await self.respond(to: connection, request: data ?? Data()) }
        }
    }

    private func respond(to connection: NWConnection, request: Data) {
        let text = String(decoding: request, as: UTF8.self)
        let target = Self.requestTarget(text)
        let callback = target.flatMap { URL(string: "http://127.0.0.1:\(port)\($0)") }
        let items = callback.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?.queryItems ?? []
        let isCallback = callback?.path == "/callback"
        let carriesResult = items.contains { $0.name == "code" || $0.name == "error" }
        let state = items.first { $0.name == "state" }?.value
        // Before the browser is opened there is no state yet, so nothing can be the real redirect.
        let stateMatches = expectedState != nil && state == expectedState

        if isCallback, carriesResult, stateMatches, let callback {
            send(Self.page(status: "200 OK", title: "You're signed in", message: "You can close this tab and go back to Nemo."), on: connection)
            finish(.success(callback))
        } else {
            send(Self.page(status: isCallback ? "400 Bad Request" : "404 Not Found", title: "Nothing to see here", message: "This address only receives Nemo's sign-in."), on: connection)
        }
    }

    private nonisolated func send(_ response: Data, on connection: NWConnection) {
        connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
    }

    /// The path and query of an HTTP/1.x `GET` request line, or nil for anything else.
    static func requestTarget(_ request: String) -> String? {
        guard let line = request.split(separator: "\r\n", maxSplits: 1, omittingEmptySubsequences: false).first else { return nil }
        let parts = line.split(separator: " ")
        guard parts.count >= 2, parts[0] == "GET", parts[1].hasPrefix("/") else { return nil }
        return String(parts[1])
    }

    private static func isLoopback(_ endpoint: NWEndpoint) -> Bool {
        guard case .hostPort(let host, _) = endpoint else { return false }
        switch host {
        case .ipv4(let address): return address.isLoopback
        case .ipv6(let address): return address.isLoopback
        default: return false
        }
    }

    private static func page(status: String, title: String, message: String) -> Data {
        let body = """
        <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">\
        <title>\(title)</title><style>body{font:16px -apple-system,system-ui,sans-serif;display:grid;place-items:center;height:100vh;margin:0;color:#222}\
        main{text-align:center}h1{font-size:20px;margin:0 0 8px}p{margin:0;color:#666}@media(prefers-color-scheme:dark){body{background:#1c1c1e;color:#eee}p{color:#aaa}}</style></head>\
        <body><main><h1>\(title)</h1><p>\(message)</p></main></body></html>
        """
        let head = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n"
        return Data((head + body).utf8)
    }
}

/// Resumes a continuation at most once, since a listener can report several state changes.
private final class ResumeOnce<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Error>?

    init(_ continuation: CheckedContinuation<Value, Error>) { self.continuation = continuation }

    func resume(returning value: Value) { take()?.resume(returning: value) }
    func resume(throwing error: Error) { take()?.resume(throwing: error) }

    private func take() -> CheckedContinuation<Value, Error>? {
        lock.withLock { defer { continuation = nil }; return continuation }
    }
}
