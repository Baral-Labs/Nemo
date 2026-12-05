import Foundation
import NemoAI
import Testing
@testable import NemoAgent

private var utc: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
}

private func date(_ d: Int, _ h: Int = 0, _ min: Int = 0) -> Date {
    utc.date(from: DateComponents(year: 2025, month: 1, day: d, hour: h, minute: min))!
}

private func tempDirectory() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("nemo-tasks-\(UUID().uuidString)")
}

private struct NamedTool: AgentTool {
    var name: String
    var title: String { name }
    var description = "x"
    var risk: ToolRisk
    var untrustedOutput = false
    func run(_ arguments: JSONValue) async throws -> String { "ran \(name)" }
}

private func toolCall(_ name: String, id: String = "c1") -> AIStreamEvent {
    .toolCall(AIToolCall(id: id, name: name, arguments: "{}"))
}

private actor Counter {
    private(set) var runs: [(ScheduledTask, Date?)] = []
    func record(_ task: ScheduledTask, _ due: Date?) { runs.append((task, due)) }
}

@Suite("Scheduled task store")
struct ScheduledTaskStoreTests {
    @Test func roundTripsThroughDisk() {
        let directory = tempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let tasksURL = directory.appendingPathComponent("tasks.json")
        let runsURL = directory.appendingPathComponent("runs.json")
        let task = ScheduledTask(name: "Brief", prompt: "Summarise", schedule: "daily at 8am", allowedTools: ["apple_notes_write"],
                                 model: AIModelRef(providerID: "p", modelID: "m"), createdAt: date(6))
        let store = ScheduledTaskStore(tasksURL: tasksURL, runsURL: runsURL)
        store.save(task)
        store.add(TaskRun(taskID: task.id, taskName: "Brief", startedAt: date(6, 8), finishedAt: date(6, 8, 1), status: .succeeded, output: "ok"))

        let reloaded = ScheduledTaskStore(tasksURL: tasksURL, runsURL: runsURL)
        #expect(reloaded.allTasks() == [task])
        #expect(reloaded.allRuns().first?.output == "ok")
    }

    @Test func saveReplacesAndDeleteRemovesRuns() {
        let store = ScheduledTaskStore(tasksURL: nil, runsURL: nil)
        var task = ScheduledTask(name: "A", prompt: "p", schedule: "hourly")
        store.save(task)
        task.name = "B"
        store.save(task)
        #expect(store.allTasks().map(\.name) == ["B"])
        store.add(TaskRun(taskID: task.id, taskName: "B", startedAt: .now, finishedAt: .now, status: .succeeded))
        store.delete(id: task.id)
        #expect(store.allTasks().isEmpty && store.allRuns().isEmpty)
    }

    @Test func historyIsCapped() {
        let store = ScheduledTaskStore(tasksURL: nil, runsURL: nil, maxRuns: 5, maxRunsPerTask: 2)
        let a = UUID(), b = UUID()
        for index in 0..<4 {
            store.add(TaskRun(taskID: a, taskName: "a", startedAt: .now, finishedAt: .now, status: .succeeded, output: "\(index)"))
        }
        #expect(store.runs(for: a).map(\.output) == ["3", "2"])
        for _ in 0..<10 {
            store.add(TaskRun(taskID: b, taskName: "b", startedAt: .now, finishedAt: .now, status: .succeeded))
        }
        #expect(store.allRuns().count <= 5)
    }
}

@Suite("Task scheduler")
struct TaskSchedulerTests {
    private func makeScheduler(_ store: ScheduledTaskStore, counter: Counter, window: TimeInterval = 24 * 3600,
                               delay: Duration = .zero) -> TaskScheduler {
        TaskScheduler(store: store, calendar: utc, catchUpWindow: window) { task, due in
            await counter.record(task, due)
            if delay != .zero { try? await Task.sleep(for: delay) }
            return TaskRun(taskID: task.id, taskName: task.name, scheduledFor: due, startedAt: date(6), finishedAt: date(6), status: .succeeded)
        }
    }

    @Test func runsOnceWhenDueAndNotAgain() async {
        let store = ScheduledTaskStore(tasksURL: nil, runsURL: nil)
        let task = ScheduledTask(name: "A", prompt: "p", schedule: "0 9 * * *", createdAt: date(6, 8))
        store.save(task)
        let counter = Counter()
        let scheduler = makeScheduler(store, counter: counter)

        await scheduler.tick(now: date(6, 8, 59))
        #expect(await counter.runs.isEmpty)
        await scheduler.tick(now: date(6, 9, 0))
        #expect(await counter.runs.count == 1)
        #expect(await counter.runs.first?.1 == date(6, 9))
        await scheduler.tick(now: date(6, 9, 5))
        #expect(await counter.runs.count == 1)
        #expect(store.task(id: task.id)?.lastRunAt != nil)
        #expect(store.allRuns().count == 1)
    }

    @Test func missedRunsAreMadeUpOnceWithinTheWindow() async {
        let store = ScheduledTaskStore(tasksURL: nil, runsURL: nil)
        store.save(ScheduledTask(name: "A", prompt: "p", schedule: "every 15 minutes", createdAt: date(6, 8), lastCheckedAt: date(6, 8)))
        let counter = Counter()
        await makeScheduler(store, counter: counter).tick(now: date(6, 11, 7))
        #expect(await counter.runs.count == 1)
        #expect(await counter.runs.first?.1 == date(6, 11, 0))
    }

    @Test func staleRunsAreRecordedAsSkipped() async {
        let store = ScheduledTaskStore(tasksURL: nil, runsURL: nil)
        store.save(ScheduledTask(name: "A", prompt: "p", schedule: "0 9 * * 1", createdAt: date(1), lastCheckedAt: date(1)))
        let counter = Counter()
        // The last Monday slot (the 6th) is two days old.
        await makeScheduler(store, counter: counter).tick(now: date(8, 12))
        #expect(await counter.runs.isEmpty)
        #expect(store.allRuns().map(\.status) == [.skipped])
    }

