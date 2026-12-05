import SwiftUI
import NemoCore

/// Entry point: migrates data from the app's previous identity before the app (and anything that reads its
/// data folder or settings) starts.
@main
enum NemoMain {
    @MainActor static func main() {
        LegacyMigrator.run()
        NemoApp.main()
    }
}

struct NemoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    /// The menu bar item is an AppKit status item owned by `StatusItemCoordinator`, so it can show timer,
    /// Focus and meeting countdowns.
    var body: some Scene {
        // Nemo's settings live in its own AppKit window; route ⌘, there instead of SwiftUI's empty one.
        Settings { EmptyView() }
            .commands {
                CommandGroup(replacing: .appSettings) {
                    Button("Settings…") { appDelegate.showSettings() }
                        .keyboardShortcut(",")
                }
            }
    }
}
