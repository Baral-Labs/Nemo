import Foundation
import NemoAI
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
        let created = try await controller.newSession()
        precondition(created == "stored")
        try await controller.changeSession(key: "stored", profile: "work", title: "Renamed")
        try await controller.changeSession(key: "stored", profile: "work", title: nil)
        let mutations = await socket.sent("session.mutate")
        precondition(mutations.count == 2 && mutations[0]["params"]["operation"].text == "rename")
        precondition(mutations[0]["params"]["payload"]["title"].text == "Renamed")
        precondition(mutations[1]["params"]["expected_revision"].integer == 7)
        precondition(mutations[1]["params"]["expected_generation"].integer == 3)
        try await controller.openSession(key: "stored")
        host.set("/api/profiles/active", MockReply(#"{"current":"work"}"#))
        host.set("/api/memory", MockReply(#"{"memory":"agent","user":"person","memory_char_limit":5,"user_char_limit":10}"#))
        host.set("/api/memory/write", MockReply(#"{"ok":true}"#))
        let serverMemory = try await controller.loadMemory()
        precondition(serverMemory.agent == "agent" && serverMemory.user == "person")
        do {
            try await controller.saveMemory(section: .memory, content: "123456", memory: serverMemory)
            preconditionFailure("Over-limit memory was accepted")
        } catch is HermesMemoryLimitError {}
        precondition(host.requests("/api/memory/write").isEmpty)
        try await controller.saveMemory(section: .user, content: "friend", memory: serverMemory)
        precondition(host.requests("/api/memory/write").count == 1)
        host.set("/api/profiles/active", MockReply(#"{"current":"another-profile"}"#))
        do {
            try await controller.saveMemory(section: .user, content: "friend", memory: serverMemory)
            preconditionFailure("Memory write went to the wrong profile")
        } catch HermesError.unsupported {}
        precondition(host.requests("/api/memory/write").count == 1)
        host.set("/api/profiles/active", MockReply(#"{"current":"work"}"#))
        let projectRequests = await socket.sent("projects.tree").count
        try await socket.emit(.object(["type": .string("sessions.changed"), "payload": .object([:])]))
        await socket.waitForSent("projects.tree", count: projectRequests + 1)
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
        precondition(controller.state == .closed && controller.items.isEmpty && gateway.state == .closed && gateway.isQuiescent)
        do { _ = try await controller.send("Do not send"); preconditionFailure("Closed controller sent a prompt") }
        catch HermesError.stale {}
        let sentPrompts = await socket.sent("prompt.submit")
        precondition(sentPrompts.count == 1)

        try slashCatalogTests()
        sidebarAndScrollTests()
        queueAndContextTests()
        let queueSocket = ScriptedSocket(), queueFactory = SocketFactory([queueSocket])
        await queueSocket.setPendingApprovals([.object(["request_id": .string("restored"), "command": .string("pwd")])])
        await queueSocket.setSnapshotExtras(["prompts": .array([.object([
            "prompt_id": .string("restored-question"), "kind": .string("clarify"), "execution_generation": .number(3),
            "question": .string("Which?"), "choices": .array([.string("A"), .string("B")]), "multi_select": .bool(true)
        ])])])
        let queueConnection = try HermesConnection(address: host.address,
            authentication: .password(username: "alice", password: nil, credentialKey: oldPassword),
            credentialStore: store, configuration: mockConfiguration())
        _ = queueConnection.gateway(options: .init(socketFactory: { queueFactory.make($0) }))
        let queueRemote = HermesSessionController(settings: reloaded, connectionFactory: { queueConnection })
        let queueCoordinator = HermesChatCoordinator(remote: queueRemote)
        queueCoordinator.selectedID = "work\u{1f}stored"
        queueCoordinator.selectedKey = "stored"
        queueCoordinator.selectedProfile = "work"
        try await queueRemote.openSession(key: "stored", profile: "work")
        precondition(queueRemote.items.contains { item in
            if case .approval(let request) = item.kind { return request.id == "restored" && request.generation == 3 && !request.settled }
            return false
        })
        _ = try await queueRemote.answerApproval(id: "restored", choice: .deny)
        precondition(queueRemote.items.contains { item in
            if case .approval(let request) = item.kind { return request.id == "restored" && request.settled && request.outcome == "deny" }
            return false
        })
        precondition(queueRemote.items.contains { item in
            if case .clarify(let request) = item.kind { return request.id == "restored-question" && !request.settled }
            return false
        })
        _ = try await queueRemote.answerClarification(id: "restored-question", answer: #"["A","B"]"#)
        precondition(queueRemote.items.contains { item in
            if case .clarify(let request) = item.kind { return request.id == "restored-question" && request.outcome == #"["A","B"]"# }
            return false
        })
        _ = try await queueRemote.send("first")
        queueCoordinator.draft = "second"
        queueCoordinator.context = [.text("selected", name: "Selected text")]
        queueCoordinator.queue()
        queueCoordinator.draft = "remove me"
        queueCoordinator.queue()
        queueCoordinator.draft = "third"
        queueCoordinator.queue()
        queueCoordinator.removeQueued(queueCoordinator.queued[1].id)
        precondition(queueCoordinator.queued.count == 2)
        try await queueSocket.emit(.object(["session_id": .string("runtime"), "seq": .number(1),
            "type": .string("message.start"), "payload": .object([:])]))
        _ = try await queueRemote.stop() // RPC reply is a barrier for the preceding event.
        let beforeDrain = await queueSocket.sent("prompt.submit")
        precondition(beforeDrain.count == 1)
        try await queueSocket.emit(.object(["session_id": .string("runtime"), "seq": .number(2),
            "type": .string("message.complete"), "payload": .object([:])]))
        await queueSocket.waitForSent("prompt.submit", count: 2)
        let queuedSecond = await queueSocket.sent("prompt.submit")[1]["params"]["text"].text
        precondition(queuedSecond == ChatMessage.user("second", attachments: [.text("selected", name: "Selected text")]).textWithInlinedFiles)
        try await queueSocket.emit(.object(["session_id": .string("runtime"), "seq": .number(3),
            "type": .string("message.start"), "payload": .object([:])]))
        try await queueSocket.emit(.object(["session_id": .string("runtime"), "seq": .number(4),
            "type": .string("message.complete"), "payload": .object([:])]))
        await queueSocket.waitForSent("prompt.submit", count: 3)
        let third = await queueSocket.sent("prompt.submit")[2]["params"]["text"].text
        precondition(third == "third")
        queueCoordinator.close()
        await queueSocket.waitForCancellation()
        precondition(queueCoordinator.queues.sessions.isEmpty)
        // Exercise the same lifecycle object used by the window delegate and mode picker.
        let modeSocket = ScriptedSocket(), modeFactory = SocketFactory([modeSocket])
        let modeConnection = try HermesConnection(address: host.address,
            authentication: .password(username: "alice", password: nil, credentialKey: oldPassword),
            credentialStore: store, configuration: mockConfiguration())
        let modeGateway = modeConnection.gateway(options: .init(socketFactory: { modeFactory.make($0) }))
        let modeRemote = HermesSessionController(settings: reloaded, connectionFactory: { modeConnection })
        let coordinator = HermesChatCoordinator(remote: modeRemote)
        let mode = HermesChatMode { coordinator.close() }
        mode.select(.hermes)
        try await modeRemote.listSessions()
        mode.select(.local)
        await modeSocket.waitForCancellation()
        precondition(modeGateway.state == .closed && modeGateway.isQuiescent && modeRemote.state == .closed && mode.mode == .local)

        let closeSocket = ScriptedSocket(), closeFactory = SocketFactory([closeSocket])
        let closeConnection = try HermesConnection(address: host.address,
            authentication: .password(username: "alice", password: nil, credentialKey: oldPassword),
            credentialStore: store, configuration: mockConfiguration())
        let closeGateway = closeConnection.gateway(options: .init(socketFactory: { closeFactory.make($0) }))
        let closeRemote = HermesSessionController(settings: reloaded, connectionFactory: { closeConnection })
        let closeCoordinator = HermesChatCoordinator(remote: closeRemote)
        let windowMode = HermesChatMode { closeCoordinator.close() }
        windowMode.select(.hermes)
        try await closeRemote.listSessions()
        windowMode.close()
        await closeSocket.waitForCancellation()
        precondition(closeGateway.state == .closed && closeGateway.isQuiescent && closeRemote.state == .closed && windowMode.mode == .local)

        let sleepSocket = ScriptedSocket(), sleepFactory = SocketFactory([sleepSocket])
        let sleepConnection = try HermesConnection(address: host.address,
            authentication: .password(username: "alice", password: nil, credentialKey: oldPassword),
            credentialStore: store, configuration: mockConfiguration())
        let sleepGateway = sleepConnection.gateway(options: .init(socketFactory: { sleepFactory.make($0) }))
        let sleepRemote = HermesSessionController(settings: reloaded, connectionFactory: { sleepConnection })
        let sleepCoordinator = HermesChatCoordinator(remote: sleepRemote)
        let sleepMode = HermesChatMode { sleepCoordinator.close() }
        sleepMode.select(.hermes)
        try await sleepRemote.openSession(key: "stored")
        sleepMode.suspend()
        await sleepSocket.waitForCancellation()
        precondition(sleepGateway.isQuiescent && sleepRemote.state == .closed && sleepMode.mode == .hermes)
        sleepMode.close()
        precondition(sleepGateway.isQuiescent && sleepMode.mode == .local)

        // A replayed turn is hidden only when every persisted row is in the HTTP history.
        let historyHost = MockHTTP(.password)
        historyHost.set("/api/sessions/stored/messages", MockReply(#"{"messages":[{"id":31,"role":"user","content":"Hi"},{"id":32,"role":"assistant","content":"Hello"}]}"#))
        let replaySocket = ScriptedSocket(), replayFactory = SocketFactory([replaySocket])
        let replayFrames: [HermesJSON] = [
            .object(["session_id": .string("runtime"), "seq": .number(1), "type": .string("message.start"), "payload": .object([:])]),
            .object(["session_id": .string("runtime"), "seq": .number(2), "type": .string("message.delta"), "payload": .object(["text": .string("Hello")])]),
            .object(["session_id": .string("runtime"), "seq": .number(3), "type": .string("message.complete"),
                "payload": .object(["text": .string("Hello"), "persisted_turn": .object([
                    "complete": .bool(true), "user_row_id": .number(31), "final_assistant_row_id": .number(32)])])])
        ]
        await replaySocket.setReplay(latest: 3, events: replayFrames)
        let replayConnection = try HermesConnection(address: historyHost.address,
            authentication: .password(username: "alice", password: nil, credentialKey: oldPassword),
            credentialStore: store, configuration: mockConfiguration())
        _ = replayConnection.gateway(options: .init(socketFactory: { replayFactory.make($0) }))
        let replayRemote = HermesSessionController(settings: reloaded, connectionFactory: { replayConnection })
        try await replayRemote.openSession(key: "stored")
        precondition(replayRemote.items.contains { $0.kind == .assistant("Hello", streaming: false) })
        precondition(!replayRemote.displayItems.contains { $0.kind == .assistant("Hello", streaming: false) })
        precondition(HermesHistoryProjection.items(replayRemote.history, live: replayRemote.displayItems)
            .filter { $0.kind == .assistant("Hello", streaming: false) }.count == 1)
        replayRemote.close()
        await replaySocket.waitForCancellation()

        historyHost.set("/api/sessions/stored/messages", MockReply(#"{"messages":[{"id":31,"role":"user","content":"Hi"}]}"#))
        let partialSocket = ScriptedSocket(), partialFactory = SocketFactory([partialSocket])
        await partialSocket.setReplay(latest: 3, events: replayFrames)
        let partialConnection = try HermesConnection(address: historyHost.address,
            authentication: .password(username: "alice", password: nil, credentialKey: oldPassword),
            credentialStore: store, configuration: mockConfiguration())
        _ = partialConnection.gateway(options: .init(socketFactory: { partialFactory.make($0) }))
        let partialRemote = HermesSessionController(settings: reloaded, connectionFactory: { partialConnection })
        try await partialRemote.openSession(key: "stored")
        precondition(partialRemote.displayItems.contains { $0.kind == .assistant("Hello", streaming: false) })
        partialRemote.close()
        await partialSocket.waitForCancellation()

        let multiSocket = ScriptedSocket(), multiFactory = SocketFactory([multiSocket])
        let project: HermesJSON = .object(["id": .string("same-project"), "label": .string("Project"),
                                           "sessionIds": .array([.string("stored")])])
        await multiSocket.setProfiles([.object(["name": .string("work")]), .object(["name": .string("personal")])],
                                      projects: ["work": [project], "personal": [project]])
        let multiConnection = try HermesConnection(address: host.address,
            authentication: .password(username: "alice", password: nil, credentialKey: oldPassword),
            credentialStore: store, configuration: mockConfiguration())
        _ = multiConnection.gateway(options: .init(socketFactory: { multiFactory.make($0) }))
        let multi = HermesSessionController(settings: reloaded, connectionFactory: { multiConnection })
        try await multi.listSessions()
        let multiGroups = HermesSidebarModel.groups(rows: multi.sessions, projects: multi.projects, defaultProfile: "work", search: "")
        precondition(Set(multiGroups.map(\.title)) == ["work · Project", "personal · Project"])
        precondition(Set(multiGroups.flatMap(\.sessions).map(\.id)).count == 2)
        try await multi.openSession(key: "stored", profile: "personal")
        let resumes = await multiSocket.sent("session.resume")
        precondition(resumes.last?["params"]["profile"].text == "personal")
        multi.close()
        await multiSocket.waitForCancellation()

        let legacySocket = ScriptedSocket(canonical: false), legacyFactory = SocketFactory([legacySocket])
        await legacySocket.setSnapshotExtras(["open_requests": .array([.object([
            "id": .string("restored-batch"), "method": .string("clarify"), "params": .object([
                "session_id": .string("runtime"), "questions": .array([.object([
                    "qid": .string("q1"), "question": .string("Which branch?"), "multi_select": .bool(true)
                ])])
            ])
        ])])])
        let legacyConnection = try HermesConnection(address: host.address,
            authentication: .password(username: "alice", password: nil, credentialKey: oldPassword),
            credentialStore: store, configuration: mockConfiguration())
        _ = legacyConnection.gateway(options: .init(socketFactory: { legacyFactory.make($0) }))
        let legacy = HermesSessionController(settings: reloaded, connectionFactory: { legacyConnection })
        try await legacy.openSession(key: "stored")
        precondition(legacy.items.contains { item in
            if case .clarify(let request) = item.kind { return request.id == "restored-batch" && !request.settled }
            return false
        })
        try await legacy.answerQuestions(id: "restored-batch", answers: [(id: "q1", answer: #"["main","dev"]"#)])
        let locks = await legacySocket.sent("clarify.lock")
        precondition(locks.first?["params"]["question_id"].text == "q1")
        precondition(locks.first?["params"]["answer"].text == #"["main","dev"]"#)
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

        let legacyDeleteSocket = ScriptedSocket(canonical: false), legacyDeleteFactory = SocketFactory([legacyDeleteSocket])
        let legacyDeleteConnection = try HermesConnection(address: host.address,
            authentication: .password(username: "alice", password: nil, credentialKey: oldPassword),
            credentialStore: store, configuration: mockConfiguration())
        _ = legacyDeleteConnection.gateway(options: .init(socketFactory: { legacyDeleteFactory.make($0) }))
        let legacyDelete = HermesSessionController(settings: reloaded, connectionFactory: { legacyDeleteConnection })
        try await legacyDelete.openSession(key: "stored")
        try await legacyDelete.changeSession(key: "stored", profile: "work", title: nil)
        let legacyClosed = await legacyDeleteSocket.sent("session.close")
        let legacyDeleted = await legacyDeleteSocket.sent("session.delete")
        precondition(legacyClosed.count == 1 && legacyDeleted.first?["params"]["session_id"].text == "stored")
        legacyDelete.close()
        await legacyDeleteSocket.waitForCancellation()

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

    private static func slashCatalogTests() throws {
        let json = try JSONDecoder().decode(HermesJSON.self, from: Data(#"{"canon":{"/model":"/model","/m":"/model","/help":"/help"},"pairs":[["/model","Switch model"],["/m","alias"],["/help","Get help"]]}"#.utf8))
        let skills = try JSONDecoder().decode(HermesJSON.self, from: Data(#"[{"name":"Web Search","enabled":true,"description":"Find pages"},{"name":"Hidden","enabled":false},{"name":"model","enabled":true}]"#.utf8))
        let rows = HermesSuggestion.catalog(json, skills: skills)
        precondition(rows.map(\.name) == ["model", "help", "web-search"])
        precondition(HermesSuggestion.matching("/mod", in: rows).first?.name == "model")
        precondition(HermesSuggestion.matching("/srch", in: rows).first?.name == "web-search")
        precondition(HermesSuggestion.matching("/find", in: rows).first?.name == "web-search")
        precondition(HermesSuggestion.matching("hi /m", in: rows).isEmpty)
        precondition(HermesSuggestion.matching("/model extra", in: rows).isEmpty)
    }

    private static func sidebarAndScrollTests() {
        let rows: [HermesJSON] = [
            .object(["id": .string("one"), "title": .string("Release notes"), "profile": .string("work"),
                     "cwd": .string("/code/app"), "last_active": .number(10)]),
            .object(["id": .string("two"), "title": .string("Tests"), "profile": .string("work"),
                     "last_active": .number(20)]),
            .object(["id": .string("three"), "title": .string("Dinner")])
        ]
        let projects: HermesJSON = .object(["projects": .array([
            .object(["id": .string("p"), "label": .string("Product"), "_nemo_profile": .string("work"),
                     "sessionIds": .array([.string("one")])])
        ])])
        let groups = HermesSidebarModel.groups(rows: rows, projects: projects, defaultProfile: "default", search: "")
        precondition(Set(groups.map(\.title)) == Set(["work · Product", "work", "default"]))
        precondition(HermesSidebarModel.groups(rows: rows, projects: projects, defaultProfile: "default", search: "PRODUCT")
            .flatMap(\.sessions).map(\.key) == ["one"])
        precondition(HermesSidebarModel.groups(rows: rows, projects: .null, defaultProfile: "default", search: "/code")
            .first?.title == "app")
        precondition(HermesSidebarModel.groups(rows: rows, projects: projects, defaultProfile: "default", search: "missing").isEmpty)
        let sameFolderNames: [HermesJSON] = [
            .object(["id": .string("a"), "cwd": .string("/one/app")]),
            .object(["id": .string("b"), "cwd": .string("/two/app")])
        ]
        precondition(HermesSidebarModel.groups(rows: sameFolderNames, projects: .null, defaultProfile: "default", search: "").count == 2)
        precondition(HermesScrollPolicy.following(current: true, distance: 400, userScrolled: false))
        precondition(!HermesScrollPolicy.following(current: true, distance: 81, userScrolled: true))
        precondition(!HermesScrollPolicy.following(current: false, distance: 10, userScrolled: false))
        precondition(HermesScrollPolicy.following(current: false, distance: 80, userScrolled: true))

        let history: HermesJSON = .object(["messages": .array([
            .object(["role": .string("user"), "content": .string("Hi"), "timestamp": .number(100)]),
            .object(["role": .string("assistant"), "content": .string("Hello")])
        ])])
        let live: [HermesTranscriptEvent] = [.init(id: "live", kind: .user("Hi")),
                                            .init(id: "reply", kind: .assistant("Hello", streaming: true))]
        let snapshot: HermesJSON = .object(["inflight": .object(["started_at": .number(99)])])
        precondition(HermesHistoryProjection.items(history, live: live, snapshot: snapshot, inFlightUserID: "live") == live)
        precondition(HermesHistoryProjection.items(history, live: live).count == 4)
    }

    private static func queueAndContextTests() {
        let first = HermesQueuedPrompt(text: "one", files: [])
        let second = HermesQueuedPrompt(text: "two", files: [])
        let third = HermesQueuedPrompt(text: "three", files: [])
        var queues = HermesPromptQueues()
        queues.append(first, session: "work")
        queues.append(second, session: "work")
        queues.append(third, session: "work")
        queues.append(second, session: "personal")
        queues.remove(second.id, session: "work")
        precondition(queues.items(for: "work").map(\.text) == ["one", "three"])
        precondition(queues.items(for: "personal").map(\.text) == ["two"])
        queues.clear()
        precondition(queues.sessions.isEmpty)
        let chips: [AIAttachment] = [.text("Text", name: "Selected text"), .text("App: Editor", name: "Front app: Editor")]
        let actual = ChatMessage.user("Question", attachments: chips).textWithInlinedFiles
        precondition(actual == "<file name=\"Selected text\">\nText\n</file>\n\n<file name=\"Front app: Editor\">\nApp: Editor\n</file>\n\nQuestion")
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
