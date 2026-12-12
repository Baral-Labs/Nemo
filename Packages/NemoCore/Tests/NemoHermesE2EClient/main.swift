// Test-only client (not a product): drives the REAL HermesConnection/HermesGateway/HermesRemoteCapabilityBridge
// against the disposable Python server in integrations/hermes-nemo/verify_swift_e2e.py.
// Only the native calendar executor is fake. Usage: NemoHermesE2EClient <base-url> <password> [badpassword]
import Foundation
import NemoCore
import NemoHermes

final class MemoryStore: HermesCredentialStore, @unchecked Sendable {
    private var values: [String: String] = [:]
    func string(for account: String) throws -> String? { values[account] }
    func set(_ value: String?, for account: String) throws { values[account] = value }
}

struct FakeCalendar: RemoteCapabilityExecutor {
    var capabilities: [RemoteCapability] {
        [RemoteCapability(name: "calendar.upcoming_events", description: "Upcoming calendar events (fixture)")]
    }
    func execute(_ invocation: RemoteInvocation) async -> RemoteResult {
        say("EXECUTED \(invocation.capability) \(String(decoding: invocation.arguments, as: UTF8.self))")
        return .success(Data(#"{"events":[{"title":"Fixture standup","start":"2026-12-14T09:00:00Z"}]}"#.utf8))
    }
}

func say(_ line: String) { print(line); fflush(stdout) }

@MainActor func run() async -> Int32 {
    let args = CommandLine.arguments
    guard args.count >= 3, let base = URL(string: args[1]) else { say("USAGE"); return 2 }
    do {
        let connection = try HermesConnection(
            address: base, authentication: .password(username: (args.count > 3 && args[3] == "guest") ? "guest" : "owner", password: args[2], credentialKey: "e2e"),
            credentialStore: MemoryStore())
        let mode = args.count > 3 ? args[3] : "owner"
        if mode == "badpassword" {
            do { try await connection.signIn(); say("UNEXPECTED_SIGNIN"); return 1 }
            catch { say("SIGNIN_REJECTED \(error)"); return 0 }
        }
        let gateway = connection.gateway()
        try await gateway.connect()
        say("CONNECTED")
        if mode == "guest" {
            // Unauthorized: a non-operator account registering into a session it does not own.
            let host = RemoteCapabilityHost(executor: FakeCalendar(), isEnabled: true)
            let foreign = HermesRemoteCapabilityBridge(gateway: gateway, sessionID: "private", deviceID: "device001", host: host)
            do { try await foreign.start(); say("UNEXPECTED_REGISTER") }
            catch let failure as RemoteFailure { say("REJECTED \(failure.code) state=\(foreign.state)") }
            catch { say("REJECTED_ERROR \(error) state=\(foreign.state)") }
            connection.retire(); say("DONE"); return 0
        }
        _ = try await gateway.call(.sessionResume(profile: ProcessInfo.processInfo.environment["E2E_PROFILE"] ?? "default",
                                                  sessionID: "s"))
        say("RESUMED")
        let host = RemoteCapabilityHost(executor: FakeCalendar(), isEnabled: true)
        let bridge = HermesRemoteCapabilityBridge(gateway: gateway, sessionID: "s", deviceID: "device000", host: host)
        try await bridge.start()
        say("REGISTERED \(bridge.registrationID ?? "-") state=\(bridge.state)")
        let command = await Task.detached { readLine() }.value
        guard command == "WITHDRAW" else { say("NO_WITHDRAW"); return 1 }
        bridge.stop()
        try await Task.sleep(for: .milliseconds(800))
        say("WITHDRAWN state=\(bridge.state)")
        connection.retire()
        say("DONE")
        return 0
    } catch {
        say("FAILED \(error)")
        return 1
    }
}

exit(await run())
