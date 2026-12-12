import Foundation
import NemoHermes

// Test-only synchronous stores and URLProtocol callbacks are protected by their locks.
final class MemoryCredentials: HermesCredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]
    func string(for account: String) throws -> String? { lock.withLock { values[account] } }
    func set(_ value: String?, for account: String) throws { lock.withLock { values[account] = value } }
    func accounts() -> Set<String> { lock.withLock { Set(values.keys) } }
}

struct MockReply: Sendable {
    var status = 200
    var body = Data("{}".utf8)
    var headers: [String: String] = [:]
    init(_ body: String, status: Int = 200, headers: [String: String] = [:]) {
        self.body = Data(body.utf8); self.status = status; self.headers = headers
    }
}

final class MockHTTP: @unchecked Sendable {
    enum Mode: Sendable { case password, open }
    private let lock = NSLock()
    let mode: Mode
    let address: URL
    private var simultaneousUnauthorized = false
    private var unauthorizedCount = 0
    private var held: [MockURLProtocol] = []
    private var recorded: [URLRequest] = []
    private var bodies: [String: [Data]] = [:]
    private var overrides: [String: MockReply] = [:]

    init(_ mode: Mode) {
        self.mode = mode
        address = URL(string: "https://\(UUID().uuidString.lowercased()).example")!
        MockRegistry.shared.register(self)
    }
    func set(_ path: String, _ reply: MockReply) { lock.withLock { overrides[path] = reply } }
    func enableSimultaneousUnauthorized() { lock.withLock { simultaneousUnauthorized = true } }
    func requests(_ path: String) -> [URLRequest] { lock.withLock { recorded.filter { $0.url?.path == path } } }
    func requestBodies(_ path: String) -> [Data] { lock.withLock { bodies[path] ?? [] } }

