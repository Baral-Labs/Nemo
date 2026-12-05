import AppKit
import OSLog
import NemoCore

/// Runs script commands and shortcuts picked from the launcher.
@MainActor
enum ScriptCommandRunner {
    private static let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "Scripts")

    /// Handles a `script:` or `shortcut:` command id; returns false for any other id.
    static func open(id: String) -> Bool {
        if id.hasPrefix(ShortcutCatalog.keyPrefix) {
            runShortcut(String(id.dropFirst(ShortcutCatalog.keyPrefix.count)))
            return true
        }
        guard id.hasPrefix(ScriptCommand.keyPrefix) else { return false }
        let scriptID = String(id.dropFirst(ScriptCommand.keyPrefix.count))
        guard let command = ScriptCommandStore.shared.command(id: scriptID) else {
            HUD.show("Script not found", symbol: "xmark.octagon.fill")
            return true
        }
        run(command)
        return true
    }

    static func run(_ command: ScriptCommand) {
        if command.needsConfirmation, !confirm(command) { return }
        var values: [String] = []
        if !command.arguments.isEmpty {
            guard let input = askArguments(command) else { return }
            switch command.argumentValues(input) {
            case .success(let resolved): values = resolved
            case .failure(let missing):
                let names = missing.arguments.map(\.placeholder).joined(separator: ", ")
                HUD.show("Missing \(names)", symbol: "exclamationmark.triangle.fill")
                return
            }
        }

        let firstLine = (try? String(contentsOfFile: command.scriptPath, encoding: .utf8))?
            .split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        let (executable, arguments) = command.invocation(firstLine: firstLine, arguments: values)
        let environment = environment(for: command)
        let directory = command.currentDirectoryPath
        if command.mode == .fullOutput {
            HUD.show("Running \(command.title)…", symbol: "terminal", duration: 1)
        }
        logger.info("Running script \(command.scriptPath, privacy: .public)")

        Task {
            let output = await Task.detached(priority: .userInitiated) {
                do {
                    return try ProcessRunner.run(executable, arguments, directory: directory, environment: environment)
                } catch {
                    return ScriptOutput(exitCode: 127, stdout: "", stderr: error.localizedDescription)
                }
            }.value
            present(output, for: command)
        }
    }

    private static func present(_ output: ScriptOutput, for command: ScriptCommand) {
        if !output.succeeded {
            logger.error("Script \(command.title, privacy: .public) exited \(output.exitCode): \(output.stderr, privacy: .private)")
        }
        switch command.mode {
        case .fullOutput:
            ScriptOutputWindow.show(title: command.title, output: output)
        case .silent:
            if output.succeeded {
                if !output.lastLine.isEmpty { HUD.show(output.lastLine, symbol: "checkmark.circle.fill") }
            } else {
                HUD.show(output.message, symbol: "xmark.octagon.fill")
            }
        case .compact, .inline:
            HUD.show(
                output.succeeded ? (output.lastLine.isEmpty ? command.title : output.lastLine) : output.message,
                symbol: output.succeeded ? "checkmark.circle.fill" : "xmark.octagon.fill"
            )
        }
    }

    private static func environment(for command: ScriptCommand) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        let extraPath = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        let existing = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        environment["PATH"] = (extraPath + existing.filter { !extraPath.contains($0) }).joined(separator: ":")
        environment["RAYCAST_TITLE"] = command.title
        environment["RAYCAST_MODE"] = command.mode.rawValue
        environment["RAYCAST_COMMAND_ID"] = command.id
        environment["RAYCAST_SCRIPT_PATH"] = command.scriptPath
        environment["RAYCAST_PACKAGE_NAME"] = command.packageName
        return environment
    }

    private static func confirm(_ command: ScriptCommand) -> Bool {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Run \(command.title)?"
        alert.informativeText = command.description ?? command.scriptPath
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Run")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private static func askArguments(_ command: ScriptCommand) -> [String]? {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = command.title
        alert.informativeText = command.description ?? ""
        alert.addButton(withTitle: "Run")
        alert.addButton(withTitle: "Cancel")

        let fields: [NSView] = command.arguments.map { argument in
            switch argument.kind {
            case .dropdown:
                let popup = NSPopUpButton(frame: .zero, pullsDown: false)
                popup.addItems(withTitles: argument.options.map(\.title))
                return popup
            case .password, .text:
                let field = argument.kind == .password ? NSSecureTextField() : NSTextField()
                field.placeholderString = argument.placeholder + (argument.isRequired ? "" : " (optional)")
                return field
            }
        }
        let stack = NSStackView(views: fields)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        let width: CGFloat = 280
        for field in fields { field.widthAnchor.constraint(equalToConstant: width).isActive = true }
        stack.frame = NSRect(x: 0, y: 0, width: width, height: CGFloat(fields.count) * 30)
        alert.accessoryView = stack
        alert.window.initialFirstResponder = fields.first
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }

        return zip(command.arguments, fields).map { argument, view in
            if let popup = view as? NSPopUpButton {
                let index = popup.indexOfSelectedItem
                return argument.options.indices.contains(index) ? argument.options[index].value : ""
            }
            return (view as? NSTextField)?.stringValue ?? ""
        }
    }

    private static func runShortcut(_ name: String) {
        logger.info("Running shortcut \(name, privacy: .public)")
        Task {
            let output = await Task.detached(priority: .userInitiated) {
                (try? ProcessRunner.run("/usr/bin/shortcuts", ["run", name], timeout: 120))
                    ?? ScriptOutput(exitCode: 127, stdout: "", stderr: "Couldn't start shortcuts")
            }.value
            if output.succeeded {
                HUD.show(output.lastLine.isEmpty ? "Ran \(name)" : output.lastLine, symbol: "checkmark.circle.fill")
            } else {
                logger.error("Shortcut \(name, privacy: .public) failed: \(output.stderr, privacy: .private)")
                HUD.show(output.message, symbol: "xmark.octagon.fill")
            }
        }
    }
}

