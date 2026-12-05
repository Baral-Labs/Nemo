import AppKit
import Quartz
import SwiftUI

/// Shows, hides and routes keyboard input for the launcher panel.
@MainActor
final class LauncherController: NSObject, NSWindowDelegate {
    let model: LauncherModel
    private let panel = LauncherPanel()
    private var keyMonitor: Any?
    private var lastHiddenAt: Date?
    private var isPositioning = false
    private let quickLook = QuickLookController()

    init(model: LauncherModel) {
        self.model = model
        super.init()

        let hosting = NSHostingView(rootView: LauncherView(model: model))
        hosting.sizingOptions = []
        hosting.wantsLayer = true
        hosting.layer?.cornerRadius = LauncherTheme.cornerRadius
        hosting.layer?.cornerCurve = .continuous
        hosting.layer?.masksToBounds = true
        panel.contentView = LauncherTheme.makeBackground(containing: hosting)
        panel.appearance = LauncherTheme.appearance
        panel.delegate = self

        model.hidePanel = { [weak self] in self?.hide() }
        model.quickLook = { [weak self] url in
            guard let self else { return }
            self.quickLook.toggle(url, over: self.panel)
        }
        model.selectionChanged = { [weak self] in
            guard let self else { return }
            self.quickLook.update(self.model.selectedFileURL)
        }
    }

    var isVisible: Bool { panel.isVisible }

    func toggle() {
        isVisible ? hide() : show()
    }

    /// Opens the launcher in `scope`, or hides it when that scope is already showing.
    func toggle(scope: String) {
        if isVisible, model.activeScope?.id == scope {
            hide()
        } else {
            show(scope: scope)
        }
    }

    func show(query: String? = nil, scope: String? = nil) {
        if query != nil || scope != nil {
            show { $0.start(query: query ?? "", scopeID: scope) }
        } else {
            show(prepare: nil)
        }
    }

    /// Shows the launcher for a `nemo://search` link.
    func showFromLink(query: String, scope: String?) {
        show { $0.startFromLink(query: query, scopeID: scope) }
    }

    /// `prepare` sets up the model; without it the launcher pops to root or refreshes.
    private func show(prepare: ((LauncherModel) -> Void)?) {
        model.willShow()
        if let prepare {
            prepare(model)
        } else if shouldPopToRoot {
            model.reset()
        } else {
            model.refresh(keepSelection: true)
        }
        isPositioning = true
        panel.positionOnActiveScreen()
        isPositioning = false
        panel.appearance = LauncherTheme.appearance
        panel.makeKeyAndOrderFront(nil)
        panel.invalidateShadow()
        installKeyMonitor()
    }

    func hide() {
        guard panel.isVisible else { return }
        model.isShowingActions = false
        quickLook.close()
        panel.orderOut(nil)
        lastHiddenAt = Date()
        removeKeyMonitor()
    }

    private var shouldPopToRoot: Bool {
        let seconds = Preferences.popToRootSeconds
        guard seconds >= 0, let lastHiddenAt else { return seconds >= 0 }
        return Date().timeIntervalSince(lastHiddenAt) >= Double(seconds)
    }

    /// Remembers where the user dragged the launcher (programmatic placement is ignored).
    func windowDidMove(_ notification: Notification) {
        guard !isPositioning, panel.isVisible, Preferences.rememberLauncherPosition else { return }
        panel.savePosition()
    }

    func windowDidResignKey(_ notification: Notification) {
        // Clicking the Quick Look panel takes key status; keep the launcher open behind it.
        if quickLook.isVisible, NSApp.keyWindow === QLPreviewPanel.shared() { return }
        hide()
    }

    // MARK: Keyboard

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // Local monitors are invoked on the main thread.
            nonisolated(unsafe) let event = event
            let handled = MainActor.assumeIsolated {
                guard let self, event.window === self.panel else { return false }
                return self.handle(event)
            }
            return handled ? nil : event
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    private func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""

        switch event.keyCode {
        case 125: if !model.moveInGrid(.down) { model.moveSelection(by: 1) }; return true // ↓
        case 126: if !model.moveInGrid(.up) { model.moveSelection(by: -1) }; return true // ↑
        // ←/→ move in grids and in and out of the detail pane; otherwise they move the text cursor.
        case 123 where flags.subtracting([.numericPad, .function]).isEmpty: // ←
            return model.unfocusDetail() || model.moveInGrid(.left)
        case 124 where flags.subtracting([.numericPad, .function]).isEmpty: // →
            if model.moveInGrid(.right) { return true }
            if model.detailFocusIndex != nil { return true }
            return isCursorAtEndOfQuery && model.focusDetail()
        case 53: // Esc
            if quickLook.isVisible {
                quickLook.close()
                return true
            }
            if !model.handleEscape() { hide() }
            return true
        case 51 where flags.isEmpty && model.query.isEmpty && !model.isShowingActions: // Delete on an empty field
            return model.exitScope()
        case 48 where flags.isEmpty: // Tab
            return model.handleTab()
        case 48 where flags == .shift: // ⇧Tab
            return model.unfocusDetail()
        case 36, 76: // Return; ⌘↵ and friends run the matching action
            if let shortcut = Self.shortcutLabel(for: event, flags: flags) { return model.performShortcut(shortcut) }
            model.activateSelection()
            return true
        default:
            break
        }

        if flags == .control {
            if key == "n" { model.moveSelection(by: 1); return true }
            if key == "p" { model.moveSelection(by: -1); return true }
        }
        if flags == .command {
            switch key {
            case "k": model.toggleActions(); return true
            case ",": hide(); model.openSettings(); return true
            case "j": model.openChatShortcut(); return true
            default: break
            }
        }
        if let shortcut = Self.shortcutLabel(for: event, flags: flags) {
            return model.performShortcut(shortcut)
        }
        return false
    }

    /// The search field's caret sits after the last character with nothing selected, so → has nowhere to go.
    private var isCursorAtEndOfQuery: Bool {
        guard let editor = panel.firstResponder as? NSTextView else { return true }
        let range = editor.selectedRange()
        return range.length == 0 && range.location == (editor.string as NSString).length
    }

    /// The label an action would show for this key press, in Apple's modifier order (`⌃⌥⇧⌘`).
    private static func shortcutLabel(for event: NSEvent, flags: NSEvent.ModifierFlags) -> String? {
        guard !flags.intersection([.command, .control, .option]).isEmpty else { return nil }
        let key: String
        switch event.keyCode {
        case 36, 76: key = "↵"
        case 51: key = "⌫"
        default:
            guard let characters = event.charactersIgnoringModifiers, characters.count == 1 else { return nil }
            key = characters.uppercased()
        }
        var label = ""
        if flags.contains(.control) { label += "⌃" }
        if flags.contains(.option) { label += "⌥" }
        if flags.contains(.shift) { label += "⇧" }
        if flags.contains(.command) { label += "⌘" }
        return label + key
    }
}
