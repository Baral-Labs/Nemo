import AppKit
import NemoAI
import NemoCore
import SwiftUI

/// The AI Chat window, opened from the launcher, Quick AI and `nemo://chat`.
@MainActor
final class ChatWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let store = ChatStore()
    private let hermes: HermesChatCoordinator
    private let mode: HermesChatMode
    private var sleeping = false
    private var suspendedSelection: (key: String, profile: String)?
    private var windowIsOpen: Bool { window.map { $0.isVisible || $0.isMiniaturized } ?? false }

    override init() {
        let hermes = HermesChatCoordinator()
        self.hermes = hermes
        mode = HermesChatMode { hermes.close() }
        super.init()
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(willSleep), name: NSWorkspace.willSleepNotification, object: nil)
        center.addObserver(self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)
    }

    /// Opens the window, selecting the saved chat `id` when given.
    func show(chatID: String? = nil) {
        if let chatID { mode.select(.local); store.select(chatID) }
        present()
    }

    /// Opens the window with a new chat holding `messages` (e.g. carried over from Quick AI).
    func show(importing messages: [ChatMessage], model: AIModelRef?) {
        mode.select(.local)
        store.importConversation(messages, model: model)
        present()
    }

    /// Opens a new chat with `prompt` waiting, unsent, in the composer.
    func show(prompt: String) {
        mode.select(.local)
        store.newChat()
        store.pendingDraft = prompt
        present()
    }

    func newChat() {
        mode.select(.local)
        store.newChat()
        present()
    }

    private func present() {
        if window == nil {
            let hosting = NSHostingController(rootView: ChatWindowRoot(store: store, hermes: hermes, mode: mode))
            hosting.sizingOptions = []
            let window = NSWindow(contentViewController: hosting)
            window.title = "AI Chat"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            window.toolbarStyle = .unified
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.setContentSize(NSSize(width: 900, height: 640))
            window.contentMinSize = NSSize(width: 620, height: 420)
            window.setFrameAutosaveName("NemoChat")
            if !window.setFrameUsingName("NemoChat") { window.center() }
            self.window = window
        }
        if let window { AppPresence.shared.present(window) }
    }

    func windowWillClose(_ notification: Notification) { suspendedSelection = nil; mode.close() }

    func closeForTermination() { suspendedSelection = nil; mode.close() }

    @objc private func willSleep() {
        sleeping = true
        if mode.mode == .hermes, windowIsOpen,
           let key = hermes.selectedKey, let profile = hermes.selectedProfile {
            suspendedSelection = (key, profile)
        } else { suspendedSelection = nil }
        mode.suspend()
    }

    @objc private func didWake() {
        sleeping = false
        guard windowIsOpen, mode.mode == .hermes else { suspendedSelection = nil; return }
        if let selection = suspendedSelection {
            let id = HermesSidebarSession.identity(profile: selection.profile, key: selection.key)
            hermes.selectedID = id; hermes.selectedKey = selection.key; hermes.selectedProfile = selection.profile
            hermes.select(id)
        }
        suspendedSelection = nil
        hermes.refresh()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        if !sleeping, mode.mode == .hermes { hermes.refresh() }
    }

    /// Opens the window, or closes it when it's already the key window (the Chat hotkey toggles).
    func toggle() {
        if let window, window.isKeyWindow, NSApp.isActive {
            window.performClose(nil)
        } else {
            present()
        }
    }
}

private struct ChatWindowRoot: View {
    let store: ChatStore
    let hermes: HermesChatCoordinator
    let mode: HermesChatMode
    private let settings = HermesServerSettings.shared

    var body: some View {
        Group {
            if mode.mode == .local { ChatView(store: store) }
            else { HermesChatView(coordinator: hermes) }
        }
        .toolbar {
            if !settings.configuration.dashboardURL.isEmpty {
                ToolbarItem(placement: .principal) {
                    Picker("Chat Mode", selection: Binding(get: { mode.mode }, set: { mode.select($0) })) {
                        ForEach(HermesChatMode.Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 170)
                }
            }
        }
        .onChange(of: mode.mode) { if mode.mode == .hermes { hermes.refresh() } }
        .onChange(of: settings.configuration) { if mode.mode == .hermes { mode.select(.local) } }
    }
}
