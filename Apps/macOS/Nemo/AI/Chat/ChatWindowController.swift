import AppKit
import NemoAI
import NemoCore
import SwiftUI

/// The AI Chat window, opened from the launcher, Quick AI and `nemo://chat`.
@MainActor
final class ChatWindowController {
    private var window: NSWindow?
    private let store = ChatStore()

    /// Opens the window, selecting the saved chat `id` when given.
    func show(chatID: String? = nil) {
        if let chatID { store.select(chatID) }
        present()
    }

    /// Opens the window with a new chat holding `messages` (e.g. carried over from Quick AI).
    func show(importing messages: [ChatMessage], model: AIModelRef?) {
        store.importConversation(messages, model: model)
        present()
    }

    /// Opens a new chat with `prompt` waiting, unsent, in the composer.
    func show(prompt: String) {
        store.newChat()
        store.pendingDraft = prompt
        present()
    }

    func newChat() {
        store.newChat()
        present()
    }

    private func present() {
        if window == nil {
            let hosting = NSHostingController(rootView: ChatView(store: store))
            hosting.sizingOptions = []
            let window = NSWindow(contentViewController: hosting)
            window.title = "AI Chat"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            window.toolbarStyle = .unified
            window.isReleasedWhenClosed = false
            window.setContentSize(NSSize(width: 900, height: 640))
            window.contentMinSize = NSSize(width: 620, height: 420)
            window.setFrameAutosaveName("NemoChat")
            if !window.setFrameUsingName("NemoChat") { window.center() }
            self.window = window
        }
        if let window { AppPresence.shared.present(window) }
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
