import AppKit
import ApplicationServices
import OSLog
import NemoAI
import NemoCore

/// Runs an `AICommand`: gathers the selection, clipboard, browser tab and argument its prompt uses,
/// then shows, pastes, replaces or copies the answer.
@MainActor
final class AICommandRunner {
    private static let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "AI")

    /// Streams a `.show` command's answer in the launcher.
    var showInLauncher: (_ prompt: String, _ model: AIModelRef) -> Void = { _, _ in }
    var openAISettings: () -> Void = {}

    private var task: Task<Void, Never>?

    /// Runs the enabled command with `id` from the launcher. Returns `false` when there's no such command.
    @discardableResult
    func run(id: String) -> Bool {
        guard let command = AISettings.shared.configuration.allCommands.first(where: { $0.id == id }) else { return false }
        run(command)
        return true
    }

    /// Runs the enabled command with `id` for a `nemo://` link. Any app or web page can open one,
    /// so the user confirms first. Returns `false` when there's no such command.
    @discardableResult
    func runFromLink(id: String) -> Bool {
        guard let command = AISettings.shared.configuration.allCommands.first(where: { $0.id == id }) else { return false }
        run(command, confirm: true)
        return true
    }

    func run(_ command: AICommand, confirm: Bool = false) {
        task?.cancel()
        guard AISettings.shared.isConfigured else {
            openAISettings()
            return
        }
        let resolved: (provider: AIProviderConfig, model: String)
        do {
            resolved = try AISettings.shared.configuration.resolveModel(for: command)
        } catch {
            HUD.show(error.localizedDescription, symbol: "exclamationmark.triangle.fill", duration: 4)
            return
        }
        let model = AIModelRef(providerID: resolved.provider.id, modelID: resolved.model)
        let template = command.template
        let writesBack = command.output == .replace || command.output == .paste
        let needsRead = template.needsSelection && !PasteSimulator.canReadAccessibility && !PasteSimulator.canPostEvents
        if needsRead || (writesBack && !PasteSimulator.canPostEvents) {
            PasteSimulator.requestAccess()
            HUD.show("Allow Nemo under Privacy & Security › Accessibility (or Device Control) to use “\(command.name)”.",
                     symbol: "lock.fill", duration: 4)
            return
        }
        let target = Self.targetApp()
        Self.logger.info("Running AI command \(command.id, privacy: .private) for \(target?.bundleIdentifier ?? "none", privacy: .private)")

        task = Task {
            if confirm {
                guard Self.confirmLink(command, provider: resolved.provider, model: resolved.model) else { return }
                if let target {
                    target.activate()
                    try? await Task.sleep(for: .milliseconds(200))
                }
            }
            var context = PromptContext()
            if template.needsSelection {
                context.selection = await SelectionReader.selectedText(in: target)
            }
            if template.needsClipboard {
                context.clipboard = NSPasteboard.general.string(forType: .string)
            }
            if template.needsBrowserTab {
                context.browserTab = await Self.browserTab(preferring: target)
            }
            guard !Task.isCancelled else { return }
            if template.needsArgument {
                let argument = Self.askArgument(for: command)
                if writesBack, let target {
                    target.activate()
                    try? await Task.sleep(for: .milliseconds(200))
                }
                guard let argument else { return }
                context.argument = argument
            }
            if let missing = template.missing(in: context).first {
                HUD.show(Self.message(forMissing: missing), symbol: "exclamationmark.triangle.fill", duration: 2.5)
                return
            }
            let prompt = template.render(context)
            if command.output == .show {
                showInLauncher(prompt, model)
            } else {
                await answerInBackground(command, prompt: prompt, model: model, target: target)
            }
        }
    }

    // MARK: Background answers

    private func answerInBackground(_ command: AICommand, prompt: String, model: AIModelRef, target: NSRunningApplication?) async {
        HUD.show("\(command.name)…", symbol: "sparkles", duration: 300)
        let answer: String
        do {
            let (client, modelID, _) = try AISettings.shared.client(for: model)
            var text = ""
            let request = ChatRequest(model: modelID, system: AICommand.systemPrompt, messages: [.user(prompt)])
            for try await event in client.stream(request) {
                if case .text(let chunk) = event { text += chunk }
            }
            answer = text.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            Self.logger.error("AI command failed: \(error.localizedDescription, privacy: .private)")
            HUD.show(error.localizedDescription, symbol: "exclamationmark.triangle.fill", duration: 4)
            return
        }
        guard !Task.isCancelled else { return }
        guard !answer.isEmpty else {
            HUD.show("The model returned no answer.", symbol: "exclamationmark.triangle.fill", duration: 2.5)
            return
        }

        let canPaste = command.output != .copy && target.map(Self.isFrontmost) == true
        guard canPaste else {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(answer, forType: .string)
            HUD.show(command.output == .copy ? "Copied answer" : "Copied answer — the app changed, so it wasn't pasted",
                     symbol: "doc.on.doc.fill", duration: command.output == .copy ? 1.6 : 3)
            return
        }
        await Self.paste(answer)
        HUD.show(command.output == .replace ? "Replaced selection" : "Pasted answer", duration: 1.2)
    }

    /// Pastes `text` into the frontmost app through the pasteboard, then restores what was there.
    static func paste(_ text: String) async {
        await ClipboardService.shared.withoutRecording {
            let pasteboard = NSPasteboard.general
            let snapshot = PasteboardSnapshot(pasteboard)
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            pasteboard.setData(Data(), forType: .transient)
            PasteSimulator.pasteToFrontApp()
            try? await Task.sleep(for: .milliseconds(600))
            snapshot.restore(to: pasteboard)
        }
    }

    // MARK: Context

    /// The app the user was in: the frontmost app, unless that's Nemo itself.
    static func targetApp() -> NSRunningApplication? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        return app
    }

    private static func isFrontmost(_ app: NSRunningApplication) -> Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
    }

    /// "Title — URL" of the active tab, preferring the browser the user was in.
    private static func browserTab(preferring app: NSRunningApplication?) async -> String? {
        await BrowserTabsService.shared.activeTab(preferring: app?.bundleIdentifier).map { $0.title.isEmpty ? $0.url : "\($0.title) — \($0.url)" }
    }

    /// Says what a linked command will read, where it sends it and what it does with the answer.
    private static func confirmLink(_ command: AICommand, provider: AIProviderConfig, model: String) -> Bool {
        let template = command.template
        let reads = [
            template.needsSelection ? "your selected text" : nil,
            template.needsClipboard ? "your clipboard" : nil,
            template.needsBrowserTab ? "the current browser tab" : nil,
        ].compactMap { $0 }
        var lines = ["A link asked Nemo to run this AI command."]
        if !reads.isEmpty { lines.append("It reads \(reads.formatted(.list(type: .and))).") }
        lines.append("Sends to: \(provider.name) · \(model)")
        lines.append("Answer: \(command.output.displayName)")
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Run “\(command.name)”?"
        alert.informativeText = lines.joined(separator: "\n")
        alert.addButton(withTitle: "Run")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private static func askArgument(for command: AICommand) -> String? {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = command.name
        alert.informativeText = command.template.placeholders.contains(.selection) ? "Applies to the selected text." : ""
        alert.addButton(withTitle: "Run")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.placeholderString = command.id == "builtin.translate" ? "Language, e.g. French" : "Input"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let value = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    private static func message(forMissing placeholder: PromptTemplate.Placeholder) -> String {
        switch placeholder {
        case .selection: "Select some text first."
        case .clipboard: "The clipboard has no text."
        case .browserTab: "No browser tab found. Allow Nemo to control your browser in Privacy & Security › Automation."
        case .argument, .query: "This command needs an input."
        case .date: "Missing date."
        }
    }
}

/// Reads the selected text in another app: Accessibility first, then a simulated ⌘C.
@MainActor
enum SelectionReader {
    /// `copyFallback: false` reads only through Accessibility, for callers where the keystroke would hit the wrong app.
    static func selectedText(in app: NSRunningApplication?, copyFallback: Bool = true) async -> String? {
        guard let app else { return nil }
        if PasteSimulator.canReadAccessibility,
           let text = accessibilitySelection(pid: app.processIdentifier), !text.isEmpty { return text }
        return copyFallback && PasteSimulator.canPostEvents ? await copySelection() : nil
    }

    private static func accessibilitySelection(pid: pid_t) -> String? {
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, 0.25)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        var selected: CFTypeRef?
        guard AXUIElementCopyAttributeValue(focused as! AXUIElement, kAXSelectedTextAttribute as CFString, &selected) == .success
        else { return nil }
        return selected as? String
    }

    /// Simulates ⌘C, reads what landed on the pasteboard and puts the old contents back.
    private static func copySelection() async -> String? {
        await ClipboardService.shared.withoutRecording {
            let pasteboard = NSPasteboard.general
            let snapshot = PasteboardSnapshot(pasteboard)
            let before = pasteboard.changeCount
            let source = CGEventSource(stateID: .combinedSessionState)
            let keyC: CGKeyCode = 8
            let down = CGEvent(keyboardEventSource: source, virtualKey: keyC, keyDown: true)
            let up = CGEvent(keyboardEventSource: source, virtualKey: keyC, keyDown: false)
            down?.flags = .maskCommand
            up?.flags = .maskCommand
            down?.post(tap: .cghidEventTap)
            up?.post(tap: .cghidEventTap)
            for _ in 0..<10 where pasteboard.changeCount == before {
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard pasteboard.changeCount != before else { return nil }
            let text = pasteboard.string(forType: .string)
            snapshot.restore(to: pasteboard)
            return text
        }
    }
}

/// Every item and type on a pasteboard, so a borrowed pasteboard can be put back.
struct PasteboardSnapshot {
    private let items: [[(NSPasteboard.PasteboardType, Data)]]

    init(_ pasteboard: NSPasteboard) {
        items = (pasteboard.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        }
    }

    /// Puts the contents back, marked transient so clipboard managers don't record them a second time.
    func restore(to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        let restored = items.map { entries in
            let item = NSPasteboardItem()
            for (type, data) in entries { item.setData(data, forType: type) }
            return item
        }
        guard let first = restored.first else { return }
        first.setData(Data(), forType: .transient)
        pasteboard.writeObjects(restored)
    }
}

extension NSPasteboard.PasteboardType {
    /// nspasteboard.org marker: a temporary write that clipboard managers shouldn't record.
    static let transient = Self("org.nspasteboard.TransientType")
}
