import AppKit
import KeyboardShortcuts
import OSLog
import NemoAI
import NemoCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "App")

    private lazy var rankingStore = RankingStore()
    private lazy var launcherModel = LauncherModel(ranking: rankingStore)
    private(set) lazy var launcher = LauncherController(model: launcherModel)
    private lazy var settingsWindow = SettingsWindowController(model: launcherModel)
    private lazy var chatWindow = ChatWindowController()
    private let quickAI = QuickAIScopeProvider()
    private let aiCommands = AICommandRunner()
    private let cursorAI = CursorAIController()
    private let appProvider = AppProvider()
    private let settingsProvider = SystemSettingsProvider()
    private let currencyRates = CurrencyRatesStore()
    private lazy var scopeProviders: [any ScopeProvider] = [
        FileScopeProvider(), ContactScopeProvider(), CalendarScopeProvider(), ReminderScopeProvider(), BrowserScopeProvider(), WebScopeProvider(),
        ClipboardScopeProvider(), NotesScopeProvider(), ScreenshotScopeProvider(), TextTransformScopeProvider(), EmojiScopeProvider(), ProcessScopeProvider(), DictionaryScopeProvider(), ShellScopeProvider(), quickAI,
        TimerScopeProvider(), FocusScopeProvider(),
    ]
    private var registeredItemHotkeys: Set<String> = []
    private var pendingURLs: [(url: URL, sourceAppBundleID: String?)] = []
    private var isReady = false
    /// Set when this process is a duplicate that only forwards links to the instance already running.
    private var primaryInstance: NSRunningApplication?
    private var quitMonitor: Any?
    private var quitConfirmation = DoublePressConfirmation()

    func applicationDidFinishLaunching(_ notification: Notification) {
        if resolveDuplicateInstance(notification) { return }
        Preferences.register()
        quitMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self else { return event }
            let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
            if event.type == .keyDown, modifiers == .command,
               event.charactersIgnoringModifiers == "," {
                self.showSettings()
                return nil
            }
            guard event.type == .keyDown, modifiers == .command,
                  event.charactersIgnoringModifiers?.lowercased() == "q" else {
                self.quitConfirmation.reset()
                return event
            }
            if self.quitConfirmation.press(at: event.timestamp, isRepeat: event.isARepeat) {
                NSApp.terminate(nil)
            } else if !event.isARepeat {
                HUD.show("Press ⌘Q again within 2 seconds to quit Nemo", symbol: "power", duration: 2)
            }
            return nil
        }
        launcherModel.openSettings = { [weak self] in self?.showSettings() }
        launcherModel.openSettingsPane = { [weak self] pane in self?.showSettings(pane: pane.rawValue) }
        launcherModel.openChat = { [weak self] in self?.showChat() }
        quickAI.continueInChat = { [weak self] messages, model in
            self?.launcher.hide()
            self?.chatWindow.show(importing: messages, model: model)
        }
        launcherModel.runAICommand = { [aiCommands] id in aiCommands.run(id: id) }
        aiCommands.openAISettings = { [weak self] in self?.showSettings(pane: SettingsPane.ai.rawValue) }
        cursorAI.openAISettings = { [weak self] in self?.showSettings(pane: SettingsPane.ai.rawValue) }
        aiCommands.showInLauncher = { [weak self] prompt, model in
            self?.quickAI.run(prompt: prompt, system: AICommand.systemPrompt, model: model)
            self?.launcher.show(query: "", scope: SearchScope.ai.id)
        }
        AISettings.shared.onCommandsChanged = { [weak self] in
            self?.publishItems()
        }
        launcherModel.favoritesChanged = { [weak self] in
            self?.itemHotkeysChanged()
            NotificationCenter.default.post(name: .favoritesChanged, object: nil)
        }
        launcherModel.currencyRates = { [currencyRates] in currencyRates.rates }
        launcherModel.willShow = { [currencyRates] in
            currencyRates.refreshIfNeeded()
            ClipboardService.shared.updateMonitoring()
            BrowserDataStore.shared.refreshIfNeeded()
            ScriptCommandStore.shared.refreshIfNeeded()
            ScreenshotIndexer.shared.rescan()
        }
        currencyRates.refreshIfNeeded()
        BrowserDataStore.shared.onChange { [weak self] in self?.publishItems() }
        BrowserDataStore.shared.refreshIfNeeded(interval: 0)
        ScriptCommandStore.shared.onChange { [weak self] in self?.publishItems() }
        ScriptCommandStore.shared.refresh()

        appProvider.onChange = { [weak self] in self?.publishItems() }
        settingsProvider.onChange = { [weak self] in self?.publishItems() }
        publishItems()
        appProvider.start()
        settingsProvider.start()

        KeyboardShortcuts.onKeyUp(for: .toggleLauncher) { [weak self] in
            self?.launcher.toggle()
        }
        KeyboardShortcuts.onKeyUp(for: .aiAtCursor) { [weak self] in
            self?.cursorAI.toggle()
        }
        KeyboardShortcuts.onKeyUp(for: .openChat) { [weak self] in
            self?.toggleChat()
        }
        for provider in scopeProviders {
            let scope = provider.scope
            launcherModel.register(provider)
            KeyboardShortcuts.onKeyUp(for: .scope(scope)) { [weak self] in
                self?.launcher.toggle(scope: scope.id)
            }
        }
        publishItems()
        itemHotkeysChanged()

        ScheduledTasksService.shared.openTasksSettings = { [weak self] in self?.showSettings(pane: SettingsPane.tasks.rawValue) }
        ScheduledTasksService.shared.start()
        MCPService.shared.start()
        ScreenshotIndexer.shared.start()

        FocusService.shared.openFocusSettings = { [weak self] in self?.showSettings(pane: SettingsPane.focus.rawValue) }
        LinkRouter.shared.openRoutingSettings = { [weak self] in self?.showSettings(pane: SettingsPane.routing.rawValue) }
        TimerService.shared.start()
        FocusService.shared.start()
        NextMeetingService.shared.start()
        StatusItemCoordinator.shared.start(
            contributors: [TimerService.shared, FocusService.shared, NextMeetingService.shared],
            actions: .init(
                openLauncher: { [weak self] in self?.launcher.show() },
                openChat: { [weak self] in self?.showChat() },
                openSettings: { [weak self] in self?.showSettings() }
            )
        )

        isReady = true
        pendingURLs.forEach { open($0.url, sourceAppBundleID: $0.sourceAppBundleID) }
        pendingURLs.removeAll()
    }

    /// Debug and installed copies share a bundle ID, so Launch Services may start a second one.
    /// A plain launch replaces the running copy; a launch to open a link hands it to the running copy and quits.
    private func resolveDuplicateInstance(_ notification: Notification) -> Bool {
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: AppIdentity.bundleIdentifier)
            .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier && !$0.isTerminated }
        guard let primary = others.first else { return false }
        let isDefaultLaunch = notification.userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool ?? true
        if isDefaultLaunch && pendingURLs.isEmpty {
            logger.info("Replacing running instance \(primary.processIdentifier)")
            others.forEach { $0.terminate() }
            return false
        }
        logger.info("Forwarding links to running instance \(primary.processIdentifier)")
        primaryInstance = primary
        forward(pendingURLs.map(\.url), to: primary)
        pendingURLs.removeAll()
        // Launch URLs normally arrive before didFinishLaunching; the delay covers late ones.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { NSApp.terminate(nil) }
        return true
    }

    private func forward(_ urls: [URL], to primary: NSRunningApplication) {
        guard !urls.isEmpty, let bundleURL = primary.bundleURL else { return }
        NSWorkspace.shared.open(urls, withApplicationAt: bundleURL, configuration: NSWorkspace.OpenConfiguration())
    }

    func applicationWillTerminate(_ notification: Notification) {
        guard primaryInstance == nil else { return }
        if let quitMonitor { NSEvent.removeMonitor(quitMonitor) }
        ScheduledTasksService.shared.stop()
        MCPService.shared.shutDown()
        ScreenshotIndexer.shared.stop()
        rankingStore.flush()
        AISettings.shared.flush()
        appProvider.stop()
    }

    func applicationDidResignActive(_ notification: Notification) {
        quitConfirmation.reset()
    }

    /// Opening the app again (Finder, Spotlight, `open -a`) shows Settings, the way back when the menu bar icon is hidden.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return false
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if let primaryInstance { return forward(urls, to: primaryInstance) }
        // The sender is only known while this Apple Event is being handled, so read it before queuing.
        let sourceAppBundleID = Self.senderBundleID()
        if isReady {
            urls.forEach { open($0, sourceAppBundleID: sourceAppBundleID) }
        } else {
            pendingURLs += urls.map { (url: $0, sourceAppBundleID: sourceAppBundleID) }
        }
    }

    /// The bundle ID of the app that sent the current Apple Event, or `nil` when it can't be resolved.
    private static func senderBundleID() -> String? {
        guard let pid = NSAppleEventManager.shared().currentAppleEvent?
            .attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))?
            .int32Value else {
            return nil
        }
        return NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
    }

    private func open(_ url: URL, sourceAppBundleID: String?) {
        if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            LinkRouter.shared.handle(url, sourceAppBundleID: sourceAppBundleID)
            return
        }
        guard let link = DeepLink(url: url) else {
            logger.warning("Ignoring unsupported URL: \(url.absoluteString, privacy: .private)")
            return
        }
        route(link)
    }

    /// Re-publishes root items after a setting that changes them.
    func rootItemsChanged() {
        publishItems()
    }

    /// Registers a launch handler for every item hotkey slot (shortcuts themselves live in KeyboardShortcuts' store).
    func itemHotkeysChanged() {
        for key in Preferences.itemHotkeys where !registeredItemHotkeys.contains(key) {
            registeredItemHotkeys.insert(key)
            KeyboardShortcuts.onKeyUp(for: .item(key)) { [weak self] in
                self?.launchItem(key)
            }
        }
    }

    private func launchItem(_ key: String) {
        guard Preferences.itemHotkeys.contains(key), let item = launcherModel.rootItem(withKey: key) else { return }
        if case .scope(let id, let query) = item.target {
            launcher.show(query: query, scope: id)
        } else {
            launcherModel.launchFromHotkey(item)
        }
    }

    func showSettings(pane: String? = nil) {
        launcher.hide()
        settingsWindow.show(pane: pane)
    }

    func showChat(id: String? = nil, prompt: String? = nil) {
        launcher.hide()
        if let prompt {
            chatWindow.show(prompt: prompt)
        } else {
            chatWindow.show(chatID: id)
        }
    }

    /// Handles a `nemo://` link from an App Intent, with the same queuing and routing as a link opened from outside.
    func handle(url: URL) {
        application(NSApplication.shared, open: [url])
    }

    /// The Open AI Chat hotkey: brings Chat to the front, or closes it when it's already there.
    func toggleChat() {
        launcher.hide()
        chatWindow.toggle()
    }

    private func route(_ link: DeepLink) {
        logger.info("Routing deep link: \(String(describing: link), privacy: .private)")
        switch link {
        case .open: launcher.show()
        case .search(let query, let scope): launcher.showFromLink(query: query, scope: scope)
        case .settings(let pane): showSettings(pane: pane)
        case .chat(let id, let prompt): showChat(id: id, prompt: prompt)
        case .aiCommand(let id):
            if !aiCommands.runFromLink(id: id) { logger.error("No AI command with id \(id, privacy: .private)") }
        }
    }

    private func publishItems() {
        IntentDonations.commandsChanged()
        launcherModel.setItems(
            appProvider.items + settingsProvider.items + SystemCommand.allCases.map(\.searchItem)
                + launcherModel.scopes.map(\.searchItem)
                + ScriptCommandStore.shared.items
                + [AIModelPicker.rootItem]
                + AISettings.shared.configuration.allCommands.map(\.searchItem)
                + (Preferences.bookmarksInRoot ? BrowserDataStore.shared.bookmarkItems : [])
        )
    }
}
