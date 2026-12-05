import AppKit
import SwiftUI
import NemoCore

/// AppKit-hosted settings window, so it can be opened from the launcher and deep links.
@MainActor
final class SettingsWindowController {
    private var window: NSWindow?
    private let model: LauncherModel
    private let router = SettingsRouter()

    init(model: LauncherModel) {
        self.model = model
    }

    /// Opens the window, switching to `pane` (a `SettingsPane` raw value) when it's known.
    func show(pane: String? = nil) {
        if let pane, let target = SettingsPane(rawValue: pane) {
            router.pane = target
        }
        if window == nil {
            let hosting = NSHostingController(rootView: SettingsView(model: model, router: router))
            hosting.sizingOptions = []
            let window = NSWindow(contentViewController: hosting)
            window.title = "\(AppIdentity.name) Settings"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            window.toolbarStyle = .unified
            window.isReleasedWhenClosed = false
            window.setContentSize(NSSize(width: 820, height: 600))
            window.contentMinSize = NSSize(width: 720, height: 480)
            window.setFrameAutosaveName("NemoSettings")
            if !window.setFrameUsingName("NemoSettings") { window.center() }
            self.window = window
        }
        if let window { AppPresence.shared.present(window) }
    }
}
