import Foundation

/// Runs AppleScript in `osascript` off the main thread, so a hung target app can't block Nemo.
enum AppleScriptRunner {
    enum Result: Sendable {
        case success(String)
        case failure(String)

        var output: String? {
            if case .success(let output) = self { output } else { nil }
        }
    }

    static func run(_ source: String, timeout: TimeInterval) async -> Result {
        await run(source, arguments: [], timeout: timeout)
    }

    static func run(_ source: String, arguments: [String], timeout: TimeInterval) async -> Result {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(filePath: "/usr/bin/osascript")
                process.arguments = ["-e", source] + (arguments.isEmpty ? [] : ["--"] + arguments)
                let output = Pipe(), errors = Pipe()
                process.standardOutput = output
                process.standardError = errors
                do {
                    try process.run()
                } catch {
                    continuation.resume(returning: .failure(error.localizedDescription))
                    return
                }
                let timer = DispatchWorkItem { if process.isRunning { process.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
                let data = output.fileHandleForReading.readDataToEndOfFile()
                let errorData = errors.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                timer.cancel()
                if process.terminationStatus == 0 {
                    continuation.resume(returning: .success(String(decoding: data, as: UTF8.self)))
                } else {
                    let message = String(decoding: errorData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    continuation.resume(returning: .failure(message.isEmpty ? "exit \(process.terminationStatus)" : message))
                }
            }
        }
    }
}
