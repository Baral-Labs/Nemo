import Foundation

/// Local, backend-neutral execution of remote read requests: opt-in gate (default off), allowlist,
/// argument/result size limits, deadlines, bounded concurrency, bounded duplicate suppression and cancellation.
@MainActor
public final class RemoteCapabilityHost {
    public struct Limits: Sendable {
        public var maxConcurrent = 2
        public var maxArgumentBytes = 4_096
        public var maxResultBytes = 60_000
        public var rememberedIDs = 256
        public init() {}
    }

    /// The user's local opt-in. Turning it off cancels running work.
    public var isEnabled: Bool { didSet { if !isEnabled { cancelAll() } } }
    public let executor: any RemoteCapabilityExecutor
    private let limits: Limits
    private let now: @Sendable () -> Date
    private var running: [String: Task<RemoteResult, Never>] = [:]
    private var seenOrder: [String] = []
    private var seen: Set<String> = []

    public init(executor: any RemoteCapabilityExecutor, isEnabled: Bool = false, limits: Limits = Limits(),
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.executor = executor; self.isEnabled = isEnabled; self.limits = limits; self.now = now
    }

    /// Capabilities to advertise: none unless the user opted in.
    public var advertised: [RemoteCapability] { isEnabled ? executor.capabilities : [] }
    public var inFlight: Int { running.count }

    /// The outcome, or nil for a duplicate invocation id (the first one owns the reply; never executed twice).
    public func handle(_ invocation: RemoteInvocation) async -> RemoteResult? {
        guard !seen.contains(invocation.id) else { return nil }
        remember(invocation.id)
        guard isEnabled else { return .failure(.optedOut) }
        guard executor.capabilities.contains(where: { $0.name == invocation.capability }) else { return .failure(.unknownCapability) }
        guard invocation.arguments.count <= limits.maxArgumentBytes else { return .failure(.argumentsTooLarge) }
        guard (try? JSONSerialization.jsonObject(with: invocation.arguments)) is [String: Any] else { return .failure(.malformed) }
        let remaining = invocation.deadline.timeIntervalSince(now())
        guard remaining > 0 else { return .failure(.expired) }
        guard running.count < limits.maxConcurrent else { return .failure(.busy) }
        let executor = self.executor
        let task = Task<RemoteResult, Never> { await Self.race(seconds: remaining) { await executor.execute(invocation) } }
        running[invocation.id] = task
        let result = await task.value
        running[invocation.id] = nil
        if case .success(let data) = result, data.count > limits.maxResultBytes { return .failure(.resultTooLarge) }
        return result
    }

    public func cancel(_ id: String) { running[id]?.cancel() }
    public func cancelAll() { for task in running.values { task.cancel() } }

    private func remember(_ id: String) {
        seen.insert(id); seenOrder.append(id)
        if seenOrder.count > limits.rememberedIDs { seen.remove(seenOrder.removeFirst()) }
    }

    /// First of: the work, the deadline, or cancellation. An executor that ignores cancellation cannot hold the reply.
    nonisolated static func race(seconds: Double, work: @escaping @Sendable () async -> RemoteResult) async -> RemoteResult {
        let race = Race()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                race.start(continuation)
                race.add(Task { race.finish(await work()) })
                race.add(Task {
                    do { try await Task.sleep(for: .seconds(seconds)); race.finish(.failure(.timeout)) } catch {}
                })
            }
        } onCancel: { race.finish(.failure(.cancelled)) }
    }
}

private final class Race: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<RemoteResult, Never>?
    private var finished: RemoteResult?
    private var tasks: [Task<Void, Never>] = []

    func start(_ continuation: CheckedContinuation<RemoteResult, Never>) {
        let done: RemoteResult? = lock.withLock {
            if let finished { return finished }
            self.continuation = continuation; return nil
        }
        if let done { continuation.resume(returning: done) }
    }
    func add(_ task: Task<Void, Never>) {
        let done = lock.withLock { tasks.append(task); return finished != nil }
        if done { task.cancel() }
    }
    func finish(_ result: RemoteResult) {
        let (waiter, toCancel): (CheckedContinuation<RemoteResult, Never>?, [Task<Void, Never>]) = lock.withLock {
            guard finished == nil else { return (nil, []) }
            finished = result
            defer { continuation = nil }
            return (continuation, tasks)
        }
        waiter?.resume(returning: result)
        for task in toCancel { task.cancel() }
    }
}
