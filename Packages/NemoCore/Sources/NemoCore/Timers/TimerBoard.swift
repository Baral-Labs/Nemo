import Foundation

public struct NemoTimer: Sendable, Codable, Equatable, Identifiable {
    public enum State: String, Sendable, Codable { case running, paused, finished, missed }

    public var id: UUID
    public var label: String
    /// Full length, including added time; restart goes back to this.
    public var duration: TimeInterval
    public var state: State
    /// When a running timer ends (an absolute date, so it keeps counting through sleep and relaunch).
    public var endDate: Date
    /// Time left while paused.
    public var pausedRemaining: TimeInterval

    public func remaining(at now: Date) -> TimeInterval {
        switch state {
        case .running: max(0, endDate.timeIntervalSince(now))
        case .paused: pausedRemaining
        case .finished, .missed: 0
        }
    }

    public var isActive: Bool { state == .running || state == .paused }
    public var title: String { label.isEmpty ? DurationFormatter.spoken(duration) : label }
}

/// A stopwatch based on absolute dates, so it keeps running through sleep and relaunch.
public struct Stopwatch: Sendable, Codable, Equatable {
    public private(set) var accumulated: TimeInterval = 0
    public private(set) var runningSince: Date?
    /// Elapsed time at each lap press.
    public private(set) var laps: [TimeInterval] = []

    public init() {}

    public var isRunning: Bool { runningSince != nil }
    public var isIdle: Bool { runningSince == nil && accumulated == 0 }

    public func elapsed(at now: Date) -> TimeInterval {
        accumulated + (runningSince.map { max(0, now.timeIntervalSince($0)) } ?? 0)
    }

    /// Lap times (each lap's own length), newest last.
    public var lapSplits: [TimeInterval] {
        laps.enumerated().map { index, total in total - (index > 0 ? laps[index - 1] : 0) }
    }

    public mutating func start(at now: Date) {
        if runningSince == nil { runningSince = now }
    }

    public mutating func stop(at now: Date) {
        guard runningSince != nil else { return }
        accumulated = elapsed(at: now)
        runningSince = nil
    }

    public mutating func lap(at now: Date) {
        if isRunning { laps.append(elapsed(at: now)) }
    }

    public mutating func reset() {
        self = Stopwatch()
    }
}

/// All timers plus the stopwatch: pure state, persisted as JSON by the platform layer.
public struct TimerBoard: Sendable, Codable, Equatable {
    public private(set) var timers: [NemoTimer] = []
    public var stopwatch = Stopwatch()

    public init() {}

    public static let maximumTimers = 30
    /// Finished and missed timers are dropped after this long.
    public static let finishedRetention: TimeInterval = 24 * 3600

    public func timer(_ id: UUID) -> NemoTimer? { timers.first { $0.id == id } }
    public var activeTimers: [NemoTimer] { timers.filter(\.isActive) }

    /// The running timer to show in the menu bar: the one ending first.
    public func nextRunning() -> NemoTimer? {
        timers.filter { $0.state == .running }.min { $0.endDate < $1.endDate }
    }

    public var hasCountdown: Bool { timers.contains { $0.state == .running } }

    @discardableResult
    public mutating func start(seconds: TimeInterval, label: String = "", now: Date, id: UUID = UUID()) -> NemoTimer? {
        guard seconds > 0, seconds <= DurationParser.maximum, activeTimers.count < Self.maximumTimers else { return nil }
        let timer = NemoTimer(id: id, label: label, duration: seconds, state: .running,
                              endDate: now.addingTimeInterval(seconds), pausedRemaining: seconds)
        timers.append(timer)
        return timer
    }

    public mutating func pause(_ id: UUID, now: Date) {
        update(id) { timer in
            guard timer.state == .running else { return }
            timer.pausedRemaining = timer.remaining(at: now)
            timer.state = .paused
        }
    }

    public mutating func resume(_ id: UUID, now: Date) {
        update(id) { timer in
            guard timer.state == .paused else { return }
            timer.endDate = now.addingTimeInterval(timer.pausedRemaining)
            timer.state = .running
        }
    }

    public mutating func cancel(_ id: UUID) {
        timers.removeAll { $0.id == id }
    }

    /// Starts the timer over from its full length.
    public mutating func restart(_ id: UUID, now: Date) {
        update(id) { timer in
            timer.endDate = now.addingTimeInterval(timer.duration)
            timer.pausedRemaining = timer.duration
            timer.state = .running
        }
    }

    /// Adds time to a running or paused timer; a finished one starts again with just the added time.
    public mutating func add(_ seconds: TimeInterval, to id: UUID, now: Date) {
        guard seconds > 0 else { return }
        update(id) { timer in
            switch timer.state {
            case .running:
                timer.endDate = timer.endDate.addingTimeInterval(seconds)
                timer.duration += seconds
            case .paused:
                timer.pausedRemaining += seconds
                timer.duration += seconds
            case .finished, .missed:
                timer.duration = seconds
                timer.endDate = now.addingTimeInterval(seconds)
                timer.pausedRemaining = seconds
                timer.state = .running
            }
        }
    }

    /// Marks running timers whose end has passed as finished and returns them.
    @discardableResult
    public mutating func expire(at now: Date) -> [NemoTimer] {
        settle(at: now, as: .finished)
    }

    /// Like `expire`, for timers that ran out while the app wasn't running.
    @discardableResult
    public mutating func expireMissed(at now: Date) -> [NemoTimer] {
        settle(at: now, as: .missed)
    }

    public mutating func dismissFinished() {
        timers.removeAll { !$0.isActive }
    }

    public mutating func prune(at now: Date) {
        timers.removeAll { !$0.isActive && now.timeIntervalSince($0.endDate) > Self.finishedRetention }
    }

    private mutating func settle(at now: Date, as state: NemoTimer.State) -> [NemoTimer] {
        var settled: [NemoTimer] = []
        for index in timers.indices where timers[index].state == .running && timers[index].endDate <= now {
            timers[index].state = state
            timers[index].pausedRemaining = 0
            settled.append(timers[index])
        }
        return settled
    }

    private mutating func update(_ id: UUID, _ change: (inout NemoTimer) -> Void) {
        guard let index = timers.firstIndex(where: { $0.id == id }) else { return }
        change(&timers[index])
    }
}

/// JSON persistence for any `Codable` state, tolerant of a missing or corrupt file.
public struct JSONFileStore<Value: Codable & Sendable>: Sendable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public func load() -> Value? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(Value.self, from: data)
    }

    public func save(_ value: Value) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        guard let data = try? encoder.encode(value) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    public func remove() {
        try? FileManager.default.removeItem(at: url)
    }
}
