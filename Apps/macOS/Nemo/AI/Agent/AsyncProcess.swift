import Foundation

/// Runs a command off the main thread with a timeout and an output cap, terminating it when the calling task is cancelled.
enum AsyncProcess {
    struct Output: Sendable {
        var text: String
        var status: Int32
        var timedOut: Bool
        var truncated: Bool
    }

    /// How long a terminated command gets to exit before it is killed outright.
    static let killGrace: TimeInterval = 2

    /// Standard output and error are merged in the order they arrive.
    ///
    /// The run ends when the child exits, not when the pipe closes: a command that leaves a
    /// background process behind (`foo &`) hands it the same pipe, and waiting for end of file
    /// there would never return.
    static func run(_ executable: String, _ arguments: [String], directory: URL? = nil,
                    timeout: TimeInterval, maxBytes: Int = 64_000) async throws -> Output {
        let process = Process()
        process.executableURL = URL(filePath: executable)
        process.arguments = arguments
        if let directory { process.currentDirectoryURL = directory }
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        let box = ProcessBox(process)
        let collector = OutputCollector(maxBytes: maxBytes)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Output, Error>) in
                let resumer = Resumer(continuation)
                let handle = pipe.fileHandleForReading

                // Keep draining past the cap so the child never blocks on a full pipe.
                handle.readabilityHandler = { handle in
                    let chunk = handle.availableData
                    if chunk.isEmpty {
                        handle.readabilityHandler = nil
                    } else {
                        collector.append(chunk)
                    }
                }

                process.terminationHandler = { process in
                    box.finish()
                    handle.readabilityHandler = nil
                    collector.drain(handle)
                    try? handle.close()
                    let (text, truncated) = collector.finish()
                    resumer.resume(returning: Output(text: text, status: process.terminationStatus,
                                                     timedOut: box.timedOut, truncated: truncated))
                }

                do {
                    try process.run()
                } catch {
                    handle.readabilityHandler = nil
                    process.terminationHandler = nil
                    resumer.resume(throwing: error)
                    return
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                    box.terminate(timedOut: true)
                }
            }
        } onCancel: {
            box.terminate(timedOut: false)
        }
    }

    /// Resumes a continuation exactly once, whatever order the handlers fire in.
    private final class Resumer: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Output, Error>?

        init(_ continuation: CheckedContinuation<Output, Error>) { self.continuation = continuation }

        private func take() -> CheckedContinuation<Output, Error>? {
            lock.withLock {
                defer { continuation = nil }
                return continuation
            }
        }

        func resume(returning output: Output) { take()?.resume(returning: output) }
        func resume(throwing error: Error) { take()?.resume(throwing: error) }
    }

    /// Collects merged output from the reader queue, keeping at most `maxBytes`.
    private final class OutputCollector: @unchecked Sendable {
        private let lock = NSLock()
        private let maxBytes: Int
        private var data = Data()
        private var total = 0

        init(maxBytes: Int) { self.maxBytes = maxBytes }

        func append(_ chunk: Data) {
            lock.withLock {
                total += chunk.count
                if data.count < maxBytes { data.append(chunk.prefix(maxBytes - data.count)) }
            }
        }

        /// Reads whatever is already buffered in the pipe without blocking, for the output the
        /// child wrote just before it exited.
        func drain(_ handle: FileHandle) {
            let descriptor = handle.fileDescriptor
            let flags = fcntl(descriptor, F_GETFL)
            guard flags != -1, fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) != -1 else { return }
            var buffer = [UInt8](repeating: 0, count: 16_384)
            while true {
                let count = buffer.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, $0.count) }
                if count > 0 {
                    append(Data(buffer.prefix(count)))
                } else if count == -1 && errno == EINTR {
                    continue
                } else {
                    break
                }
            }
        }

        func finish() -> (text: String, truncated: Bool) {
            lock.withLock { (String(decoding: data, as: UTF8.self), total > maxBytes) }
        }
    }
}

private final class ProcessBox: @unchecked Sendable {
    private let lock = NSLock()
    private let process: Process
    private var didTimeOut = false
    private var didFinish = false

    init(_ process: Process) { self.process = process }

    var timedOut: Bool { lock.withLock { didTimeOut } }

    /// Records that the child exited, so a late timeout cannot signal a recycled process id.
    func finish() { lock.withLock { didFinish = true } }

    /// Asks the child to stop, then kills it if it ignores the request.
    func terminate(timedOut: Bool) {
        let identifier: pid_t? = lock.withLock {
            guard !didFinish, process.isRunning else { return nil }
            if timedOut { didTimeOut = true }
            process.terminate()
            return process.processIdentifier
        }
        guard let identifier else { return }
        DispatchQueue.global().asyncAfter(deadline: .now() + AsyncProcess.killGrace) { [weak self] in
            guard let self else { return }
            lock.withLock {
                guard !didFinish, process.isRunning else { return }
                kill(identifier, SIGKILL)
            }
        }
    }
}
