import Foundation
import NemoAI

/// A prompt the agent runs on a schedule with nobody watching.
public struct ScheduledTask: Codable, Sendable, Identifiable, Equatable {
    public var id: UUID
    public var name: String
    public var prompt: String
    /// What the user typed: cron or plain English. Parsed again whenever it is needed.
    public var schedule: String
    public var isEnabled: Bool
    /// Write tools the user pre-approved. Read tools always run; destructive tools never do.
    public var allowedTools: [String]
    /// `nil` uses the default model.
    public var model: AIModelRef?
    public var deliverToNote: Bool
    public var createdAt: Date
    public var lastRunAt: Date?
    /// Everything up to this moment has been considered, so a restart doesn't repeat or lose runs.
    public var lastCheckedAt: Date?

    public init(id: UUID = UUID(), name: String, prompt: String, schedule: String, isEnabled: Bool = true,
                allowedTools: [String] = [], model: AIModelRef? = nil, deliverToNote: Bool = false,
                createdAt: Date = .now, lastRunAt: Date? = nil, lastCheckedAt: Date? = nil) {
        self.id = id
        self.name = name
        self.prompt = prompt
        self.schedule = schedule
        self.isEnabled = isEnabled
        self.allowedTools = allowedTools
        self.model = model
        self.deliverToNote = deliverToNote
        self.createdAt = createdAt
        self.lastRunAt = lastRunAt
        self.lastCheckedAt = lastCheckedAt
    }

    public var parsedSchedule: Schedule? { Schedule(schedule) }

    public func nextRun(after date: Date = .now, calendar: Calendar = .current) -> Date? {
        parsedSchedule?.nextRun(after: date, calendar: calendar)
    }
}

/// The result of one run of a scheduled task.
public struct TaskRun: Codable, Sendable, Identifiable, Equatable {
    public enum Status: String, Codable, Sendable {
        case succeeded
        case failed
        /// Not run, for example because Nemo wasn't running when it was due.
        case skipped
        case cancelled
    }

    public var id: UUID
    public var taskID: UUID
    public var taskName: String
    public var scheduledFor: Date?
    public var startedAt: Date
    public var finishedAt: Date
    public var status: Status
    public var output: String
    public var toolCallCount: Int
    /// Tools the run asked for but wasn't allowed to use.
    public var deniedTools: [String]
    public var error: String?

    public init(id: UUID = UUID(), taskID: UUID, taskName: String, scheduledFor: Date? = nil, startedAt: Date,
                finishedAt: Date, status: Status, output: String = "", toolCallCount: Int = 0,
                deniedTools: [String] = [], error: String? = nil) {
        self.id = id
        self.taskID = taskID
        self.taskName = taskName
        self.scheduledFor = scheduledFor
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.status = status
        self.output = output
        self.toolCallCount = toolCallCount
        self.deniedTools = deniedTools
        self.error = error
    }
}

/// Tasks and run history as two JSON files. `nil` URLs keep everything in memory (tests).
public final class ScheduledTaskStore: @unchecked Sendable {
    private let tasksURL: URL?
    private let runsURL: URL?
    private let maxRuns: Int
    private let maxRunsPerTask: Int
    private let lock = NSLock()
    private var tasks: [ScheduledTask]
    private var runs: [TaskRun]

    public init(tasksURL: URL?, runsURL: URL?, maxRuns: Int = 200, maxRunsPerTask: Int = 20) {
        self.tasksURL = tasksURL
        self.runsURL = runsURL
        self.maxRuns = maxRuns
        self.maxRunsPerTask = maxRunsPerTask
        tasks = Self.load(tasksURL) ?? []
        runs = Self.load(runsURL) ?? []
    }

    public func allTasks() -> [ScheduledTask] { lock.withLock { tasks } }

    public func task(id: UUID) -> ScheduledTask? { lock.withLock { tasks.first { $0.id == id } } }

    /// Newest first.
    public func allRuns() -> [TaskRun] { lock.withLock { runs } }

    public func runs(for taskID: UUID) -> [TaskRun] { lock.withLock { runs.filter { $0.taskID == taskID } } }

    /// Adds the task, or replaces the one with the same id.
    public func save(_ task: ScheduledTask) {
        lock.withLock {
            if let index = tasks.firstIndex(where: { $0.id == task.id }) { tasks[index] = task } else { tasks.append(task) }
            Self.write(tasks, to: tasksURL)
        }
    }

    /// Applies `change` to the stored task. Returns the result, or `nil` if the task is gone.
    @discardableResult
    public func update(id: UUID, _ change: (inout ScheduledTask) -> Void) -> ScheduledTask? {
        lock.withLock {
            guard let index = tasks.firstIndex(where: { $0.id == id }) else { return nil }
            change(&tasks[index])
            Self.write(tasks, to: tasksURL)
            return tasks[index]
        }
    }

    public func delete(id: UUID) {
        lock.withLock {
            tasks.removeAll { $0.id == id }
            runs.removeAll { $0.taskID == id }
            Self.write(tasks, to: tasksURL)
            Self.write(runs, to: runsURL)
        }
    }

    public func add(_ run: TaskRun) {
        lock.withLock {
            runs.insert(run, at: 0)
            var perTask: [UUID: Int] = [:]
            runs = runs.filter { entry in
                perTask[entry.taskID, default: 0] += 1
                return perTask[entry.taskID]! <= maxRunsPerTask
            }
            if runs.count > maxRuns { runs.removeLast(runs.count - maxRuns) }
            Self.write(runs, to: runsURL)
        }
    }

    public func clearRuns(for taskID: UUID? = nil) {
        lock.withLock {
            if let taskID { runs.removeAll { $0.taskID == taskID } } else { runs = [] }
            Self.write(runs, to: runsURL)
        }
    }

    private static func load<T: Decodable>(_ url: URL?) -> T? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(T.self, from: data)
    }

    private static func write<T: Encodable>(_ value: T, to url: URL?) {
        guard let url else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(value) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
