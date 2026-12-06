import AppKit
import OSLog
import NemoCore

/// A feature that shows something in the menu bar: it adds to the compact status text and the dropdown menu.
@MainActor
protocol StatusContributor: AnyObject {
    func contribute(to inputs: inout StatusInputs, now: Date)
    /// Menu items for this feature, without surrounding separators; empty when it has nothing to show.
    func menuItems(now: Date) -> [NSMenuItem]
}

/// Owns the menu bar status item. Decides what it shows (timer, then focus, then next meeting, then the plain
/// icon), builds a dropdown with a section per feature, and runs a one-second ticker only while a visible
/// countdown needs it.
@MainActor
final class StatusItemCoordinator: NSObject, NSMenuDelegate {
    static let shared = StatusItemCoordinator()

    struct Actions {
        var openLauncher: () -> Void
        var openChat: () -> Void
        var openSettings: () -> Void
    }

    private var statusItem: NSStatusItem?
    private var contributors: [any StatusContributor] = []
    private var actions: Actions?
    private var ticker: Timer?
    private var lastDisplay: StatusDisplay?
    private var lastVisible: Bool?
    private var defaultsObserver: (any NSObjectProtocol)?
    private let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "StatusItem")

    func start(contributors: [any StatusContributor], actions: Actions) {
        guard statusItem == nil else { return }
        self.contributors = contributors
        self.actions = actions
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.imagePosition = .imageLeading
        item.button?.setAccessibilityLabel(AppIdentity.name)
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
        defaultsObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
        update()
    }

    /// Recomputes the status text and icon; features call this when their state changes.
    func update() {
        guard let item = statusItem else { return }
        let now = Date.now
        var inputs = StatusInputs()
        for contributor in contributors { contributor.contribute(to: &inputs, now: now) }
        let display = StatusDisplay.compose(inputs)

        // With the menu bar icon switched off the item still appears while a timer or focus session runs,
        // since a hidden countdown would be useless.
        let visible = UserDefaults.standard.bool(forKey: Preferences.Key.showMenuBarIcon)
            || inputs.timerRemaining != nil || inputs.focusRemaining != nil
        if lastVisible != visible {
            item.isVisible = visible
            lastVisible = visible
        }
        if display != lastDisplay, let button = item.button {
            let image = NSImage(systemSymbolName: display.symbolName, accessibilityDescription: AppIdentity.name)
            image?.isTemplate = true
            button.image = image
            if let text = display.text {
                button.attributedTitle = NSAttributedString(string: " " + text, attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular),
                ])
            } else {
                button.title = ""
                button.imagePosition = .imageOnly
            }
            if display.text != nil { button.imagePosition = .imageLeading }
            lastDisplay = display
        }
        setTicker(display.needsTicker && visible)
    }

    private func setTicker(_ on: Bool) {
        if on, ticker == nil {
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.update() }
            }
            timer.tolerance = 0.1
            RunLoop.main.add(timer, forMode: .common)
            ticker = timer
        } else if !on, let ticker {
            ticker.invalidate()
            self.ticker = nil
        }
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let now = Date.now
        for contributor in contributors {
            let items = contributor.menuItems(now: now)
            guard !items.isEmpty else { continue }
            items.forEach(menu.addItem)
            menu.addItem(.separator())
        }
        add("Open \(AppIdentity.name)", to: menu) { $0.openLauncher() }
        add("Open AI Chat", to: menu) { $0.openChat() }
        add("Settings…", key: ",", to: menu) { $0.openSettings() }
        #if DEBUG
        menu.addItem(ClosureMenuItem(title: "Idle Report…") {
            let report = [
                "MCP: \(MCPService.shared.isStarted ? "started" : "idle")",
                "Scheduled tasks timer: \(ScheduledTasksService.shared.hasArmedTimer ? "armed" : "off")",
                "Screenshot index: \(ScreenshotIndexer.shared.isBusy ? "working" : "idle"); timer: \(ScreenshotIndexer.shared.hasArmedTimer ? "armed" : "off")",
                "Focus: \(FocusService.shared.isActive ? "active" : "idle"); end timer: \(FocusService.shared.hasEndTimer ? "armed" : "off"); browser timer: \(FocusService.shared.hasPollTimer ? "armed" : "off")",
                "Next meeting: \(NextMeetingService.shared.isFetching ? "loading" : "idle"); timer: \(NextMeetingService.shared.hasArmedTimer ? "armed" : "off")",
                "Browser data: \(BrowserDataStore.shared.isLoading ? "loading" : "idle"); no timer"
            ].joined(separator: "\n")
            let alert = NSAlert()
            alert.messageText = "Idle Report"
            alert.informativeText = report
            alert.runModal()
        })
        #endif
        menu.addItem(.separator())
        add("Quit \(AppIdentity.name)", key: "q", to: menu) { _ in NSApp.terminate(nil) }
    }

    private func add(_ title: String, key: String = "", to menu: NSMenu, _ run: @escaping (Actions) -> Void) {
        guard let actions else { return }
        menu.addItem(ClosureMenuItem(title: title, key: key) { run(actions) })
    }
}

/// A menu item that runs a closure, so contributors don't need an Objective-C target.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, key: String = "", symbol: String? = nil, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: key)
        target = self
        if let symbol { image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func run() { handler() }
}

extension NSMenuItem {
    /// A disabled, section-title style row.
    static func sectionHeader(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }
}
