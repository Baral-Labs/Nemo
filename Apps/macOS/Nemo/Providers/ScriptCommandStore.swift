import AppKit
import OSLog
import NemoCore

/// Discovers Raycast-format script commands and Shortcuts.app shortcuts for the root search.
@MainActor
final class ScriptCommandStore {
    static let shared = ScriptCommandStore()

    private let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "Scripts")
    private(set) var commands: [ScriptCommand] = []
    private(set) var shortcuts: [String] = []
    private var lastRefresh: Date?
    private var isRefreshing = false
    private var handlers: [() -> Void] = []

    static var defaultFolder: URL {
        let url = AppPaths.supportDirectory.appending(path: "Script Commands", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Folders scanned automatically, including the usual Raycast locations.
    static var builtInFolders: [String] {
        let home = NSHomeDirectory()
        return [defaultFolder.path(percentEncoded: false)] + [
            "raycast/script-commands", "raycast/scripts", ".raycast/script-commands", ".config/raycast/script-commands",
        ].map { "\(home)/\($0)" }
    }

    var items: [SearchItem] {
        commands.map(\.searchItem) + shortcuts.map(ShortcutCatalog.searchItem(name:))
    }

    func onChange(_ handler: @escaping () -> Void) {
        handlers.append(handler)
    }

    func command(id: String) -> ScriptCommand? {
        commands.first { $0.id == id }
    }

    func refreshIfNeeded(interval: TimeInterval = 12) {
        if let lastRefresh, Date.now.timeIntervalSince(lastRefresh) < interval { return }
        refresh()
    }

    func refresh() {
        guard !isRefreshing else { return }
        isRefreshing = true
        lastRefresh = .now
        let folders = Self.builtInFolders + Preferences.scriptFolders
        let managedFolder = Self.defaultFolder.path(percentEncoded: false)
        Task {
            async let scanned = Task.detached(priority: .utility) { Self.scan(folders, managedFolder: managedFolder) }.value
            async let listed = Task.detached(priority: .utility) { Self.listShortcuts() }.value
            let (commands, shortcuts) = await (scanned, listed)
            isRefreshing = false
            guard commands != self.commands || shortcuts != self.shortcuts else { return }
            logger.info("Found \(commands.count) script commands, \(shortcuts.count) shortcuts")
            self.commands = commands
            self.shortcuts = shortcuts
            handlers.forEach { $0() }
        }
    }

    /// Writes a starter script to the default folder and returns its URL.
    func createTemplate() -> URL? {
        let folder = Self.defaultFolder
        var url = folder.appending(path: "custom-script-command.sh")
        var sequence = 2
        while FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
            url = folder.appending(path: "custom-script-command-\(sequence).sh")
            sequence += 1
        }
        let title = "Custom Script Command" + (sequence > 2 ? " \(sequence - 1)" : "")
        let source = """
        #!/bin/bash

        # Required parameters:
        # @raycast.schemaVersion 1
        # @raycast.title \(title)
        # @raycast.mode compact

        # Optional parameters:
        # @raycast.packageName Nemo
        # @raycast.icon 💡
        # @raycast.argument1 { "type": "text", "placeholder": "Name", "optional": true }

        # Documentation:
        # @raycast.description Describe what this command does

        echo "Hello ${1:-from \(title)}"

        """
        do {
            try source.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path(percentEncoded: false))
        } catch {
            logger.error("Couldn't create script: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        refresh()
        return url
    }

    private nonisolated static func scan(_ folders: [String], managedFolder: String) -> [ScriptCommand] {
        var seen = Set<String>()
        var commands: [ScriptCommand] = []
        let fileManager = FileManager.default
        for folder in folders {
            var stack = [URL(filePath: folder, directoryHint: .isDirectory)]
            while let directory = stack.popLast() {
                guard let entries = try? fileManager.contentsOfDirectory(
                    at: directory, includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .fileSizeKey]
                ) else { continue }
                for entry in entries where ScriptCommand.isCandidate(fileName: entry.lastPathComponent) {
                    let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .fileSizeKey])
                    if values?.isDirectory == true {
                        stack.append(entry)
                    } else if values?.isRegularFile == true, (values?.fileSize ?? 0) < 1_000_000,
                              let command = parse(entry, managedFolder: managedFolder), seen.insert(command.id).inserted {
                        commands.append(command)
                    }
                }
            }
        }
        return commands.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    /// Reads only the header, where `@raycast.*` metadata lives.
    private nonisolated static func parse(_ url: URL, managedFolder: String) -> ScriptCommand? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 16_384),
              let source = String(data: data, encoding: .utf8)
        else { return nil }
        return ScriptCommand.parse(source: source, path: url.path(percentEncoded: false), managedFolder: managedFolder)
    }

    private nonisolated static func listShortcuts() -> [String] {
        guard let result = try? ProcessRunner.run("/usr/bin/shortcuts", ["list"], timeout: 10), result.exitCode == 0 else { return [] }
        return ShortcutCatalog.names(fromListOutput: result.stdout)
    }
}

