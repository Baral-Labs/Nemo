import Foundation

/// Decides which scheduled tasks are due and runs them, one run per task at a time.
public actor TaskScheduler {
    public typealias Executor = @Sendable (ScheduledTask, Date?) async -> TaskRun

    private let store: ScheduledTaskStore
    private let executor: Executor
    private let calendar: Calendar
    /// How late a missed run may still be made up. Older ones are recorded as skipped.
    private let catchUpWindow: TimeInterval
    private var running: Set<UUID> = []
    private var onRunFinished: (@Sendable (TaskRun, ScheduledTask) -> Void)?

    public init(store: ScheduledTaskStore, calendar: Calendar = .current, catchUpWindow: TimeInterval = 24 * 3600,
                executor: @escaping Executor) {
        self.store = store
        self.executor = executor
        self.calendar = calendar
        self.catchUpWindow = catchUpWindow
    }

    public func setOnRunFinished(_ handler: (@Sendable (TaskRun, ScheduledTask) -> Void)?) {
        onRunFinished = handler
    }

    public func isRunning(_ id: UUID) -> Bool { running.contains(id) }

    /// Runs every task that came due since it was last checked. Safe to call often, and after wake.
    public func tick(now: Date = .now) async {
        for task in store.allTasks() where task.isEnabled {
            await check(task, now: now)
        }
    }

    /// Runs a task immediately, ignoring its schedule. Returns `nil` if it is already running or gone.
    @discardableResult
    public func runNow(_ id: UUID, now: Date = .now) async -> TaskRun? {
        guard let task = store.task(id: id) else { return nil }
        return await execute(task, scheduledFor: nil, now: now)
    }

    private func check(_ task: ScheduledTask, now: Date) async {
        let since = task.lastCheckedAt ?? task.createdAt
        guard since < now, let schedule = task.parsedSchedule else {
            store.update(id: task.id) { $0.lastCheckedAt = now }
            return
        }

        // The most recent occurrence in (since, now]. Earlier ones are superseded by it.
        var latest: Date?
        var cursor = since
        for _ in 0..<2_000 {
            guard let next = schedule.nextRun(after: cursor, calendar: calendar), next <= now else { break }
            latest = next
            cursor = next
        }
        store.update(id: task.id) { $0.lastCheckedAt = now }
        guard let due = latest else { return }

        if now.timeIntervalSince(due) > catchUpWindow {
            store.add(TaskRun(taskID: task.id, taskName: task.name, scheduledFor: due, startedAt: now, finishedAt: now,
                              status: .skipped, error: "Missed: Nemo wasn't running when this was due."))
            return
        }
        _ = await execute(task, scheduledFor: due, now: now)
    }

    private func execute(_ task: ScheduledTask, scheduledFor: Date?, now: Date) async -> TaskRun? {
        guard !running.contains(task.id) else { return nil }
        running.insert(task.id)
        defer { running.remove(task.id) }

        let run = await executor(task, scheduledFor)
        store.add(run)
        let updated = store.update(id: task.id) { $0.lastRunAt = run.finishedAt } ?? task
        onRunFinished?(run, updated)
        return run
    }
}
