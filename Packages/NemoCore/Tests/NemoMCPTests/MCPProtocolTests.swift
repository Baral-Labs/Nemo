import Foundation
import NemoAI
import Testing

@testable import NemoMCP

@Suite("MCP message decoding")
struct MCPProtocolTests {
    @Test("A result is read as a response")
    func response() throws {
        let value: JSONValue = ["jsonrpc": "2.0", "id": 7, "result": ["ok": true]]
        guard case .response(let id, let result) = try #require(MCP.Incoming(value)) else {
            Issue.record("not a response"); return
        }
        #expect(id == .number(7))
        #expect(try result.get()["ok"]?.bool == true)
    }

    @Test("An error object becomes a failure, not an empty result")
    func errorResponse() throws {
        let value: JSONValue = ["jsonrpc": "2.0", "id": "abc",
                                "error": ["code": -32602, "message": "Bad params"]]
        guard case .response(let id, let result) = try #require(MCP.Incoming(value)) else {
            Issue.record("not a response"); return
        }
        #expect(id == .string("abc"))
        guard case .failure(let failure) = result else { Issue.record("expected failure"); return }
        #expect(failure.code == -32602)
        #expect(failure.message == "Bad params")
    }

    @Test("A message with a method and no id is a notification")
    func notification() throws {
        let value: JSONValue = ["jsonrpc": "2.0", "method": "notifications/tools/list_changed"]
        guard case .notification(let method, _) = try #require(MCP.Incoming(value)) else {
            Issue.record("not a notification"); return
        }
        #expect(method == "notifications/tools/list_changed")
    }

    @Test("A message with both a method and an id is a server request")
    func serverRequest() throws {
        let value: JSONValue = ["jsonrpc": "2.0", "id": 1, "method": "sampling/createMessage"]
        guard case .request(_, let method) = try #require(MCP.Incoming(value)) else {
            Issue.record("not a request"); return
        }
        #expect(method == "sampling/createMessage")
    }

    @Test("A message with neither is rejected")
    func garbage() {
        #expect(MCP.Incoming(["jsonrpc": "2.0"]) == nil)
    }

    @Test("Requests carry the id, method and params")
    func requestEnvelope() {
        let value = MCP.request(id: .number(3), method: "tools/list", parameters: ["cursor": "x"])
        #expect(value["jsonrpc"]?.string == "2.0")
        #expect(value["id"]?.int == 3)
        #expect(value["method"]?.string == "tools/list")
        #expect(value["params"]?["cursor"]?.string == "x")
    }
}

@Suite("MCP payload decoding")
struct MCPPayloadTests {
    @Test("Server info survives missing optional fields")
    func serverInfo() {
        let info = MCPServerInfo(["protocolVersion": "2025-06-18",
                                  "serverInfo": ["name": "Things"],
                                  "capabilities": ["tools": ["listChanged": true]]])
        #expect(info.name == "Things")
        #expect(info.version == nil)
        #expect(info.toolListChanges)
    }

    @Test("A tool without a schema still gets a valid object schema")
    func toolWithoutSchema() throws {
        let tool = try #require(MCPToolDescriptor(["name": "ping", "description": "Pings"]))
        #expect(tool.title == "ping")
        #expect(tool.inputSchema["type"]?.string == "object")
    }

    @Test("A tool without a name is dropped")
    func namelessTool() {
        #expect(MCPToolDescriptor(["description": "nope"]) == nil)
        #expect(MCPToolDescriptor(["name": ""]) == nil)
    }

    @Test("Text blocks are joined and non-text blocks are described")
    func toolResultContent() {
        let result = MCPToolResult(["content": [
            ["type": "text", "text": "first"],
            ["type": "image", "mimeType": "image/png", "data": "ignored"],
            ["type": "text", "text": "second"],
        ]])
        #expect(result.text == "first\n[image returned: image/png]\nsecond")
        #expect(!result.isError)
    }

    @Test("Structured content is used when there are no blocks")
    func structuredResult() {
        let result = MCPToolResult(["structuredContent": ["count": 2]])
        #expect(result.text.contains("\"count\""))
    }

    @Test("isError is carried through")
    func errorResult() {
        let result = MCPToolResult(["isError": true, "content": [["type": "text", "text": "nope"]]])
        #expect(result.isError)
        #expect(result.text == "nope")
    }
}

@Suite("MCP line framing")
struct MCPLineFramerTests {
    @Test("Messages split across chunks are reassembled")
    func partialChunks() {
        var framer = MCPLineFramer()
        #expect(framer.append(Data(#"{"jsonrpc":"2.0","#.utf8)).isEmpty)
        let messages = framer.append(Data("\"id\":1}\n".utf8))
        #expect(messages.count == 1)
        #expect(messages.first?["id"]?.int == 1)
    }

    @Test("Several messages in one chunk all come back, in order")
    func multipleMessages() {
        var framer = MCPLineFramer()
        let messages = framer.append(Data("{\"id\":1}\n{\"id\":2}\r\n".utf8))
        #expect(messages.map { $0["id"]?.int } == [1, 2])
    }

    @Test("Stray non-JSON output is ignored instead of killing the session")
    func garbageLines() {
        var framer = MCPLineFramer()
        let messages = framer.append(Data("warning: starting up\n\n{\"id\":9}\n".utf8))
        #expect(messages.count == 1)
        #expect(messages.first?["id"]?.int == 9)
    }

    @Test("A server that never sends a newline can't grow the buffer without bound")
    func runawayLine() {
        var framer = MCPLineFramer(maxLineBytes: 64)
        #expect(framer.append(Data(repeating: 0x41, count: 1024)).isEmpty)
        // The oversized partial line was dropped, so the next complete line still parses.
        let messages = framer.append(Data("{\"id\":1}\n".utf8))
        #expect(messages.count == 1)
    }
}
