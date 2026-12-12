import Foundation
import Testing
@testable import NemoCore

final class FakeRemoteExecutor: RemoteCapabilityExecutor, @unchecked Sendable {
    enum Mode { case ok, slow, denied, huge }
    let mode: Mode
    private let lock = NSLock()
    private var count = 0
    var calls: Int { lock.withLock { count } }
    let capabilities = [RemoteCapability(name: "calendar.upcoming_events", description: "Upcoming events")]
    init(_ mode: Mode = .ok) { self.mode = mode }
    func execute(_ invocation: RemoteInvocation) async -> RemoteResult {
        lock.withLock { count += 1 }
        switch mode {
        case .ok: return .success(Data(#"{"events":[{"title":"Standup"}]}"#.utf8))
        case .slow:
            try? await Task.sleep(for: .seconds(30))
            return .success(Data("{}".utf8))
        case .denied: return .failure(.permissionDenied("Calendar"))
        case .huge: return .success(Data(("\"" + String(repeating: "x", count: 70_000) + "\"").utf8))
        }
    }
}

private func invocation(_ id: String = UUID().uuidString, capability: String = "calendar.upcoming_events",
                        arguments: String = "{}", in seconds: Double = 5) -> RemoteInvocation {
    RemoteInvocation(id: id, capability: capability, arguments: Data(arguments.utf8), deadline: Date().addingTimeInterval(seconds))
}

@Suite(.serialized) @MainActor struct RemoteCapabilityHostTests {
    @Test func optInIsOffByDefault() async {
        let executor = FakeRemoteExecutor(), host = RemoteCapabilityHost(executor: executor)
        #expect(host.advertised.isEmpty)
        #expect(await host.handle(invocation()) == .failure(.optedOut))
        #expect(executor.calls == 0)
    }

    @Test func successRoundtrip() async {
        let host = RemoteCapabilityHost(executor: FakeRemoteExecutor(), isEnabled: true)
        #expect(host.advertised.map(\.name) == ["calendar.upcoming_events"])
        guard case .success(let data)? = await host.handle(invocation()) else { Issue.record("expected success"); return }
        #expect(String(decoding: data, as: UTF8.self).contains("Standup"))
        #expect(host.inFlight == 0)
    }

    @Test func rejectsUnknownMalformedOversizedAndExpired() async {
        let executor = FakeRemoteExecutor(), host = RemoteCapabilityHost(executor: executor, isEnabled: true)
        #expect(await host.handle(invocation(capability: "shell.run")) == .failure(.unknownCapability))
        #expect(await host.handle(invocation(arguments: "[1]")) == .failure(.malformed))
        #expect(await host.handle(invocation(arguments: "not json")) == .failure(.malformed))
        let big = #"{"x":""# + String(repeating: "y", count: 5_000) + #""}"#
        #expect(await host.handle(invocation(arguments: big)) == .failure(.argumentsTooLarge))
        #expect(await host.handle(invocation(in: -1)) == .failure(.expired))
        #expect(executor.calls == 0)
    }

    @Test func duplicateIDIsNeverExecutedTwice() async {
        let executor = FakeRemoteExecutor(), host = RemoteCapabilityHost(executor: executor, isEnabled: true)
        #expect(await host.handle(invocation("dup-1")) != nil)
        #expect(await host.handle(invocation("dup-1")) == nil)
        #expect(executor.calls == 1)
    }

    @Test func duplicateMemoryIsBounded() async {
        var limits = RemoteCapabilityHost.Limits(); limits.rememberedIDs = 2
        let executor = FakeRemoteExecutor(), host = RemoteCapabilityHost(executor: executor, isEnabled: true, limits: limits)
        for id in ["a", "b", "c"] { _ = await host.handle(invocation(id)) }
        #expect(await host.handle(invocation("c")) == nil)
        #expect(await host.handle(invocation("a")) != nil)
    }

    @Test func permissionDeniedIsStructured() async {
        let host = RemoteCapabilityHost(executor: FakeRemoteExecutor(.denied), isEnabled: true)
        let result = await host.handle(invocation())
        guard case .failure(let failure)? = result else { Issue.record("expected failure"); return }
        #expect(failure.code == "permission_denied")
    }

    @Test func oversizedResultIsRefused() async {
        let host = RemoteCapabilityHost(executor: FakeRemoteExecutor(.huge), isEnabled: true)
        #expect(await host.handle(invocation()) == .failure(.resultTooLarge))
    }

    @Test func deadlineTimesOutSlowWork() async {
        let host = RemoteCapabilityHost(executor: FakeRemoteExecutor(.slow), isEnabled: true)
        let start = Date()
        #expect(await host.handle(invocation(in: 0.2)) == .failure(.timeout))
        #expect(Date().timeIntervalSince(start) < 3)
        #expect(host.inFlight == 0)
    }

    @Test func cancelAndOptOutStopRunningWork() async throws {
        let host = RemoteCapabilityHost(executor: FakeRemoteExecutor(.slow), isEnabled: true)
        let first = Task { await host.handle(invocation("c-1", in: 10)) }
        try await Task.sleep(for: .milliseconds(100))
        host.cancel("c-1")
        #expect(await first.value == .failure(.cancelled))
        let second = Task { await host.handle(invocation("c-2", in: 10)) }
        try await Task.sleep(for: .milliseconds(100))
        host.isEnabled = false
        #expect(await second.value == .failure(.cancelled))
        #expect(host.advertised.isEmpty)
    }

    @Test func concurrencyIsBounded() async throws {
        let host = RemoteCapabilityHost(executor: FakeRemoteExecutor(.slow), isEnabled: true)
        let a = Task { await host.handle(invocation(in: 10)) }, b = Task { await host.handle(invocation(in: 10)) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(await host.handle(invocation(in: 10)) == .failure(.busy))
        host.cancelAll()
        _ = await a.value; _ = await b.value
        #expect(host.inFlight == 0)
    }
}
