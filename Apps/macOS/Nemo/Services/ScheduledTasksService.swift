import AppKit
import Foundation
import NemoAgent
import NemoAI
import NemoCore
import Observation
import OSLog
import UserNotifications

/// Runs scheduled agent tasks while Nemo is open: arms one timer for the next due task and checks after wake,
/// runs what is due without asking for approval, and posts a notification when each run finishes.
@MainActor @Observable
final class ScheduledTasksService: NSObject, UNUserNotificationCenterDelegate {
    static let shared = ScheduledTasksService(store: ScheduledTaskStore(tasksURL: AppPaths.scheduledTasks, runsURL: AppPaths.taskRuns))

    private(set) var tasks: [ScheduledTask] = []
    private(set) var runs: [TaskRun] = []
    private(set) var runningIDs: Set<UUID> = []

    /// Opens Settings › Tasks; set by the app delegate.
    @ObservationIgnored var openTasksSettings: (() -> Void)?

    @ObservationIgnored private let store: ScheduledTaskStore
    @ObservationIgnored private let scheduler: TaskScheduler
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?
    @ObservationIgnored private var started = false
    var hasArmedTimer: Bool { timer?.isValid == true }
    @ObservationIgnored private let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "ScheduledTasks")

    init(store: ScheduledTaskStore) {
        self.store = store
        scheduler = TaskScheduler(store: store) { task, scheduledFor in
            await ScheduledTasksService.execute(task, scheduledFor: scheduledFor)
        }
        super.init()
        reload()
    }

    func start() {
        guard !started else { return }
        started = true
        let scheduler = scheduler
        Task { [weak self] in
            await scheduler.setOnRunFinished { run, task in
                Task { @MainActor in self?.finished(run, task: task) }
            }
            await self?.tick()
        }
        UNUserNotificationCenter.current().delegate = self
        armNextTimer()
    }

    func stop() {
        started = false
        timer?.invalidate()
        timer = nil
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
    }

    // MARK: Editing

    func save(_ task: ScheduledTask) {
        var task = task
        if let existing = store.task(id: task.id) {
            // Changing the schedule restarts catch-up from now, so editing never triggers an old occurrence.
            if existing.schedule != task.schedule || (!existing.isEnabled && task.isEnabled) {
                task.lastCheckedAt = .now
            } else {
                task.lastCheckedAt = existing.lastCheckedAt
            }
            task.lastRunAt = existing.lastRunAt
            task.createdAt = existing.createdAt
        }
        store.save(task)
        reload()
    }

    func delete(_ id: UUID) {
        store.delete(id: id)
        reload()
    }

    func clearHistory(for id: UUID) {
        store.clearRuns(for: id)
        reload()
    }

    func runNow(_ id: UUID) {
        guard !runningIDs.contains(id) else { return }
        runningIDs.insert(id)
        let scheduler = scheduler
        Task { [weak self] in
            _ = await scheduler.runNow(id)
            await MainActor.run {
                self?.runningIDs.remove(id)
                self?.reload()
            }
        }
    }

    func task(id: UUID) -> ScheduledTask? { tasks.first { $0.id == id } }

    func runs(for id: UUID) -> [TaskRun] { runs.filter { $0.taskID == id } }

    // MARK: Running

    private func tick() async {
        guard started else { return }
        armNextTimer()
        await scheduler.tick()
        reload()
    }

    private func reload() {
        tasks = store.allTasks()
        runs = store.allRuns()
        armNextTimer()
    }

    private func armNextTimer() {
        timer?.invalidate()
        timer = nil
        guard started else { return }
        let now = Date.now
        guard let next = tasks.filter(\.isEnabled).compactMap({ $0.nextRun(after: now) }).min() else {
            if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
            wakeObserver = nil
            return
        }
        if wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in await self?.tick() }
            }
        }
        let timer = Timer(timeInterval: max(0.05, next.timeIntervalSince(now)), repeats: false) { [weak self] _ in
            Task { @MainActor in await self?.tick() }
        }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func finished(_ run: TaskRun, task: ScheduledTask) {
        reload()
        guard run.status != .cancelled else { return }
        logger.info("Task \(task.name, privacy: .public) \(run.status.rawValue, privacy: .public)")
        if task.deliverToNote, run.status == .succeeded, !run.output.isEmpty {
            Task { await Self.saveNote(for: run, task: task) }
        }
        notify(run)
    }

    private nonisolated static func execute(_ task: ScheduledTask, scheduledFor: Date?) async -> TaskRun {
        let resolved = await MainActor.run { () -> Result<(client: any AIClient, model: String, tools: Bool), Error> in
            do {
                let (client, model, provider) = try AISettings.shared.client(for: task.model)
                return .success((client, model, AISettings.shared.configuration.toolsEnabled && provider.runsScheduledTasks))
            } catch {
                return .failure(error)
            }
        }
        let now = Date()
        func failure(_ message: String) -> TaskRun {
            TaskRun(taskID: task.id, taskName: task.name, scheduledFor: scheduledFor, startedAt: now, finishedAt: now,
                    status: .failed, error: message)
        }
        switch resolved {
        case .failure(let error):
            return failure(error.localizedDescription)
        case .success(let value):
            guard value.tools else {
                return failure("This model can't use tools, or tools are turned off in Settings › AI. Pick another model for this task.")
            }
            await MCPService.shared.start()
            let base = AgentPrompt.system(nil)
            let runner = TaskRunner(client: value.client, model: value.model, registry: await AgentServices.activeRegistry,
                                    audit: AgentServices.audit,
                                    systemPrompt: await AgentServices.systemPrompt(base) ?? base)
            return await runner.run(task, scheduledFor: scheduledFor)
        }
    }

    // MARK: Delivery

    private func notify(_ run: TaskRun) {
        let center = UNUserNotificationCenter.current()
        Task {
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            let content = UNMutableNotificationContent()
            content.title = run.taskName
            switch run.status {
            case .succeeded: content.body = run.output.isEmpty ? "Finished." : String(run.output.prefix(300))
            case .failed: content.body = "Failed: \(run.error ?? "unknown error")"
            case .skipped: content.body = run.error ?? "Skipped."
            case .cancelled: return
            }
            if !run.deniedTools.isEmpty {
                content.subtitle = "Blocked: " + run.deniedTools.joined(separator: ", ")
            }
            try? await center.add(UNNotificationRequest(identifier: run.id.uuidString, content: content, trigger: nil))
        }
    }

    private nonisolated static func saveNote(for run: TaskRun, task: ScheduledTask) async {
        let title = "\(task.name) — \(run.finishedAt.formatted(date: .abbreviated, time: .shortened))"
        _ = try? await AppleNotesWriteTool().run(["title": .string(title), "text": .string(run.output)])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        let id = response.notification.request.identifier
        guard !id.hasPrefix(TimerService.notificationPrefix), !id.hasPrefix(FocusService.notificationPrefix) else { return }
        await MainActor.run { openTasksSettings?() }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