/// A plain window showing a `fullOutput` script's text.
@MainActor
enum ScriptOutputWindow {
    private static var windows: [NSWindow] = []

    static func show(title: String, output: ScriptOutput) {
        let text = output.combined.isEmpty ? (output.succeeded ? "(no output)" : output.message) : output.combined

        let textView = NSTextView()
        textView.isEditable = false
        textView.isSelectable = true
        textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.string = text
        textView.textContainerInset = NSSize(width: 10, height: 10)
        textView.autoresizingMask = [.width]
        let scroll = NSScrollView()
        scroll.documentView = textView
        scroll.hasVerticalScroller = true
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let status = NSTextField(labelWithString: output.succeeded ? "Exit 0" : "Exit \(output.exitCode)")
        status.textColor = output.succeeded ? .secondaryLabelColor : .systemRed
        let copy = NSButton(title: "Copy", target: nil, action: nil)
        let close = NSButton(title: "Close", target: nil, action: nil)
        close.keyEquivalent = "\r"
        let buttons = NSStackView(views: [status, NSView(), copy, close])
        buttons.translatesAutoresizingMaskIntoConstraints = false

        let content = NSView()
        content.addSubview(scroll)
        content.addSubview(buttons)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: content.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            buttons.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 10),
            buttons.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            buttons.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            buttons.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
        ])

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 620, height: 420),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered, defer: false
        )
        window.title = title
        window.contentView = content
        window.isReleasedWhenClosed = false
        window.center()

        let actions = ButtonActions(
            copy: {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                HUD.show("Copied output", symbol: "doc.on.doc")
            },
            close: { [weak window] in window?.close() }
        )
        copy.target = actions
        copy.action = #selector(ButtonActions.copyOutput)
        close.target = actions
        close.action = #selector(ButtonActions.closeWindow)
        objc_setAssociatedObject(window, &ButtonActions.key, actions, .OBJC_ASSOCIATION_RETAIN)

        windows.append(window)
        let windowID = ObjectIdentifier(window)
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
            MainActor.assumeIsolated {
                windows.removeAll { ObjectIdentifier($0) == windowID }
            }
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    private final class ButtonActions: NSObject {
        nonisolated(unsafe) static var key: UInt8 = 0
        let copy: () -> Void
        let close: () -> Void

        init(copy: @escaping () -> Void, close: @escaping () -> Void) {
            self.copy = copy
            self.close = close
        }

        @objc func copyOutput() { copy() }
        @objc func closeWindow() { close() }
    }
}