    @Test func disabledTasksDoNotRun() async {
        let store = ScheduledTaskStore(tasksURL: nil, runsURL: nil)
        store.save(ScheduledTask(name: "A", prompt: "p", schedule: "every minute", isEnabled: false, createdAt: date(6, 8)))
        let counter = Counter()
        await makeScheduler(store, counter: counter).tick(now: date(6, 9))
        #expect(await counter.runs.isEmpty)
    }

    @Test func invalidScheduleNeverRuns() async {
        let store = ScheduledTaskStore(tasksURL: nil, runsURL: nil)
        store.save(ScheduledTask(name: "A", prompt: "p", schedule: "sometime", createdAt: date(6, 8)))
        let counter = Counter()
        await makeScheduler(store, counter: counter).tick(now: date(7))
        #expect(await counter.runs.isEmpty)
    }

    @Test func runNowIgnoresScheduleButNotOverlap() async {
        let store = ScheduledTaskStore(tasksURL: nil, runsURL: nil)
        let task = ScheduledTask(name: "A", prompt: "p", schedule: "0 9 1 1 *", createdAt: date(6))
        store.save(task)
        let counter = Counter()
        let scheduler = makeScheduler(store, counter: counter, delay: .milliseconds(200))

        async let first = scheduler.runNow(task.id)
        try? await Task.sleep(for: .milliseconds(50))
        let second = await scheduler.runNow(task.id)
        #expect(second == nil)
        #expect(await first != nil)
        #expect(await counter.runs.count == 1)
        #expect(await scheduler.runNow(UUID()) == nil)
    }
}

@Suite("Unattended runs")
struct UnattendedTests {
    private let registry = ToolRegistry([
        NamedTool(name: "read", risk: .read),
        NamedTool(name: "write", risk: .write),
        NamedTool(name: "other_write", risk: .write),
        NamedTool(name: "shell", risk: .destructive),
        NamedTool(name: "mail", risk: .read, untrustedOutput: true),
    ])

    private func run(_ steps: [[AIStreamEvent]], allowed: [String]) async -> (TaskRun, AuditLog, ScriptedClient) {
        let client = ScriptedClient(steps)
        let audit = AuditLog(url: nil)
        let runner = TaskRunner(client: client, model: "m", registry: registry, audit: audit)
        let task = ScheduledTask(name: "T", prompt: "do it", schedule: "hourly", allowedTools: allowed)
        return (await runner.run(task), audit, client)
    }

    @Test func readToolsRunAndTheReportIsTheLastMessage() async {
        let (result, audit, _) = await run([[toolCall("read")], [.text("All good.")]], allowed: [])
        #expect(result.status == .succeeded)
        #expect(result.output == "All good.")
        #expect(result.toolCallCount == 1)
        #expect(result.deniedTools.isEmpty)
        #expect(audit.entries().map(\.outcome) == [.automatic])
    }

    @Test func preApprovedWriteRuns() async {
        let (result, audit, _) = await run([[toolCall("write")], [.text("Done")]], allowed: ["write"])
        #expect(result.deniedTools.isEmpty)
        #expect(audit.entries().map(\.outcome) == [.approved])
    }

    @Test func unlistedWriteIsDeniedWithoutPrompting() async {
        let (result, audit, client) = await run([[toolCall("other_write")], [.text("Couldn't")]], allowed: ["write"])
        #expect(result.status == .succeeded)
        #expect(result.deniedTools == ["other_write"])
        #expect(audit.entries().map(\.outcome) == [.denied])
        let toolResult = client.requests.last?.messages.last?.content ?? ""
        #expect(toolResult.contains("isn't pre-approved"))
    }

    @Test func destructiveToolsAreDeniedEvenIfListed() async {
        let (result, audit, _) = await run([[toolCall("shell")], [.text("no")]], allowed: ["shell"])
        #expect(result.deniedTools == ["shell"])
        #expect(audit.entries().map(\.outcome) == [.denied])
    }

    @Test func writeAfterUntrustedContentIsDenied() async {
        let (result, _, _) = await run([[toolCall("mail")], [toolCall("write", id: "c2")], [.text("x")]], allowed: ["write"])
        #expect(result.deniedTools == ["write"])
    }

    @Test func promptSaysNobodyIsWatching() async {
        let (_, _, client) = await run([[.text("hi")]], allowed: ["write"])
        let request = client.requests.first
        #expect(request?.system?.contains("scheduled task") == true)
        #expect(request?.system?.contains("write") == true)
        #expect(request?.messages.first?.content == "do it")
    }

    @Test func nonWriteNamesInAllowListAreIgnored() async {
        let (result, _, client) = await run([[.text("hi")]], allowed: ["shell", "read"])
        #expect(result.status == .succeeded)
        #expect(client.requests.first?.system?.contains("shell") == false)
    }

    @Test func providerErrorsBecomeFailedRuns() async {
        struct Failing: AIClient {
            func stream(_ request: ChatRequest) -> AsyncThrowingStream<AIStreamEvent, Error> {
                AsyncThrowingStream { $0.finish(throwing: AIError.provider("rate limited")) }
            }
            func listModels() async throws -> [AIModelInfo] { [] }
        }
        let runner = TaskRunner(client: Failing(), model: "m", registry: registry)
        let result = await runner.run(ScheduledTask(name: "T", prompt: "p", schedule: "hourly"))
        #expect(result.status == .failed)
        #expect(result.error?.contains("rate limited") == true)
    }
}
