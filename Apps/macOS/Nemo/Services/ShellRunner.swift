import Foundation
import OSLog
import NemoCore

/// Runs one shell command at a time in the user's login shell and streams its combined output.
@MainActor
@Observable
final class ShellRunner {
    private(set) var command: String?
    private(set) var output = ShellOutputBuffer()
    private(set) var isRunning = false
    private(set) var exitCode: Int32?
    private(set) var timedOut = false
    private(set) var startedAt: Date?
    private(set) var duration: TimeInterval?

    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var reader: FileHandle?
    @ObservationIgnored private var decoder = UTF8ChunkDecoder()
    @ObservationIgnored private var outputClosed = false
    @ObservationIgnored private var timeoutTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    private static let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "Shell")

    static var shellPath: String {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? ""
        return FileManager.default.isExecutableFile(atPath: shell) ? shell : "/bin/zsh"
    }

    func run(_ command: String, timeout: Int) {
        stop()
        reader?.readabilityHandler = nil
        reader = nil
        generation += 1
        let runID = generation
        self.command = command
        output = ShellOutputBuffer()
        decoder = UTF8ChunkDecoder()
        outputClosed = false
        exitCode = nil
        timedOut = false
        duration = nil
        startedAt = Date()
        isRunning = true

        let process = Process()
        process.executableURL = URL(filePath: Self.shellPath)
        process.arguments = ["-l", "-c", command]
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        let reader = pipe.fileHandleForReading
        // Output and exit arrive on different threads; both hop to the main queue, which keeps
        // chunks in order, and the run finishes once the pipe closes and the shell has exited.
        reader.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.received(data, runID: runID) }
            }
        }
        process.terminationHandler = { [weak self] process in
            let status = process.terminationStatus
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.exited(status: status, runID: runID) }
            }
        }
        do {
            try process.run()
            self.process = process
            self.reader = reader
        } catch {
            reader.readabilityHandler = nil
            Self.logger.error("Shell launch failed: \(error.localizedDescription, privacy: .public)")
            output.append("Couldn't start \(Self.shellPath): \(error.localizedDescription)\n")
            finish(status: 127, runID: runID)
            return
        }
        if timeout > 0 {
            timeoutTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(timeout))
                guard !Task.isCancelled, let self, self.generation == runID, self.isRunning else { return }
                self.timedOut = true
                self.stop()
            }
        }
    }

    /// Asks the command to stop, then kills it if it hasn't after two seconds.
    ///
    /// `Process` starts the shell in its own process group, so signalling the group also stops
    /// pipelines and background jobs it started — including ones that outlive the shell and hold
    /// the output pipe open.
    func stop() {
        timeoutTask?.cancel()
        timeoutTask = nil
        guard isRunning, let process else { return }
        let group = process.processIdentifier
        guard group > 0 else { return }
        kill(-group, SIGTERM)
        Task {
            try? await Task.sleep(for: .seconds(2))
            if kill(-group, 0) == 0 { kill(-group, SIGKILL) }
        }
    }

    private func received(_ data: Data, runID: Int) {
        guard runID == generation, isRunning else { return }
        if data.isEmpty {
            outputClosed = true
            if let process, !process.isRunning { finish(status: process.terminationStatus, runID: runID) }
        } else {
            output.append(decoder.decode(data))
        }
    }

    private func exited(status: Int32, runID: Int) {
        guard runID == generation, isRunning else { return }
        if outputClosed {
            finish(status: status, runID: runID)
            return
        }
        // A background job can inherit the pipe and keep it open after the shell exits; don't wait for it.
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            self?.finish(status: status, runID: runID)
        }
    }

    private func finish(status: Int32, runID: Int) {
        guard runID == generation, isRunning else { return }
        reader?.readabilityHandler = nil
        reader = nil
        let rest = decoder.finish()
        if !rest.isEmpty { output.append(rest) }
        timeoutTask?.cancel()
        timeoutTask = nil
        process = nil
        isRunning = false
        exitCode = status
        duration = startedAt.map { Date().timeIntervalSince($0) }
    }
}
