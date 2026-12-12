import Foundation
import Testing
import NemoCore
@testable import NemoHermes

private struct FakeExecutor: RemoteCapabilityExecutor {
    var delay: Duration = .zero
    var denied = false
    var capabilities: [RemoteCapability] { [RemoteCapability(name: "calendar.upcoming_events", description: "fake")] }
    func execute(_ invocation: RemoteInvocation) async -> RemoteResult {
        if denied { return .failure(.permissionDenied("Calendar")) }
        try? await Task.sleep(for: delay)
        if Task.isCancelled { return .failure(.cancelled) }
        return .success(Data(#"{"events":[{"title":"Standup"}]}"#.utf8))
    }
}

@Suite(.serialized) @MainActor struct HermesRemoteCapabilityBridgeTests {
    let device = "device00000000000000000000000001"

    private func fixture(_ executor: FakeExecutor = FakeExecutor(), enabled: Bool = true, renew: Duration = .seconds(30))
        async throws -> (HermesConnection, HermesSession, ScriptedSocket, RemoteCapabilityHost, HermesRemoteCapabilityBridge) {
        let http = MockHTTP(.password), socket = ScriptedSocket(), factory = SocketFactory([socket])
        let connection = try HermesConnection(address: http.address,
            authentication: .password(username: "alice", password: "password-fixture", credentialKey: "server-1"),
            headers: [], credentialStore: MemoryCredentials(), configuration: mockConfiguration())
        let gateway = connection.gateway(options: .init(socketFactory: { factory.make($0) }, now: { ContinuousClock().now }, automaticHeartbeat: false))
        let session = HermesSession(gateway: gateway, profile: "work", storedKey: "stored", automaticReconnect: false)
        _ = try await session.reconnect()
        let host = RemoteCapabilityHost(executor: executor, isEnabled: enabled)
        let bridge = HermesRemoteCapabilityBridge(gateway: gateway, sessionID: "runtime", deviceID: device, host: host,
                                                  renewInterval: renew)
        return (connection, session, socket, host, bridge)
    }

    private func invoke(_ id: String, registration: String, session: String = "runtime", device: String? = nil,
                        deadline: Date = Date().addingTimeInterval(5)) -> HermesJSON {
        .object(["type": .string("plugin.nemo_remote.invoke"), "session_id": .string(session), "payload": .object([
            "protocol": .string("nemo.remote.v1"), "invocation_id": .string(id), "session_id": .string(session),
            "device_id": .string(device ?? self.device), "registration_id": .string(registration),
            "capability": .string("calendar.upcoming_events"), "arguments": .object(["days": .number(1)]),
            "deadline_ms": .number((deadline.timeIntervalSince1970 * 1000).rounded())])])
    }

    private func until(_ condition: () -> Bool) async {
        for _ in 0..<300 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func registersAndAnswersOnlyItsOwnSessionAndDevice() async throws {
        let (connection, session, socket, _, bridge) = try await fixture()
        defer { session.close(); connection.retire() }
        try await bridge.start()
        #expect(bridge.state == .registered)
        let register = try #require(await socket.sent("plugin.nemo_remote.register").first)["params"]
        #expect(register["session_id"].text == "runtime" && register["device_id"].text == device)
        #expect(register["capabilities"].list?.first?["read_only"].flag == true)
        let registration = try #require(bridge.registrationID)
        try await socket.emit(invoke("other-session-0001", registration: registration, session: "someone-else"))
        try await socket.emit(invoke("other-device-00001", registration: registration, device: "anotherdevice0001"))
        try await socket.emit(invoke("stale-registration", registration: "registrationold01"))
        try await socket.emit(invoke("invocation-000001", registration: registration))
        await socket.waitForSent("plugin.nemo_remote.result")
        try? await Task.sleep(for: .milliseconds(100))
        let results = await socket.sent("plugin.nemo_remote.result")
        #expect(results.count == 1)
        let p = results[0]["params"]
        #expect(p["invocation_id"].text == "invocation-000001" && p["ok"].flag == true)
        #expect(p["content"]["events"].list?.first?["title"].text == "Standup")
        #expect(p["session_id"].text == "runtime" && p["registration_id"].text == registration)
    }

    @Test func duplicateInvocationRunsOnce() async throws {
        let (connection, session, socket, _, bridge) = try await fixture(FakeExecutor(delay: .milliseconds(50)))
        defer { session.close(); connection.retire() }
        try await bridge.start()
        let registration = try #require(bridge.registrationID)
        try await socket.emit(invoke("duplicate-0000001", registration: registration))
        try await socket.emit(invoke("duplicate-0000001", registration: registration))
        await socket.waitForSent("plugin.nemo_remote.result")
        try? await Task.sleep(for: .milliseconds(200))
        try await socket.emit(invoke("duplicate-0000001", registration: registration))
        try? await Task.sleep(for: .milliseconds(150))
        #expect(await socket.sent("plugin.nemo_remote.result").count == 1)
    }

    @Test func optedOutAdvertisesNothing() async throws {
        let (connection, session, socket, _, bridge) = try await fixture(enabled: false)
        defer { session.close(); connection.retire() }
        try await bridge.start()
        #expect(bridge.registrationID == nil && bridge.state == .idle)
        #expect(await socket.sent("plugin.nemo_remote.register").isEmpty)
    }

    @Test func timeoutAndPermissionDenialAreStructuredErrors() async throws {
        let (connection, session, socket, _, bridge) = try await fixture(FakeExecutor(delay: .seconds(10)))
        defer { session.close(); connection.retire() }
        try await bridge.start()
        let registration = try #require(bridge.registrationID)
        try await socket.emit(invoke("timeout-000000001", registration: registration, deadline: Date().addingTimeInterval(0.2)))
        await socket.waitForSent("plugin.nemo_remote.result")
        let p = try #require(await socket.sent("plugin.nemo_remote.result").first)["params"]
        #expect(p["ok"].flag == false && p["error"]["code"].text == "timeout")

        let (c2, s2, socket2, _, bridge2) = try await fixture(FakeExecutor(denied: true))
        defer { s2.close(); c2.retire() }
        try await bridge2.start()
        try await socket2.emit(invoke("denied-0000000001", registration: try #require(bridge2.registrationID)))
        await socket2.waitForSent("plugin.nemo_remote.result")
        let d = try #require(await socket2.sent("plugin.nemo_remote.result").first)["params"]
        #expect(d["ok"].flag == false && d["error"]["code"].text == "permission_denied")
    }

    @Test func disconnectCancelsWorkAndNeverAnswersIntoTheNextEpoch() async throws {
        let (connection, session, socket, host, bridge) = try await fixture(FakeExecutor(delay: .seconds(10)))
        defer { session.close(); connection.retire() }
        try await bridge.start()
        let registration = try #require(bridge.registrationID)
        try await socket.emit(invoke("disconnect-000001", registration: registration))
        await until { host.inFlight == 1 }
        #expect(host.inFlight == 1)
        await socket.cancel()
        await until { host.inFlight == 0 && bridge.registrationID == nil }
        #expect(host.inFlight == 0 && bridge.registrationID == nil && bridge.state == .idle)
        #expect(await socket.sent("plugin.nemo_remote.result").isEmpty)
    }

    @Test func leaseIsRenewedWithSameRegistrationAndStopWithdraws() async throws {
        let (connection, session, socket, host, bridge) = try await fixture(renew: .milliseconds(50))
        defer { session.close(); connection.retire() }
        try await bridge.start()
        let registration = try #require(bridge.registrationID)
        await socket.waitForSent("plugin.nemo_remote.register", count: 3)
        let ids = await socket.sent("plugin.nemo_remote.register").map { $0["params"]["registration_id"].text }
        #expect(Set(ids) == [registration])
        bridge.stop()
        await socket.waitForSent("plugin.nemo_remote.withdraw")
        #expect(bridge.registrationID == nil && host.inFlight == 0)
        let renewals = await socket.sent("plugin.nemo_remote.register").count
        try? await Task.sleep(for: .milliseconds(200))
        #expect(await socket.sent("plugin.nemo_remote.register").count == renewals)
        // A fresh start (reconnect) uses a NEW registration id: nothing is replayed onto it.
        try await bridge.start()
        #expect(bridge.registrationID != nil && bridge.registrationID != registration)
        bridge.stop()
    }

    @Test func registrationReadinessIsObservable() async throws {
        let (connection, session, _, _, bridge) = try await fixture()
        defer { session.close(); connection.retire() }
        var seen: [HermesRemoteCapabilityBridge.State] = []
        bridge.onStateChange = { seen.append($0) }
        try await bridge.start()
        #expect(seen.contains(.registering) && seen.last == .registered)
        bridge.stop()
        #expect(seen.last == .idle)
    }

    /// Regression (found by integrations/hermes-nemo/verify_swift_e2e.py against the real AuthorityConnection):
    /// Hermes refuses an unauthorized plugin RPC with a JSON-RPC error `{code: 4001, data: {reason: permission_denied}}`
    /// before the plugin runs. That must surface as `failed("permission_denied")`, not a generic transport failure.
    @Test func hermesAuthorityRefusalSurfacesItsReason() async throws {
        let (connection, session, socket, _, bridge) = try await fixture()
        defer { session.close(); connection.retire() }
        await socket.setRefusal("plugin.nemo_remote.register", error: .object([
            "code": .number(4001), "message": .string("permission_denied"),
            "data": .object(["reason": .string("permission_denied")])]))
        await #expect(throws: RemoteFailure.self) { try await bridge.start() }
        #expect(bridge.state == .failed("permission_denied"))
        #expect(bridge.registrationID == nil)
        // Non-plugin calls keep the old mapping.
        await socket.setRefusal("session.list", error: .object([
            "code": .number(4001), "data": .object(["reason": .string("permission_denied")])]))
        let gateway = connection.gateway()  // same cached gateway the fixture's session uses
        await #expect(throws: HermesError.rejected(4001)) { _ = try await gateway.call(.sessionList(profile: "work")) }
    }
}
