import Foundation
import NemoAI
import NemoCore
import NemoMCP
import OSLog

/// Talks to a local MCP server over its standard input and output.
///
/// The child is launched with a deliberately small environment: `PATH`, `HOME` and whatever the
/// connector was configured with. Nemo's own environment can hold tokens meant for Nemo, and those
/// have no business reaching a third-party program.
final class StdioMCPTransport: MCPTransport, @unchecked Sendable {
    enum Failure: LocalizedError {
        case commandNotFound(String)
        case launchFailed(String)

        var errorDescription: String? {
            switch self {
            case .commandNotFound(let command): "Couldn't find “\(command)”."
            case .launchFailed(let reason): "The connector didn't start: \(reason)"
            }
        }
    }

    private let command: String
    private let arguments: [String]
    private let environment: [String: String]
    private let directory: URL
    private let name: String
    private let log = Logger(subsystem: AppIdentity.bundleIdentifier, category: "mcp")

    private let lock = NSLock()
    private var process: Process?
    private var input: FileHandle?
    private var continuation: AsyncStream<JSONValue>.Continuation?
    private var framer = MCPLineFramer()
    private var isClosed = false

    init(server: MCPServerConfig, store: MCPServerStore) {
        name = server.name
        command = server.command
        arguments = server.arguments
        environment = store.resolvedEnvironment(for: server)
        let path = server.workingDirectory.trimmingCharacters(in: .whitespaces)
        directory = path.isEmpty ? FileManager.default.homeDirectoryForCurrentUser
            : URL(filePath: (path as NSString).expandingTildeInPath)
    }

    func start() async throws -> AsyncStream<JSONValue> {
        let executable = try resolveExecutable()
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = directory
        process.environment = childEnvironment()

        let stdin = Pipe()
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr

        let (stream, continuation) = AsyncStream<JSONValue>.makeStream()
        lock.withLock {
            self.process = process
            self.input = stdin.fileHandleForWriting
            self.continuation = continuation
        }

        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else { handle.readabilityHandler = nil; return }
            self?.receive(chunk)
        }

        // A server's diagnostics go to stderr; keep reading it so it can't fill up and wedge the
        // child, but keep it out of the message stream.
        stderr.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else { handle.readabilityHandler = nil; return }
            guard let text = String(data: chunk, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return }
            self?.logDiagnostic(text)
        }

        // The stream has to end when the child dies, or every pending request would wait forever.
        process.terminationHandler = { [weak self] process in
            self?.log.info("An MCP connector exited with status \(process.terminationStatus)")
            self?.finish()
        }

        do {
            try process.run()
        } catch {
            finish()
            throw Failure.launchFailed(error.localizedDescription)
        }
        return stream
    }

    func send(_ message: JSONValue) async throws {
        let handle = lock.withLock { input }
        guard let handle else { throw Failure.launchFailed("the connector isn't running") }
        var data = Data(message.jsonString.utf8)
        data.append(0x0A)
        try handle.write(contentsOf: data)
    }

    func close() async {
        let process: Process? = lock.withLock {
            guard !isClosed else { return nil }
            isClosed = true
            return self.process
        }
        guard let process else { return }

        // Closing stdin is how an MCP server is asked to shut down; only escalate if it ignores it.
        if let input = lock.withLock({ input }) { try? input.close() }
        guard process.isRunning else { finish(); return }
        process.terminate()
        try? await Task.sleep(for: .seconds(2))
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        finish()
    }

    // MARK: - Private

    private func receive(_ chunk: Data) {
        let (messages, continuation) = lock.withLock {
            (framer.append(chunk), self.continuation)
        }
        for message in messages { continuation?.yield(message) }
    }

    private func logDiagnostic(_ text: String) {
        log.debug("\(self.name, privacy: .public) wrote: \(text, privacy: .private)")
    }

    private func finish() {
        let continuation = lock.withLock { () -> AsyncStream<JSONValue>.Continuation? in
            let continuation = self.continuation
            self.continuation = nil
            self.input = nil
            return continuation
        }
        continuation?.finish()
    }

    private func childEnvironment() -> [String: String] {
        var result = environment
        let inherited = ProcessInfo.processInfo.environment
        result["PATH"] = inherited["PATH"] ?? "/usr/local/bin:/usr/bin:/bin:/opt/homebrew/bin"
        result["HOME"] = inherited["HOME"] ?? FileManager.default.homeDirectoryForCurrentUser.path()
        result["LANG"] = inherited["LANG"] ?? "en_US.UTF-8"
        return result
    }

    /// Accepts either an absolute path or a bare name looked up on `PATH`.
    private func resolveExecutable() throws -> URL {
        let command = command.trimmingCharacters(in: .whitespaces)
        if command.contains("/") {
            let url = URL(filePath: (command as NSString).expandingTildeInPath)
            guard FileManager.default.isExecutableFile(atPath: url.path(percentEncoded: false)) else {
                throw Failure.commandNotFound(command)
            }
            return url
        }
        let search = (childEnvironment()["PATH"] ?? "").split(separator: ":").map(String.init)
        for directory in search {
            let candidate = URL(filePath: directory).appending(path: command)
            if FileManager.default.isExecutableFile(atPath: candidate.path(percentEncoded: false)) {
                return candidate
            }
        }
        throw Failure.commandNotFound(command)
    }
}