/// Runs a subprocess to completion with a timeout and an output cap.
enum ProcessRunner {
    struct Failure: Error {}

    nonisolated static func run(
        _ executable: String,
        _ arguments: [String],
        directory: String? = nil,
        environment: [String: String]? = nil,
        timeout: TimeInterval = 60,
        maxOutput: Int = 2 * 1024 * 1024
    ) throws -> ScriptOutput {
        let process = Process()
        process.executableURL = URL(filePath: executable)
        process.arguments = arguments
        if let directory, FileManager.default.fileExists(atPath: directory) {
            process.currentDirectoryURL = URL(filePath: directory, directoryHint: .isDirectory)
        }
        if let environment { process.environment = environment }
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        process.standardInput = FileHandle.nullDevice

        let collector = OutputCollector(limit: maxOutput)
        // Signalled once per pipe at end of file.
        let drained = DispatchSemaphore(value: 0)
        for (pipe, isError) in [(stdout, false), (stderr, true)] {
            pipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty {
                    handle.readabilityHandler = nil
                    drained.signal()
                } else {
                    collector.append(data, error: isError)
                }
            }
        }

        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do {
            try process.run()
        } catch {
            stdout.fileHandleForReading.readabilityHandler = nil
            stderr.fileHandleForReading.readabilityHandler = nil
            throw error
        }
        let pid = process.processIdentifier
        var timedOut = false
        if finished.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            // `Process` makes the child a process-group leader; signal the group so pipelines and
            // background jobs it started stop too.
            if kill(-pid, SIGTERM) != 0 { process.terminate() }
            if finished.wait(timeout: .now() + 2) == .timedOut {
                if kill(-pid, SIGKILL) != 0 { kill(pid, SIGKILL) }
                _ = finished.wait(timeout: .now() + 1)
            }
        }
        // A background job can inherit the pipes and keep them open after the child exits; don't wait for it.
        let drainDeadline = DispatchTime.now() + 1
        if drained.wait(timeout: drainDeadline) == .success { _ = drained.wait(timeout: drainDeadline) }
        stdout.fileHandleForReading.readabilityHandler = nil
        stderr.fileHandleForReading.readabilityHandler = nil

        let (out, err) = collector.strings
        if timedOut {
            return ScriptOutput(exitCode: 124, stdout: out, stderr: err + "\nTimed out after \(Int(timeout))s")
        }
        return ScriptOutput(exitCode: process.terminationStatus, stdout: out, stderr: err)
    }

    private final class OutputCollector: @unchecked Sendable {
        private let lock = NSLock()
        private var out = Data()
        private var err = Data()
        private let limit: Int

        init(limit: Int) { self.limit = limit }

        func append(_ data: Data, error: Bool) {
            guard !data.isEmpty else { return }
            lock.withLock {
                let room = limit - out.count - err.count
                guard room > 0 else { return }
                if error { err.append(data.prefix(room)) } else { out.append(data.prefix(room)) }
            }
        }

        var strings: (String, String) {
            lock.withLock { (String(decoding: out, as: UTF8.self), String(decoding: err, as: UTF8.self)) }
        }
    }
}
