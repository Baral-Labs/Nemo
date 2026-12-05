import AppKit
import OSLog
import NemoCore

/// Opens folders in the user's preferred terminal or code editor.
@MainActor
enum TerminalLauncher {
    struct App: Identifiable, Hashable {
        let bundleID: String
        let name: String
        var id: String { bundleID }
    }

    static let known: [App] = [
        App(bundleID: "com.apple.Terminal", name: "Terminal"),
        App(bundleID: "com.googlecode.iterm2", name: "iTerm"),
        App(bundleID: "com.mitchellh.ghostty", name: "Ghostty"),
        App(bundleID: "dev.warp.Warp-Stable", name: "Warp"),
        App(bundleID: "net.kovidgoyal.kitty", name: "kitty"),
        App(bundleID: "com.github.wez.wezterm", name: "WezTerm"),
        App(bundleID: "org.alacritty", name: "Alacritty"),
    ]

    static var installed: [App] {
        known.filter { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.bundleID) != nil }
    }

    static var preferred: App {
        let id = Preferences.terminalBundleID
        guard let app = known.first(where: { $0.bundleID == id }),
              NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) != nil else { return known[0] }
        return app
    }

    static let knownEditors: [App] = [
        App(bundleID: "com.microsoft.VSCode", name: "Visual Studio Code"),
        App(bundleID: "com.todesktop.230313mzl4w4u92", name: "Cursor"),
        App(bundleID: "dev.zed.Zed", name: "Zed"),
        App(bundleID: "com.exafunction.windsurf", name: "Windsurf"),
        App(bundleID: "com.sublimetext.4", name: "Sublime Text"),
        App(bundleID: "com.panic.Nova", name: "Nova"),
        App(bundleID: "com.microsoft.VSCodeInsiders", name: "VS Code Insiders"),
        App(bundleID: "com.apple.dt.Xcode", name: "Xcode"),
    ]

    static var installedEditors: [App] {
        knownEditors.filter { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.bundleID) != nil }
    }

    static var preferredEditor: App? {
        let installed = installedEditors
        return installed.first { $0.bundleID == Preferences.editorBundleID } ?? installed.first
    }

    private static let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "Terminal")

    /// Opens `path` (or its parent folder when it is a file) in the preferred terminal.
    static func open(_ path: String) {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
        let folder = exists && isDirectory.boolValue ? URL(filePath: path) : URL(filePath: path).deletingLastPathComponent()
        launch(folder, in: preferred)
    }

    /// Opens `folder` in the preferred code editor. Returns `false` when none is installed.
    @discardableResult
    static func openInEditor(_ folder: String) -> Bool {
        guard let editor = preferredEditor else { return false }
        launch(URL(filePath: folder), in: editor)
        return true
    }

    /// Runs `command` in a new Terminal or iTerm window (other terminals aren't scriptable, so Terminal is used).
    /// The command is passed as an argument, never spliced into the script source.
    static func run(command: String) {
        let source: String
        if preferred.bundleID == "com.googlecode.iterm2" {
            source = """
                on run argv
                    tell application "iTerm"
                        activate
                        set newWindow to (create window with default profile)
                        tell current session of newWindow to write text (item 1 of argv)
                    end tell
                end run
                """
        } else {
            source = """
                on run argv
                    tell application "Terminal"
                        activate
                        do script (item 1 of argv)
                    end tell
                end run
                """
        }
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/osascript")
        process.arguments = ["-e", source, command]
        let logger = logger
        process.terminationHandler = { process in
            if process.terminationStatus != 0 {
                logger.error("Run in terminal failed with \(process.terminationStatus)")
            }
        }
        do {
            try process.run()
        } catch {
            logger.error("Run in terminal failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private static func launch(_ folder: URL, in app: App) {
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleID) else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        let logger = logger
        NSWorkspace.shared.open([folder], withApplicationAt: appURL, configuration: configuration) { _, error in
            if let error {
                logger.error("Failed to open \(app.name, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
