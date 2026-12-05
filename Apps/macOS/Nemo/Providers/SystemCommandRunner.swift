import AppKit
import OSLog
import NemoCore

/// Executes built-in system commands.
@MainActor
enum SystemCommandRunner {
    nonisolated private static let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "SystemCommand")

    /// Asks for confirmation when the command requires it. Returns `false` if cancelled.
    static func confirm(_ command: SystemCommand) -> Bool {
        guard let message = command.confirmationMessage else { return true }
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = command.title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: command.title)
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    static func run(_ command: SystemCommand) {
        switch command {
        case .sleep:
            launch("/usr/bin/pmset", ["sleepnow"])
        case .lockScreen:
            lockScreen()
        case .restart:
            appleScript(#"tell application "System Events" to restart"#)
        case .shutDown:
            appleScript(#"tell application "System Events" to shut down"#)
        case .logOut:
            appleScript(#"tell application "System Events" to log out"#)
        case .emptyTrash:
            appleScript(#"tell application "Finder" to empty trash"#)
        case .toggleDarkMode:
            appleScript(#"tell application "System Events" to tell appearance preferences to set dark mode to not dark mode"#)
        case .finderTerminal, .finderEditor, .finderCopyPath, .finderNewFile, .copyMarkdownLink:
            FinderCommands.run(command)
        case .pickColor:
            ScreenTools.pickColor()
        case .captureText:
            ScreenTools.captureText()
        case .toggleWiFi, .toggleBluetooth, .toggleHiddenFiles, .toggleFocus:
            QuickToggleRunner.run(command)
        case .openSettings, .quit, .aiChat:
            // Handled by the app delegate.
            break
        }
    }

    private static func lockScreen() {
        typealias LockFunction = @convention(c) () -> Int32
        if let handle = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY),
           let symbol = dlsym(handle, "SACLockScreenImmediate") {
            _ = unsafeBitCast(symbol, to: LockFunction.self)()
            return
        }
        logger.warning("SACLockScreenImmediate unavailable; using keystroke fallback")
        appleScript(#"tell application "System Events" to keystroke "q" using {control down, command down}"#)
    }

    private static func appleScript(_ source: String) {
        launch("/usr/bin/osascript", ["-e", source])
    }

    private static func launch(_ executable: String, _ arguments: [String]) {
        let process = Process()
        process.executableURL = URL(filePath: executable)
        process.arguments = arguments
        process.terminationHandler = { process in
            if process.terminationStatus != 0 {
                logger.error("\(executable, privacy: .public) exited with \(process.terminationStatus)")
            }
        }
        do {
            try process.run()
        } catch {
            logger.error("Failed to run \(executable, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }
}