    func start(_ client: MockURLProtocol) {
        let request = client.request
        let path = request.url?.path ?? ""
        let body: Data?
        if let data = request.httpBody { body = data }
        else if let stream = request.httpBodyStream {
            stream.open()
            var data = Data(), buffer = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(contentsOf: buffer.prefix(count))
            }
            stream.close()
            body = data
        } else { body = nil }
        let action: ([MockURLProtocol], MockReply) = lock.withLock {
            recorded.append(request)
            if let body { bodies[path, default: []].append(body) }
            if simultaneousUnauthorized, path == "/api/profiles/active", unauthorizedCount < 2 {
                unauthorizedCount += 1
                held.append(client)
                guard unauthorizedCount == 2 else { return ([], MockReply("")) }
                let ready = held; held = []
                return (ready, MockReply("{}", status: 401))
            }
            if let reply = overrides[path] { return ([client], reply) }
            switch path {
            case "/api/status":
                let required = mode == .password ? "true" : "false"
                return ([client], MockReply("""
                    {"auth_required":\(required),"auth_providers":["basic"],"version":"0.23.1","install_id":"host-1"}
                    """))
            case "/auth/password-login":
                return ([client], MockReply("{}", headers: ["Set-Cookie": "session=fixture-cookie; Path=/; Secure; HttpOnly"]))
            case "/api/auth/me": return ([client], MockReply(#"{"provider":"basic"}"#))
            case "", "/": return ([client], MockReply(#"<script>window.__HERMES_SESSION_TOKEN__ = "page-secret"</script>"#))
            case "/api/auth/ws-ticket", "/api/webapp/socket-ticket": return ([client], MockReply(#"{"ticket":"ticket-fixture"}"#))
            case "/api/sessions": return ([client], MockReply(#"{"sessions":[{"id":"stored"}]}"#))
            case "/api/sessions/stored/messages": return ([client], MockReply(#"{"messages":[]}"#))
            default: return ([client], MockReply("{}"))
            }
        }
        for protocolClient in action.0 { protocolClient.deliver(action.1) }
    }
}

final class MockRegistry: @unchecked Sendable {
    static let shared = MockRegistry()
    private let lock = NSLock()
    private var hosts: [String: MockHTTP] = [:]
    func register(_ host: MockHTTP) { lock.withLock { hosts[host.address.host!] = host } }
    func host(_ name: String?) -> MockHTTP? { lock.withLock { name.flatMap { hosts[$0] } } }
}

// URLProtocol invokes its client from the same callback that supplies a scripted reply.
final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { MockRegistry.shared.host(request.url?.host) != nil }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { MockRegistry.shared.host(request.url?.host)?.start(self) }
    override func stopLoading() {}
    func deliver(_ reply: MockReply) {
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1",
                                       headerFields: reply.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

func mockConfiguration() -> URLSessionConfiguration {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [MockURLProtocol.self]
    return configuration
}

actor ScriptedSocket: HermesSocket {
    private var queue: [URLSessionWebSocketTask.Message] = []
    private var waiter: CheckedContinuation<URLSessionWebSocketTask.Message, Error>?
    private var closed = false
    private var frames: [HermesJSON] = []
    private var sentWaiters: [(String, CheckedContinuation<Void, Never>)] = []
    private var countWaiters: [(String, Int, CheckedContinuation<Void, Never>)] = []
    private var cancellationWaiters: [CheckedContinuation<Void, Never>] = []
    private var receiveWaiters: [CheckedContinuation<Void, Never>] = []
    private var didReceive = false
    var replayLatest = 0
    var replayEvents: [HermesJSON] = []
    var beforeReplay: [HermesJSON] = []
    var requireSnapshot = false
    var refusalMethod: String?
    var profiles: [HermesJSON] = []
    var projects: [String: [HermesJSON]] = [:]
    var pendingApprovals: [HermesJSON] = []
    var snapshotExtras: [String: HermesJSON] = [:]
    let sessionEpoch: String

    init(ready: Bool = true, canonical: Bool = true) {
        sessionEpoch = canonical ? "session-epoch" : "socket-epoch"
        if ready {
            queue = [.string(#"{"method":"event","params":{"type":"gateway.ready","payload":{"replay_epoch":"socket-epoch","session_authority":\#(canonical)}}}"#)]
        }
    }

    func setReplay(latest: Int, events: [HermesJSON] = [], requireSnapshot: Bool = false) {
        replayLatest = latest; replayEvents = events; self.requireSnapshot = requireSnapshot
    }
    func setBeforeReplay(_ events: [HermesJSON]) { beforeReplay = events }
    func setRefusal(_ method: String) { refusalMethod = method }
    var refusalError: HermesJSON?
    /// Refuse `method` with an exact Hermes error object (e.g. AuthorityRefusal's `{code, message, data: {reason}}`).
    func setRefusal(_ method: String, error: HermesJSON) { refusalMethod = method; refusalError = error }
    func setPendingApprovals(_ approvals: [HermesJSON]) { pendingApprovals = approvals }
    func setSnapshotExtras(_ extras: [String: HermesJSON]) { snapshotExtras = extras }
    func setProfiles(_ profiles: [HermesJSON], projects: [String: [HermesJSON]] = [:]) {
        self.profiles = profiles; self.projects = projects
    }
    func sent(_ method: String) -> [HermesJSON] { frames.filter { $0["method"].text == method } }
    func waitForSent(_ method: String) async {
        if frames.contains(where: { $0["method"].text == method }) { return }
        await withCheckedContinuation { sentWaiters.append((method, $0)) }
    }
    func waitForSent(_ method: String, count: Int) async {
        if frames.filter({ $0["method"].text == method }).count >= count { return }
        await withCheckedContinuation { countWaiters.append((method, count, $0)) }
    }
    func waitForCancellation() async {
        if closed { return }
        await withCheckedContinuation { cancellationWaiters.append($0) }
    }
    func waitForReceive() async {
        if didReceive { return }
        await withCheckedContinuation { receiveWaiters.append($0) }
    }
    func emit(_ params: HermesJSON) throws {
        try enqueue(.object(["method": .string("event"), "params": params]))
    }
    func emitRequest(id: String, method: String, sessionID: String) throws {
        try enqueue(.object(["id": .string(id), "method": .string(method),
                             "params": .object(["session_id": .string(sessionID)])]))
    }

    func receive() async throws -> URLSessionWebSocketTask.Message {
        didReceive = true
        let waiters = receiveWaiters; receiveWaiters = []
        for waiter in waiters { waiter.resume() }
        if !queue.isEmpty { return queue.removeFirst() }
        if closed { throw HermesError.transport }
        return try await withCheckedThrowingContinuation { waiter = $0 }
    }

    func send(_ message: URLSessionWebSocketTask.Message) async throws {
        guard !closed else { throw HermesError.transport }
        let data: Data
        switch message {
        case .string(let text): data = Data(text.utf8)
        case .data(let bytes): data = bytes
        @unknown default: throw HermesError.unsupported
        }
        let frame = try JSONDecoder().decode(HermesJSON.self, from: data)
        frames.append(frame)
        let method = frame["method"].text ?? ""
        let ready = sentWaiters.filter { $0.0 == method }
        sentWaiters.removeAll { $0.0 == method }
        for (_, continuation) in ready { continuation.resume() }
        let count = frames.filter { $0["method"].text == method }.count
        let countReady = countWaiters.filter { $0.0 == method && count >= $0.1 }
        countWaiters.removeAll { $0.0 == method && count >= $0.1 }
        for (_, _, continuation) in countReady { continuation.resume() }
        guard frame["id"].integer != nil else { return }
        if method == refusalMethod {
            try enqueue(.object(["id": frame["id"], "error": refusalError ?? .object([
                "code": .number(409), "data": .object(["reason": .string("stale_generation"), "execution_generation": .number(4)])
            ])]))
            return
        }
        let result: HermesJSON
        switch method {
        case "session.list":
            result = .object(["sessions": .array([.object(["id": .string("stored")])])])
        case "profiles.list": result = .object(["profiles": .array(profiles)])
        case "projects.tree": result = .object(["projects": .array(projects[frame["params"]["profile"].text ?? ""] ?? [])])
        case "session.create":
            result = .object(["session_id": .string("runtime"), "stored_session_id": .string("stored")])
        case "session.mutate":
            result = .object(["operation": frame["params"]["operation"]])
        case "approval.respond": result = .object(["resolved": .number(1), "status": .string("resolved")])
        case "approval.pending": result = .object(["approvals": .array(pendingApprovals)])
        case "clarify.respond": result = .object(["status": .string("resolved")])
        case "clarify.lock": result = .object(["status": .string("ok"), "remaining": .array([])])
        case "request.answer": result = .object(["status": .string("ok")])
        case "session.resume":
            result = .object(["session_id": .string("runtime"), "stored_session_id": .string("stored"),
                              "replay_epoch": .string(sessionEpoch), "subscription_id": .string("sub"),
                              "execution_generation": .number(3), "revision": .number(7)].merging(snapshotExtras) { _, value in value })
        case "session.events.since":
            for event in beforeReplay { try emit(event) }
            beforeReplay = []
            result = .object(["epoch": .string(sessionEpoch), "latest_seq": .number(Double(replayLatest)),
                              "truncated": .bool(false), "snapshot_required": .bool(requireSnapshot),
                              "events": .array(replayEvents)])
        default: result = .object(["ok": .bool(true)])
        }
        try enqueue(.object(["id": frame["id"], "result": result]))
    }

    func cancel() async {
        closed = true
        let waiters = cancellationWaiters; cancellationWaiters = []
        for waiter in waiters { waiter.resume() }
        if let waiter { self.waiter = nil; waiter.resume(throwing: HermesError.transport) }
    }
    private func enqueue(_ frame: HermesJSON) throws {
        let message = URLSessionWebSocketTask.Message.string(String(decoding: try JSONEncoder().encode(frame), as: UTF8.self))
        if let waiter { self.waiter = nil; waiter.resume(returning: message) }
        else { queue.append(message) }
    }
}

@MainActor final class SocketFactory {
    var sockets: [ScriptedSocket]
    var requests: [URLRequest] = []
    init(_ sockets: [ScriptedSocket]) { self.sockets = sockets }
    func make(_ request: URLRequest) -> any HermesSocket { requests.append(request); return sockets.removeFirst() }
}
