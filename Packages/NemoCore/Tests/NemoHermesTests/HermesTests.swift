import Foundation
import Testing
@testable import NemoHermes

@Suite(.serialized) @MainActor struct HermesTests {
    private func passwordConnection(_ host: MockHTTP, store: MemoryCredentials = MemoryCredentials(),
                                    headers: [HermesHeader] = []) throws -> HermesConnection {
        try HermesConnection(address: host.address,
                             authentication: .password(username: "alice", password: "password-fixture", credentialKey: "server-1"),
                             headers: headers, credentialStore: store, configuration: mockConfiguration())
    }

    private func options(_ factory: SocketFactory, now: ContinuousClock.Instant = ContinuousClock().now) -> HermesGateway.Options {
        .init(socketFactory: { factory.make($0) }, now: { now }, automaticHeartbeat: false)
    }

    @Test func pinnedRevisionAndTolerantEvent() throws {
        #expect(NemoHermes.testedHermesAgentSHA == "3b421578588243f920886e6fe79a6faa87ea026e")
        let event = try JSONDecoder().decode(HermesJSON.self, from: Data(#"{"type":"message.delta","seq":3,"payload":{"text":"hi","new_field":{"x":[1,true,null]}},"future":"field"}"#.utf8))
        #expect(event["type"].text == "message.delta")
        #expect(event["payload"]["text"].text == "hi")
        #expect(event["payload"]["new_field"]["x"].list?.count == 3)
        #expect(event["omitted"] == .null)
    }

    @Test func passwordSignInStoresCredentialAndSessionCookie() async throws {
        let host = MockHTTP(.password), store = MemoryCredentials()
        let connection = try passwordConnection(host, store: store)
        defer { connection.retire() }
        try await connection.signIn()
        #expect(try store.string(for: "server-1") == "password-fixture")
        #expect(host.requests("/auth/password-login").count == 1)
        let body = try JSONDecoder().decode(HermesJSON.self, from: #require(host.requestBodies("/auth/password-login").first))
        #expect(body["username"].text == "alice")
        #expect(body["provider"].text == "basic")
        let identity = try #require(host.requests("/api/auth/me").first)
        #expect(identity.value(forHTTPHeaderField: "Cookie")?.contains("session=fixture-cookie") == true)
        #expect(connection.serverInstallID == "host-1")
        #expect(connection.serverVersion == "0.23.1")
    }

    @Test func imageUploadUsesAuthenticatedHermexRequestShape() async throws {
        let host = MockHTTP(.password)
        host.set("/api/chat/image-upload", MockReply(#"{"ok":true,"path":"/srv/image.png","mime_type":"image/png"}"#))
        let connection = try passwordConnection(host, headers: [.init(name: "CF-Access-Client-Id", value: "proxy")])
        defer { connection.retire() }
        let bytes = try await connection.data(.uploadImage(profile: "work team", filename: "image.png", dataURL: "data:image/png;base64,YQ=="))
        let reply = try JSONDecoder().decode(HermesJSON.self, from: bytes)
        #expect(reply["path"].text == "/srv/image.png")
        let request = try #require(host.requests("/api/chat/image-upload").first)
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(request.value(forHTTPHeaderField: "CF-Access-Client-Id") == "proxy")
        #expect(request.value(forHTTPHeaderField: "Cookie")?.contains("session=fixture-cookie") == true)
        #expect(URLComponents(url: try #require(request.url), resolvingAgainstBaseURL: false)?.queryItems == [URLQueryItem(name: "profile", value: "work team")])
        let body = try JSONDecoder().decode(HermesJSON.self, from: #require(host.requestBodies("/api/chat/image-upload").first))
        #expect(body["filename"].text == "image.png" && body["data_url"].text == "data:image/png;base64,YQ==")
        let file = try HermesCall.fileAttach(sessionID: "runtime", name: "id-file.txt", dataURL: "data:text/plain;base64,YQ==").params(canonical: false)
        #expect(file == ["session_id": .string("runtime"), "name": .string("id-file.txt"), "data_url": .string("data:text/plain;base64,YQ==")])
        let prompt = try HermesCall.promptSubmit(sessionID: "runtime", text: "look", fence: .init(profile: "work", generation: 1),
                                                 images: [.init(path: "/srv/image.png", mime: "image/png")]).params(canonical: true)
        #expect(prompt["attachments"]?.list?.first?["path"].text == "/srv/image.png")
        #expect(prompt["attachments"]?.list?.first?["mime"].text == "image/png")
    }

    @Test func skillsAndMemoryUseHermexRequestShapes() async throws {
        let host = MockHTTP(.password)
        host.set("/api/skills", MockReply(#"[{"name":"Demo","enabled":true}]"#))
        host.set("/api/skills/content", MockReply(##"{"name":"Demo","content":"# Demo"}"##))
        host.set("/api/memory", MockReply(#"{"memory":"agent","user":"person"}"#))
        host.set("/api/memory/write", MockReply(#"{"ok":true}"#))
        let connection = try passwordConnection(host)
        defer { connection.retire() }
        _ = try await connection.data(.skills(profile: "work team"))
        _ = try await connection.data(.skillContent(name: "C++ notes", profile: "work team"))
        _ = try await connection.data(.memory)
        _ = try await connection.data(.memoryWrite(section: .user, content: "hello"))
        let skills = try #require(host.requests("/api/skills").first)
        #expect(URLComponents(url: try #require(skills.url), resolvingAgainstBaseURL: false)?.queryItems == [URLQueryItem(name: "profile", value: "work team")])
        let content = try #require(host.requests("/api/skills/content").first)
        #expect(URLComponents(url: try #require(content.url), resolvingAgainstBaseURL: false)?.queryItems == [URLQueryItem(name: "name", value: "C++ notes"), URLQueryItem(name: "profile", value: "work team")])
        let write = try #require(host.requests("/api/memory/write").first)
        #expect(write.httpMethod == "POST")
        let body = try JSONDecoder().decode(HermesJSON.self, from: #require(host.requestBodies("/api/memory/write").first))
        #expect(body == .object(["section": .string("user"), "content": .string("hello")]))
        host.set("/api/memory/write", MockReply(#"{"error":"too long"}"#, status: 400))
        do {
            _ = try await connection.data(.memoryWrite(section: .memory, content: "too long"))
            Issue.record("Expected the server's length refusal")
        } catch { #expect((error as? HermesError) == .rejected(400)) }
        let params = try HermesCall.commandsCatalog(sessionID: "runtime").params(canonical: true)
        #expect(params == ["session_id": .string("runtime")])
    }

    @Test func closingCancelsAQueuedReconnectAndHeartbeat() async throws {
        let host = MockHTTP(.password)
        let socket = ScriptedSocket(), factory = SocketFactory([socket])
        let connection = try passwordConnection(host)
        let gateway = connection.gateway(options: .init(socketFactory: { factory.make($0) }))
        let session = HermesSession(gateway: gateway, profile: "work", storedKey: "stored")
        _ = try await session.reconnect()
        #expect(!gateway.isQuiescent)
        let (events, continuation) = AsyncStream<Void>.makeStream()
        session.onError = { _ in continuation.yield(()) }
        await socket.cancel()
        var iterator = events.makeAsyncIterator()
        _ = await iterator.next()
        #expect(session.hasReconnectTask)
        session.close()
        connection.retire()
        #expect(!session.hasReconnectTask && gateway.isQuiescent)
        continuation.finish()
    }

    @Test func modelAndReasoningControlsMatchHermexCalls() throws {
        let effort = try HermesCall.configReasoning(sessionID: "runtime", profile: "work", effort: "high").params(canonical: true)
        #expect(effort == ["session_id": .string("runtime"), "profile": .string("work"), "scope": .string("session"),
                           "key": .string("reasoning"), "value": .string("high")])
        #expect(throws: HermesError.self) {
            try HermesCall.configReasoning(sessionID: "runtime", profile: "work", effort: "unsupported").params(canonical: true)
        }
        let mutation = try HermesCall.mutateModel(profile: "work", runtime: "runtime", revision: 7, generation: 3,
                                                   model: "model", provider: "provider", confirm: "token").params(canonical: true)
        #expect(mutation["operation"] == .string("model"))
        #expect(mutation["expected_revision"] == .number(7) && mutation["expected_generation"] == .number(3))
        #expect(mutation["payload"] == .object(["model": .string("model"), "provider": .string("provider"), "confirm": .string("token")]))
    }

    @Test func openPageTokenIsUsedForRESTAndUpgrade() async throws {
        let host = MockHTTP(.open)
        let connection = try HermesConnection(address: host.address, authentication: .open,
                                               credentialStore: MemoryCredentials(), configuration: mockConfiguration())
        defer { connection.retire() }
        try await connection.signIn()
        let active = try #require(host.requests("/api/profiles/active").first)
        #expect(active.value(forHTTPHeaderField: "X-Hermes-Session-Token") == "page-secret")
        let upgrade = try await connection.gatewayUpgrade()
        #expect(URLComponents(url: try #require(upgrade.url), resolvingAgainstBaseURL: false)?.queryItems?.first?.value == "page-secret")
        #expect(upgrade.value(forHTTPHeaderField: "Sec-WebSocket-Protocol") == nil)
        #expect(host.requests("/api/auth/ws-ticket").isEmpty)
    }

    @Test func proxyHeadersAndTicketedUpgrade() async throws {
        let host = MockHTTP(.password)
        let socket = ScriptedSocket(), factory = SocketFactory([socket])
        let connection = try passwordConnection(host, headers: [HermesHeader(name: "CF-Access-Client-Id", value: "proxy-id"),
                                                                  HermesHeader(name: "CF-Access-Client-Secret", value: "proxy-secret")])
        defer { connection.retire() }
        let gateway = connection.gateway(profile: "work", options: options(factory))
        try await gateway.connect()
        let ticket = try #require(host.requests("/api/webapp/socket-ticket").first)
        #expect(ticket.httpMethod == "POST")
        #expect(ticket.value(forHTTPHeaderField: "CF-Access-Client-Secret") == "proxy-secret")
        let query = URLComponents(url: try #require(ticket.url), resolvingAgainstBaseURL: false)?.queryItems
        #expect(query?.contains(URLQueryItem(name: "socket", value: "gateway")) == true)
        #expect(query?.contains(URLQueryItem(name: "profile", value: "work")) == true)
        let upgrade = try #require(factory.requests.first)
        #expect(upgrade.url?.scheme == "wss")
        #expect(upgrade.url?.path == "/api/ws")
        #expect(upgrade.url?.query == nil)
        #expect(upgrade.value(forHTTPHeaderField: "Sec-WebSocket-Protocol") == "hermes-gateway-v1, hermes-gateway-ticket.ticket-fixture")
        #expect(upgrade.value(forHTTPHeaderField: "CF-Access-Client-Id") == "proxy-id")
        #expect(upgrade.value(forHTTPHeaderField: "CF-Access-Client-Secret") == "proxy-secret")
        let capabilities = await socket.sent("client.capabilities")
        #expect(capabilities.first?["params"]["server_requests"].flag == true)
        #expect(connection.gateway(profile: "work") === gateway)
    }

    @Test func concurrent401sShareExactlyOneReauthentication() async throws {
        let host = MockHTTP(.password)
        host.enableSimultaneousUnauthorized()
        let connection = try passwordConnection(host)
        defer { connection.retire() }
        try await connection.signIn()
        async let first = connection.data(.profilesActive)
        async let second = connection.data(.profilesActive)
        _ = try await (first, second)
        #expect(host.requests("/auth/password-login").count == 2)
        #expect(host.requests("/api/profiles/active").count == 4)
    }

    @Test func concurrentOpen401sSharePageTokenRefresh() async throws {
        let host = MockHTTP(.open)
        let connection = try HermesConnection(address: host.address, authentication: .open,
                                               credentialStore: MemoryCredentials(), configuration: mockConfiguration())
        defer { connection.retire() }
        try await connection.signIn()
        host.enableSimultaneousUnauthorized()
        async let first = connection.data(.profilesActive)
        async let second = connection.data(.profilesActive)
        _ = try await (first, second)
        #expect(host.requests("/").count == 2)
        #expect(host.requests("/api/profiles/active").count == 6)
        #expect(host.requests("/api/profiles/active").allSatisfy {
            $0.value(forHTTPHeaderField: "X-Hermes-Session-Token") == "page-secret"
        })
    }

    @Test func heartbeatAndSilenceMarkTheSocketStale() async throws {
        let host = MockHTTP(.password), socket = ScriptedSocket(), factory = SocketFactory([socket])
        let connection = try passwordConnection(host)
        defer { connection.retire() }
        let now = ContinuousClock().now
        let gateway = connection.gateway(options: options(factory, now: now))
        try await gateway.connect()
        gateway.heartbeatTick(at: now.advanced(by: .seconds(15)))
        await socket.waitForSent("gateway.ping")
        #expect(gateway.state == .connected)
        gateway.heartbeatTick(at: now.advanced(by: .seconds(45)))
        #expect(gateway.state == .stale)
    }

    @Test func reconnectReplaysCursorAndDoesNotResendPrompt() async throws {
        let host = MockHTTP(.password), first = ScriptedSocket(), second = ScriptedSocket()
        await second.setReplay(latest: 1)
        let factory = SocketFactory([first, second]), connection = try passwordConnection(host)
        defer { connection.retire() }
        let gateway = connection.gateway(profile: "work", options: options(factory))
        let session = HermesSession(gateway: gateway, profile: "work", storedKey: "stored", automaticReconnect: false)
        defer { session.close() }
        _ = try await session.reconnect()
        _ = try await session.call(.promptSubmit(sessionID: "runtime", text: "hello", fence: session.fence))
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            session.onEvent = { _ in continuation.resume() }
            Task {
                do { try await first.emit(.object(["session_id": .string("runtime"), "seq": .number(1), "type": .string("message.delta")])) }
                catch { Issue.record("Could not emit scripted event: \(error)"); continuation.resume() }
            }
        }
        #expect(session.sequence == 1)
        gateway.close()
        let recovery = try await session.reconnect()
        #expect(!recovery.reset)
        let replay = try #require(await second.sent("session.events.since").first)
        #expect(replay["params"]["last_seen"].integer == 1)
        #expect(replay["params"]["replay_epoch"].text == "session-epoch")
        #expect(replay["params"]["profile"].text == "work")
        #expect(await first.sent("prompt.submit").count == 1)
        #expect(await second.sent("prompt.submit").isEmpty)
        #expect(await second.sent("session.resume").count == 2)
    }

    @Test func recoveryDeduplicatesFramesHeldDuringReplay() async throws {
        let host = MockHTTP(.password), socket = ScriptedSocket(), factory = SocketFactory([socket])
        let first = HermesJSON.object(["session_id": .string("runtime"), "seq": .number(1), "type": .string("message.start")])
        let second = HermesJSON.object(["session_id": .string("runtime"), "seq": .number(2), "type": .string("message.delta")])
        await socket.setReplay(latest: 1, events: [first])
        await socket.setBeforeReplay([first, second])
        let connection = try passwordConnection(host)
        defer { connection.retire() }
        let gateway = connection.gateway(profile: "work", options: options(factory))
        let session = HermesSession(gateway: gateway, profile: "work", storedKey: "stored", automaticReconnect: false)
        defer { session.close() }
        let recovery = try await session.reconnect()
        #expect(recovery.replayedEvents == [first])
        #expect(recovery.bufferedEvents == [second])
        #expect(session.sequence == 2)
    }

    @Test func sessionRPCAndTranscriptShapes() async throws {
        let host = MockHTTP(.password), socket = ScriptedSocket(), factory = SocketFactory([socket])
        let connection = try passwordConnection(host)
        defer { connection.retire() }
        let gateway = connection.gateway(profile: "work", options: options(factory))
        try await gateway.connect()
        _ = try await gateway.call(.sessionNew(profile: "work", cwd: "/workspace"))
        _ = try await gateway.call(.promptSubmit(sessionID: "runtime", text: "hello", fence: .init(profile: "work", generation: 3)))
        _ = try await gateway.call(.approvalRespond(sessionID: "runtime", requestID: "prompt", choice: .once,
                                                    fence: .init(profile: "work", generation: 3)))
        _ = try await gateway.call(.clarifyRespond(sessionID: "runtime", promptID: "clarify", answer: "yes",
                                                   fence: .init(profile: "work", generation: 3)))
        _ = try await gateway.call(.requestAnswer(id: "request", result: .answer("yes")))
        _ = try await gateway.call(.clarifyLock(requestID: "request", questionID: "question", answer: "yes"))
        let create = try #require(await socket.sent("session.create").first)
        #expect(create["params"]["source"].text == "gui")
        #expect(create["params"]["cwd"].text == "/workspace")
        let prompt = try #require(await socket.sent("prompt.submit").first)
        #expect(prompt["params"]["queued"].flag == true)
        #expect(prompt["params"]["submission_id"].text?.isEmpty == false)
        let approval = try #require(await socket.sent("approval.respond").first)
        #expect(approval["params"]["prompt_id"].text == "prompt")
        #expect(approval["params"]["execution_generation"].integer == 3)
        let clarify = try #require(await socket.sent("clarify.respond").first)
        #expect(clarify["params"]["answer"].text == "yes")
        let legacy = try #require(await socket.sent("request.answer").first)
        #expect(legacy["params"]["result"]["answer"].text == "yes")
        let lock = try #require(await socket.sent("clarify.lock").first)
        #expect(lock["params"]["question_id"].text == "question")
        _ = try await connection.data(.sessionList(profile: "work", offset: 100))
        _ = try await connection.data(.sessionMessages(key: "stored", profile: "work", offset: 0))
        let list = try #require(host.requests("/api/sessions").first)
        let items = URLComponents(url: try #require(list.url), resolvingAgainstBaseURL: false)?.queryItems
        #expect(items?.contains(URLQueryItem(name: "offset", value: "100")) == true)
        let messages = try #require(host.requests("/api/sessions/stored/messages").first)
        let query = URLComponents(url: try #require(messages.url), resolvingAgainstBaseURL: false)?.queryItems
        #expect(query?.contains(URLQueryItem(name: "include_compacted", value: "true")) == true)
    }

    @Test func sharedSessionDetachesAfterLastHolderLeaves() async throws {
        let host = MockHTTP(.password), socket = ScriptedSocket(), factory = SocketFactory([socket])
        let connection = try passwordConnection(host)
        defer { connection.retire() }
        let gateway = connection.gateway(profile: "work", options: options(factory))
        let first = HermesSession(gateway: gateway, profile: "work", storedKey: "stored", automaticReconnect: false)
        let second = HermesSession(gateway: gateway, profile: "work", storedKey: "stored", automaticReconnect: false)
        _ = try await first.reconnect()
        _ = try await second.reconnect()
        first.close()
        _ = try await second.call(.approvalPending(sessionID: "runtime"))
        #expect(await socket.sent("session.detach").isEmpty)
        second.close()
        await socket.waitForSent("session.detach")
        let detaches = await socket.sent("session.detach")
        #expect(detaches.count == 1)
        #expect(detaches.first?["params"]["subscription_id"].text == "sub")
    }

    @Test func refusesUnsafeHeadersAndDoesNotStoreRejectedPassword() async throws {
        let host = MockHTTP(.password), store = MemoryCredentials()
        #expect(throws: HermesError.invalidHeader) {
            try passwordConnection(host, headers: [HermesHeader(name: "Cookie", value: "secret")])
        }
        #expect(throws: HermesError.invalidHeader) {
            try passwordConnection(host, headers: [HermesHeader(name: "X-Test", value: "secret\r\nInjected: yes")])
        }
        host.set("/api/auth/me", MockReply(#"{"provider":"other"}"#))
        let connection = try passwordConnection(host, store: store)
        defer { connection.retire() }
        do { try await connection.signIn(); Issue.record("Expected identity refusal") }
        catch let error as HermesError { #expect(error == .wrongIdentity) }
        #expect(try store.string(for: "server-1") == nil)
    }

    @Test func staleFencesAndReplayEpochRefusalsSurface() async throws {
        let host = MockHTTP(.password), socket = ScriptedSocket(), factory = SocketFactory([socket])
        await socket.setRefusal("session.interrupt")
        let connection = try passwordConnection(host)
        defer { connection.retire() }
        let gateway = connection.gateway(profile: "work", options: options(factory))
        let session = HermesSession(gateway: gateway, profile: "work", storedKey: "stored", automaticReconnect: false)
        defer { session.close() }
        _ = try await session.reconnect()
        do {
            _ = try await session.call(.sessionInterrupt(sessionID: "runtime", fence: session.fence))
            Issue.record("Expected stale generation refusal")
        } catch let error as HermesFenceRefusal {
            #expect(error.reason == .generation)
            #expect(error.generation == 4)
        }
        let sent = try #require(await socket.sent("session.interrupt").first)
        #expect(sent["params"]["execution_generation"].integer == 3)
        await socket.setReplay(latest: 0, requireSnapshot: true)
        do {
            _ = try await session.reconnect()
            Issue.record("Expected replay snapshot refusal")
        } catch let error as HermesError { #expect(error == .replayRequiresSnapshot) }
    }

    @Test func hostIdentityAndVersionAreChecked() async throws {
        let host = MockHTTP(.password)
        let connection = try HermesConnection(address: host.address,
            authentication: .password(username: "alice", password: "pass", credentialKey: "key"),
            expectedInstallID: "another-install", credentialStore: MemoryCredentials(), configuration: mockConfiguration())
        defer { connection.retire() }
        do { try await connection.signIn(); Issue.record("Expected different host") }
        catch let error as HermesError { #expect(error == .differentHost) }
        #expect(host.requests("/auth/password-login").isEmpty)

        let oldHost = MockHTTP(.password)
        oldHost.set("/api/status", MockReply(#"{"auth_required":true,"auth_providers":["basic"],"version":"0.20.0"}"#))
        let oldConnection = try passwordConnection(oldHost)
        defer { oldConnection.retire() }
        do { try await oldConnection.signIn(); Issue.record("Expected old host refusal") }
        catch let error as HermesError { #expect(error == .outdated("0.20.0")) }
        #expect(oldHost.requests("/auth/password-login").isEmpty)
    }
}
