#if os(macOS)
import Foundation
import Testing
@testable import NemoAI

private func httpRequest(_ body: String, method: String = "POST", path: String = "/mcp",
                         headers: [String: String] = ["authorization": "Bearer t"]) -> BridgeHTTPRequest {
    BridgeHTTPRequest(method: method, path: path, headers: headers, body: Data(body.utf8))
}

private let echoEndpoint = CopilotToolBridge.Endpoint(
    tools: [AIToolDefinition(name: "echo", description: "Echoes.")],
    handler: { call in ("got \(call.name) \(call.arguments)", false) })

private func json(_ response: BridgeHTTPResponse) -> JSONValue? {
    JSONValue.parse(String(decoding: response.body, as: UTF8.self))
}

@Suite("Copilot tool bridge")
struct CopilotBridgeTests {
    @Test func parsesCompleteRequests() {
        let raw = "POST /mcp HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer abc\r\nContent-Length: 2\r\n\r\n{}"
        guard case .complete(let request) = BridgeHTTPRequest.parse(Data(raw.utf8), maxSize: 1024) else {
            Issue.record("not parsed"); return
        }
        #expect(request.method == "POST")
        #expect(request.path == "/mcp")
        #expect(request.bearerToken == "abc")
        #expect(request.body == Data("{}".utf8))
    }

    @Test func waitsForTheWholeBody() {
        let raw = "POST /mcp HTTP/1.1\r\nContent-Length: 10\r\n\r\n{}"
        #expect(BridgeHTTPRequest.parse(Data(raw.utf8), maxSize: 1024) == .incomplete)
        #expect(BridgeHTTPRequest.parse(Data("POST /mcp HTTP/1.1\r\n".utf8), maxSize: 1024) == .incomplete)
    }

    @Test func rejectsMalformedOrOversizedRequests() {
        let chunked = "POST /mcp HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n"
        #expect(BridgeHTTPRequest.parse(Data(chunked.utf8), maxSize: 1024) == .invalid)
        let huge = "POST /mcp HTTP/1.1\r\nContent-Length: 5000\r\n\r\n"
        #expect(BridgeHTTPRequest.parse(Data(huge.utf8), maxSize: 1024) == .invalid)
        #expect(BridgeHTTPRequest.parse(Data("GARBAGE\r\n\r\n".utf8), maxSize: 1024) == .invalid)
        #expect(BridgeHTTPRequest.parse(Data(repeating: 65, count: 17 * 1024), maxSize: 64 * 1024) == .invalid)
    }

