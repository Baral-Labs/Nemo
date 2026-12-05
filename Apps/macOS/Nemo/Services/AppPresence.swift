import AppKit

/// The app normally runs as a menu bar (accessory) app, so the menu bar keeps showing whatever app was in front.
/// While a standard window (Chat, Settings) is open it becomes a regular app: the menu bar, Dock and ⌘-Tab show it.
@MainActor
final class AppPresence {
    static let shared = AppPresence()

    private var observers: [ObjectIdentifier: NSObjectProtocol] = [:]

    /// Shows `window` in front, as a regular app until the last such window closes.
    func present(_ window: NSWindow) {
        let id = ObjectIdentifier(window)
        if observers[id] == nil {
            observers[id] = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.windowWillClose(id) }
            }
        }
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    private func windowWillClose(_ id: ObjectIdentifier) {
        if let observer = observers.removeValue(forKey: id) {
            NotificationCenter.default.removeObserver(observer)
        }
        guard observers.isEmpty else { return }
        NSApp.setActivationPolicy(.accessory)
    }
}
