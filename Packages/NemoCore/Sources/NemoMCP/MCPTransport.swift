import Foundation
import NemoAI

/// A two-way channel to one MCP server.
///
/// The client owns the lifecycle: it calls `start()` once, reads the returned stream until it ends,
/// and calls `close()` exactly once. Implementations must finish the stream when the connection
/// drops so the client can fail everything still in flight.
public protocol MCPTransport: Sendable {
    /// Opens the connection and returns the messages the server sends, in order.
    func start() async throws -> AsyncStream<JSONValue>
    func send(_ message: JSONValue) async throws
    /// Shuts the connection down. Must be safe to call more than once, and while `start()` is in flight.
    func close() async
}

/// Splits a byte stream into newline-delimited JSON messages.
///
/// MCP's stdio framing is one JSON object per line, so anything that isn't a complete line is held
/// until the rest arrives. A line that doesn't parse is dropped: servers are known to print stray
/// diagnostics on stdout, and killing the session over one bad line is worse than ignoring it.
public struct MCPLineFramer: Sendable {
    private var buffer = Data()
    /// Guards against a server that never sends a newline, which would otherwise grow without bound.
    private let maxLineBytes: Int

    public init(maxLineBytes: Int = 8 * 1024 * 1024) {
        self.maxLineBytes = maxLineBytes
    }

    /// Appends bytes and returns every complete message they finished.
    public mutating func append(_ data: Data) -> [JSONValue] {
        buffer.append(data)
        var messages: [JSONValue] = []
        while let newline = buffer.firstIndex(of: 0x0a) {
            let line = buffer[buffer.startIndex..<newline]
            buffer = buffer[buffer.index(after: newline)...]
            if let message = Self.decode(line) { messages.append(message) }
        }
        // Reset the index base so repeated slicing doesn't keep the consumed prefix alive.
        buffer = Data(buffer)
        if buffer.count > maxLineBytes { buffer.removeAll(keepingCapacity: false) }
        return messages
    }

    private static func decode(_ line: Data) -> JSONValue? {
        let trimmed = line.last == 0x0d ? line.dropLast() : line
        guard !trimmed.isEmpty,
              let object = try? JSONSerialization.jsonObject(with: Data(trimmed)) as? [String: Any]
        else { return nil }
        return JSONValue(any: object)
    }
}
