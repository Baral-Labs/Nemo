import Foundation
import NemoHermes

@main struct HermesIntegrationTests {
    @MainActor static func main() async throws {
        let suite = "nemo.hermes.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = MemoryCredentials()
        let host = MockHTTP(.password)
        let settings = HermesServerSettings(defaults: defaults, credentials: store)
        var draft = HermesServerSettings.Draft()
        draft.dashboardURL = host.address.absoluteString
        draft.username = "alice"
        draft.password = "password-fixture"
        draft.defaultProfile = "work"
        draft.expectedInstallID = "host-1"
        draft.headers = [.init(name: "CF-Access-Client-Secret", value: "proxy-secret")]
        try settings.save(draft)

        let saved = try required(defaults.data(forKey: HermesServerSettings.defaultsKey))
        let text = String(decoding: saved, as: UTF8.self)
        precondition(!text.contains("password-fixture") && !text.contains("proxy-secret"))
        let reloaded = HermesServerSettings(defaults: defaults, credentials: store)
        let restored = try reloaded.draft()
        precondition(restored.dashboardURL == draft.dashboardURL && restored.username == "alice")
        precondition(restored.password == "password-fixture" && restored.headers.first?.value == "proxy-secret")
        precondition(restored.expectedInstallID == "host-1" && restored.defaultProfile == "work")
        let oldPassword = try required(reloaded.configuration.passwordAccount)
        let oldHeader = try required(reloaded.configuration.headers.first?.id)
        var invalid = restored
        invalid.headers[0].name = "Cookie"
        do { try reloaded.save(invalid); preconditionFailure("Unsafe header was accepted") }
        catch HermesError.invalidHeader {}
        let unchangedPassword = try store.string(for: oldPassword)
        precondition(unchangedPassword == "password-fixture")
        let failing = HermesServerSettings(defaults: defaults, credentials: FailingCredentials(backing: store))
        let existingAccounts = store.accounts()
        do { try failing.save(restored); preconditionFailure("Failed Keychain write was accepted") }
        catch HermesCredentialStoreError.writeFailed {}
        precondition(store.accounts() == existingAccounts && failing.configuration == reloaded.configuration)

        let probeSocket = ScriptedSocket(), probeFactory = SocketFactory([probeSocket])
        let probeConnection = try HermesConnection(address: host.address,
            authentication: .password(username: "alice", password: nil, credentialKey: oldPassword),
            expectedInstallID: "host-1", credentialStore: store, configuration: mockConfiguration())
        let probeGateway = probeConnection.gateway(options: .init(socketFactory: { probeFactory.make($0) }))
        let count = try await reloaded.testConnection(using: probeConnection)
        await probeSocket.waitForCancellation()
        let probeCalls = await probeSocket.sent("session.list")
        precondition(count == 1 && probeCalls.count == 1 && probeGateway.state == .closed)

        let socket = ScriptedSocket(), factory = SocketFactory([socket])
        let connection = try HermesConnection(address: host.address,
            authentication: .password(username: "alice", password: nil, credentialKey: oldPassword),
            expectedInstallID: "host-1", credentialStore: store, configuration: mockConfiguration())
        let gateway = connection.gateway(options: .init(socketFactory: { factory.make($0) }))
        let controller = HermesSessionController(settings: reloaded, connectionFactory: { connection })
        try await controller.listSessions()
        precondition(controller.sessions.count == 1)
        precondition(host.requests("/api/sessions").count == 1)
        try await controller.openSession(key: "stored")
        precondition(controller.state == .connected && controller.snapshot != nil && controller.history != nil)
        _ = try await controller.send("Hello")
        try await socket.emit(.object(["session_id": .string("runtime"), "seq": .number(1),
            "type": .string("message.start"), "payload": .object([:])]))
        try await socket.emit(.object(["session_id": .string("runtime"), "seq": .number(2),
            "type": .string("message.delta"), "payload": .object(["text": .string("Hi")])]))
        try await socket.emit(.object(["session_id": .string("runtime"), "seq": .number(3),
            "type": .string("approval.request"), "execution_generation": .number(3),
            "payload": .object(["prompt_id": .string("approve")])]))
        try await socket.emit(.object(["session_id": .string("runtime"), "seq": .number(4),
            "type": .string("clarify.request"), "execution_generation": .number(3),
            "payload": .object(["prompt_id": .string("clarify")])]))
        // The socket delivers the earlier events before this RPC reply.
        _ = try await controller.steer("More detail")
        precondition(controller.items.contains { $0.kind == .user("Hello") })
        precondition(controller.items.contains { $0.kind == .assistant("Hi", streaming: true) })
        _ = try await controller.answerApproval(id: "approve", choice: .once)
        _ = try await controller.answerClarification(id: "clarify", answer: "A")
        _ = try await controller.stop()
        let approval = try required(await socket.sent("approval.respond").first)
        let clarify = try required(await socket.sent("clarify.respond").first)
        precondition(approval["params"]["execution_generation"].integer == 3)
        precondition(clarify["params"]["answer"].text == "A")
        controller.close()
        await socket.waitForCancellation()
        precondition(controller.state == .closed && controller.items.isEmpty && gateway.state == .closed)
        do { _ = try await controller.send("Do not send"); preconditionFailure("Closed controller sent a prompt") }
        catch HermesError.stale {}
        let sentPrompts = await socket.sent("prompt.submit")
        precondition(sentPrompts.count == 1)

        let legacySocket = ScriptedSocket(canonical: false), legacyFactory = SocketFactory([legacySocket])
        let legacyConnection = try HermesConnection(address: host.address,
            authentication: .password(username: "alice", password: nil, credentialKey: oldPassword),
            credentialStore: store, configuration: mockConfiguration())
        _ = legacyConnection.gateway(options: .init(socketFactory: { legacyFactory.make($0) }))
        let legacy = HermesSessionController(settings: reloaded, connectionFactory: { legacyConnection })
        try await legacy.openSession(key: "stored")
        try await legacySocket.emitRequest(id: "legacy-approval", method: "approval", sessionID: "runtime")
        try await legacySocket.emitRequest(id: "legacy-question", method: "clarify", sessionID: "runtime")
        _ = try await legacy.stop()
        _ = try await legacy.answerApproval(id: "legacy-approval", choice: .once)
        _ = try await legacy.answerClarification(id: "legacy-question", answer: "A")
        let legacyApprovals = await legacySocket.sent("approval.respond")
        let legacyAnswers = await legacySocket.sent("request.answer")
        precondition(legacyApprovals.first?["params"]["request_id"].text == "legacy-approval")
        precondition(legacyAnswers.first?["params"]["result"]["answer"].text == "A")
        precondition(legacy.serverRequests.isEmpty)
        legacy.close()
        await legacySocket.waitForCancellation()

        let openingSocket = ScriptedSocket(ready: false), openingFactory = SocketFactory([openingSocket])
        let openingConnection = try HermesConnection(address: host.address,
            authentication: .password(username: "alice", password: nil, credentialKey: oldPassword),
            credentialStore: store, configuration: mockConfiguration())
        let openingGateway = openingConnection.gateway(options: .init(socketFactory: { openingFactory.make($0) }))
        let openingController = HermesSessionController(settings: reloaded, connectionFactory: { openingConnection })
        let opening = Task { @MainActor in try await openingController.listSessions() }
        await openingSocket.waitForReceive()
        openingController.close()
        await openingSocket.waitForCancellation()
        do { try await opening.value; preconditionFailure("Closed while opening but still connected") }
        catch {}
        precondition(openingGateway.state == .closed && openingController.state == .closed)

        let changedSocket = ScriptedSocket(), changedFactory = SocketFactory([changedSocket])
        let changedConnection = try HermesConnection(address: host.address,
            authentication: .password(username: "alice", password: nil, credentialKey: oldPassword),
            credentialStore: store, configuration: mockConfiguration())
        _ = changedConnection.gateway(options: .init(socketFactory: { changedFactory.make($0) }))
        let changedController = HermesSessionController(settings: reloaded, connectionFactory: { changedConnection })
        try await changedController.listSessions()

        var open = restored
        open.authentication = .open
        open.password = ""
        try reloaded.save(open)
        await changedSocket.waitForCancellation()
        precondition(changedController.state == .closed)
        let removedPassword = try store.string(for: oldPassword)
        let removedHeader = try store.string(for: oldHeader)
        precondition(removedPassword == nil && removedHeader == nil)
        let openReload = HermesServerSettings(defaults: defaults, credentials: store)
        let openDraft = try openReload.draft()
        precondition(openDraft.authentication == .open && openDraft.password.isEmpty)
        precondition(openDraft.headers.first?.value == "proxy-secret")
        print("Hermes settings, credentials, session commands and socket teardown checks passed.")
    }

    private static func required<T>(_ value: T?) throws -> T {
        guard let value else { throw HermesError.unsupported }
        return value
    }
}

private struct FailingCredentials: HermesCredentialStore {
    let backing: MemoryCredentials
    func string(for account: String) throws -> String? { try backing.string(for: account) }
    func set(_ value: String?, for account: String) throws {
        if value != nil, account.hasPrefix("hermes.server.header.") { throw HermesCredentialStoreError.writeFailed }
        try backing.set(value, for: account)
    }
}