    @Test func refusesBrowsersStrangersAndOtherMethods() async {
        #expect(await CopilotToolBridge.response(for: httpRequest("{}", headers: ["origin": "https://evil.example"]),
                                                 endpoint: echoEndpoint).status == 403)
        #expect(await CopilotToolBridge.response(for: httpRequest("{}", path: "/other"), endpoint: echoEndpoint).status == 404)
        #expect(await CopilotToolBridge.response(for: httpRequest("", method: "GET"), endpoint: echoEndpoint).status == 405)
        #expect(await CopilotToolBridge.response(for: httpRequest("{}"), endpoint: nil).status == 401)
    }

    @Test func answersMCPHandshake() async {
        let initialize = await CopilotToolBridge.response(
            for: httpRequest(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#),
            endpoint: echoEndpoint)
        #expect(json(initialize)?["result"]?["protocolVersion"]?.string == "2025-11-25")
        let notification = await CopilotToolBridge.response(
            for: httpRequest(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#), endpoint: echoEndpoint)
        #expect(notification.status == 202)
        let discover = await CopilotToolBridge.response(
            for: httpRequest(#"{"jsonrpc":"2.0","id":0,"method":"server/discover"}"#), endpoint: echoEndpoint)
        #expect(json(discover)?["error"]?["code"]?.int == -32601)
        let list = await CopilotToolBridge.response(
            for: httpRequest(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#), endpoint: echoEndpoint)
        #expect(json(list)?["result"]?["tools"]?.array?.compactMap { $0["name"]?.string } == ["echo"])
    }

    @Test func callsTheHandler() async {
        let call = await CopilotToolBridge.response(
            for: httpRequest(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"echo","arguments":{"a":1}}}"#),
            endpoint: echoEndpoint)
        let result = json(call)?["result"]
        #expect(result?["isError"]?.bool == false)
        #expect(result?["content"]?.array?.first?["text"]?.string == #"got echo {"a":1}"#)

        let unknown = await CopilotToolBridge.response(
            for: httpRequest(#"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"rm"}}"#), endpoint: echoEndpoint)
        #expect(json(unknown)?["result"]?["isError"]?.bool == true)
    }

    @Test func servesRegisteredToolsOverLoopback() async throws {
        let bridge = CopilotToolBridge()
        let (url, token) = try await bridge.register(tools: [AIToolDefinition(name: "echo", description: "")]) { _ in
            ("PINEAPPLE", false)
        }
        #expect(url.host() == "127.0.0.1")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.httpBody = Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"echo"}}"#.utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(String(decoding: data, as: UTF8.self).contains("PINEAPPLE"))

        await bridge.unregister(token)
        let (_, after) = try await URLSession.shared.data(for: request)
        #expect((after as? HTTPURLResponse)?.statusCode == 401)
    }

    @Test func tokensAreRandomHex() {
        let token = CopilotToolBridge.makeToken()
        #expect(token.count == 64)
        #expect(token.allSatisfy { $0.isHexDigit })
        #expect(token != CopilotToolBridge.makeToken())
    }
}

@Suite("Copilot CLI setup")
struct CopilotCLISetupTests {
    @Test func isolatedHomeCopiesOnlyTheSignedInAccount() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "copilot-home-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let user = root.appending(path: "user"), ours = root.appending(path: "ours")
        try FileManager.default.createDirectory(at: user, withIntermediateDirectories: true)
        try """
        // User settings belong in settings.json.
        // This file is managed automatically.
        {"installedPlugins":[{"name":"workiq"}],"lastLoggedInUser":{"host":"https://github.com","login":"octo"},
         "loggedInUsers":[{"host":"https://github.com","login":"octo"}],"trustedFolders":["/x"]}
        """.write(to: user.appending(path: "config.json"), atomically: true, encoding: .utf8)

        CopilotCLI.prepareIsolatedHome(ours, userHome: user)
        let config = try #require(CopilotCLI.parseConfig(String(contentsOf: ours.appending(path: "config.json"), encoding: .utf8)))
        #expect(Set(config.keys) == ["lastLoggedInUser", "loggedInUsers"])
        #expect(config["lastLoggedInUser"]?["login"]?.string == "octo")

        // Copilot's own keys in Nemo's folder survive a refresh.
        try #"{"firstLaunchAt":"2026","lastLoggedInUser":{"login":"old"}}"#
            .write(to: ours.appending(path: "config.json"), atomically: true, encoding: .utf8)
        CopilotCLI.prepareIsolatedHome(ours, userHome: user)
        let refreshed = try #require(CopilotCLI.parseConfig(String(contentsOf: ours.appending(path: "config.json"), encoding: .utf8)))
        #expect(refreshed["firstLaunchAt"]?.string == "2026")
        #expect(refreshed["lastLoggedInUser"]?["login"]?.string == "octo")
    }

    @Test func environmentPointsCopilotAtNemosFolder() {
        let home = URL(filePath: "/tmp/nemo-copilot")
        let environment = CopilotCLI.environment(for: URL(filePath: "/opt/homebrew/bin/copilot"), home: home)
        #expect(environment["COPILOT_HOME"] == "/tmp/nemo-copilot")
        #expect(environment["COPILOT_ALLOW_ALL"] == nil)
        #expect(CopilotCLI.userHome(environment: ["COPILOT_HOME": "/a/b"]).path(percentEncoded: false) == "/a/b")
        #expect(CopilotCLI.baseArguments.contains("--disable-builtin-mcps"))
    }

    @Test func refusesPermissionRequestsWithTheRejectOption() {
        let options: JSONValue = [["optionId": "allow", "kind": "allow_once"], ["optionId": "no", "kind": "reject_once"]]
        #expect(ACPConnection.refusal(options) == ["outcome": "selected", "optionId": "no"])
        #expect(ACPConnection.refusal(nil) == ["outcome": "cancelled"])
    }

    @Test func hidesCLINotices() {
        #expect(CopilotACPClient.event(for: ["sessionUpdate": "agent_message_chunk",
                                             "content": ["type": "text", "text": "Info: Disabled tools: bash"]]) == nil)
    }

    @Test func registersTheBridgeWithAToken() {
        let config = CopilotToolBridge.serverConfig(url: URL(string: "http://127.0.0.1:9/mcp")!, token: "abc")
        #expect(config["name"]?.string == CopilotToolBridge.serverName)
        #expect(config["headers"]?.array?.first?["value"]?.string == "Bearer abc")
    }
}

@Suite("Hosted tool calls")
struct HostedToolCallTests {
    final class Box: @unchecked Sendable {
        let lock = NSLock()
        var replies: [(String, Bool)] = []
        func add(_ reply: (String, Bool)) { lock.withLock { replies.append(reply) } }
    }

    @Test func resolvesOnce() {
        let box = Box()
        let hosted = HostedToolCall(call: AIToolCall(id: "1", name: "x", arguments: "{}")) { box.add(($0, $1)) }
        hosted.resolve("a", isError: false)
        hosted.resolve("b", isError: true)
        #expect(box.replies.count == 1)
        #expect(box.replies.first?.0 == "a")
    }

    @Test func droppedCallsResolveWithAnError() {
        let box = Box()
        do {
            _ = HostedToolCall(call: AIToolCall(id: "1", name: "x", arguments: "{}")) { box.add(($0, $1)) }
        }
        #expect(box.replies.count == 1)
        #expect(box.replies.first?.1 == true)
    }
}
#endif
