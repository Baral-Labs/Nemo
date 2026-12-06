#if DEBUG
import AppKit
import NemoAgent
import NemoMCP

/// Runs against the real services in a separate debug process with an in-memory task store.
@MainActor enum IdleServiceChecks {
    static func run() {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let previous = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var arguments = previous
        arguments[Preferences.Key.screenshotIndexEnabled] = false
        defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(previous, forName: UserDefaults.argumentDomain) }

        precondition(!MCPService.shared.isStarted, "MCP must not start on initialization")
        let indexer = ScreenshotIndexer.shared
        indexer.start()
        precondition(indexer.phase == .off && !indexer.hasArmedTimer && !indexer.isBusy)
        indexer.stop()

        let store = ScheduledTaskStore(tasksURL: nil, runsURL: nil)
        let schedules = ScheduledTasksService(store: store)
        schedules.start()
        precondition(!schedules.hasArmedTimer, "No schedule should mean no timer")
        let task = ScheduledTask(name: "Test", prompt: "Test", schedule: "* * * * *")
        schedules.save(task)
        precondition(schedules.hasArmedTimer, "An enabled schedule should arm the next timer")
        schedules.delete(task.id)
        precondition(!schedules.hasArmedTimer, "Deleting the last schedule should disarm the timer")
        schedules.stop()
        let mcp = MCPService(store: MCPServerStore(url: nil, keychain: nil))
        precondition(!mcp.isStarted)
        Task { @MainActor in
            await mcp.start()
            precondition(mcp.isStarted, "MCP should start when first requested")
            CFRunLoopStop(CFRunLoopGetMain())
        }
        CFRunLoopRun()
        print("Idle service gating checks passed.")
    }
}
#endif
