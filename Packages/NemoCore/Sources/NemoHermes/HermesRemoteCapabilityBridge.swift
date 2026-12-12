import Foundation
import NemoCore

/// Offers this Mac's opted-in read-only capabilities to ONE Hermes session over the Chat's existing,
/// already-authenticated outbound gateway socket (Hermes plugin `nemo_remote`, integrations/hermes-nemo).
/// Nemo never listens. Hermes authorizes every plugin RPC against the named session; invocations arrive
/// as session-scoped plugin events and are answered by `plugin.nemo_remote.result`.
/// Disconnect cancels local work; a reconnect registers a NEW registration id, so nothing is replayed.
@MainActor
public final class HermesRemoteCapabilityBridge {
    public static let protocolVersion = "nemo.remote.v1"
    static let prefix = "plugin.nemo_remote."
    public enum State: Equatable, Sendable { case idle, registering, registered, failed(String) }

    public private(set) var state: State = .idle { didSet { if state != oldValue { onStateChange?(state) } } }
    /// Observes registration readiness/failure so callers can show it (UI must not swallow errors).
    public var onStateChange: ((State) -> Void)?
    public private(set) var registrationID: String?
    public let sessionID: String
    public let deviceID: String
    private let gateway: HermesGateway
    private let host: RemoteCapabilityHost
    private var observers: [UUID] = []
    private var work: Set<String> = []
    private let renewInterval: Duration
    private var renewTask: Task<Void, Never>?

    /// `renewInterval` must stay well under the plugin's lease (90 s) so an open Chat keeps its registration.
    public init(gateway: HermesGateway, sessionID: String, deviceID: String, host: RemoteCapabilityHost,
                renewInterval: Duration = .seconds(30)) {
        self.gateway = gateway; self.sessionID = sessionID; self.deviceID = deviceID; self.host = host
        self.renewInterval = renewInterval
    }

    /// Registers (or re-registers with a fresh id) while opted in; otherwise withdraws.
    public func start() async throws {
        stop()
        let capabilities = host.advertised
        guard !capabilities.isEmpty else { return }
        let registration = Self.newID()
        registrationID = registration
        state = .registering
        observers = [gateway.observeEvents { [weak self] frame in self?.receive(frame) },
                     gateway.observeDisconnect { [weak self] _ in self?.dropLocal() }]
        let params: [String: HermesJSON] = [
            "protocol": .string(Self.protocolVersion), "session_id": .string(sessionID),
            "device_id": .string(deviceID), "registration_id": .string(registration),
            "capabilities": .array(capabilities.map { capability in
                .object(["name": .string(capability.name), "description": .string(capability.description),
                         "read_only": .bool(true),
                         "input_schema": (try? JSONDecoder().decode(HermesJSON.self, from: capability.inputSchema)) ?? .object([:])])
            })]
        do {
            let reply = try await gateway.call(.pluginRPC(method: Self.prefix + "register", params: params))
            guard registrationID == registration else { return }
            guard reply["ok"].flag == true else {
                let code = reply["error"]["code"].text ?? "refused"
                dropLocal(); state = .failed(code); throw RemoteFailure(code, reply["error"]["message"].text ?? "")
            }
            state = .registered
            scheduleRenewal(registration, params: params)
        } catch let refusal as HermesPluginRefusal {
            // Hermes refused before the plugin ran (e.g. this account may not control the session).
            if registrationID == registration { dropLocal(); state = .failed(refusal.reason) }
            throw RemoteFailure(refusal.reason, "Hermes refused the registration")
        } catch {
            if registrationID == registration { dropLocal(); state = .failed("transport") }
            throw error
        }
    }

    /// Withdraw from the server (best effort) and cancel local work.
    public func stop() {
        guard let registration = registrationID else { dropLocal(); return }
        dropLocal()
        let gateway = self.gateway
        let params: [String: HermesJSON] = ["protocol": .string(Self.protocolVersion), "session_id": .string(sessionID),
                                            "device_id": .string(deviceID), "registration_id": .string(registration)]
        // Not cancelled by anyone: cancelling an in-flight gateway RPC retires the socket.
        Task { @MainActor in _ = try? await gateway.call(.pluginRPC(method: Self.prefix + "withdraw", params: params)) }
    }

    /// Re-sends `register` with the SAME registration id: the plugin extends the lease without failing pending work.
    private func scheduleRenewal(_ registration: String, params: [String: HermesJSON]) {
        let interval = renewInterval, gateway = self.gateway
        renewTask = Task { @MainActor [weak self] in
            while true {
                do { try await Task.sleep(for: interval) } catch { return }
                guard let self, self.registrationID == registration else { return }
                // Unstructured so cancelling renewal never cancels an in-flight RPC (that would retire the socket).
                let reply = try? await Task { @MainActor in
                    try await gateway.call(.pluginRPC(method: Self.prefix + "register", params: params))
                }.value
                guard self.registrationID == registration else { return }
                if reply?["ok"].flag != true { self.dropLocal(); self.state = .failed("lease"); return }
            }
        }
    }

    private func dropLocal() {
        renewTask?.cancel(); renewTask = nil
        registrationID = nil
        state = .idle
        for id in observers { gateway.removeObserver(id) }
        observers = []
        host.cancelAll()
    }

    private func receive(_ frame: HermesJSON) {
        guard let type = frame["type"].text, type.hasPrefix(Self.prefix) else { return }
        let p = frame["payload"]
        guard let registration = registrationID, p["protocol"].text == Self.protocolVersion,
              p["session_id"].text == sessionID, p["device_id"].text == deviceID,
              p["registration_id"].text == registration, let id = p["invocation_id"].text else { return }
        switch type {
        case Self.prefix + "cancel": host.cancel(id)
        case Self.prefix + "invoke":
            guard !work.contains(id) else { return }
            work.insert(id)
            let milliseconds = p["deadline_ms"].integer ?? 0
            let invocation = RemoteInvocation(
                id: id, capability: p["capability"].text ?? "",
                arguments: (try? JSONEncoder().encode(p["arguments"])) ?? Data(),
                deadline: Date(timeIntervalSince1970: Double(milliseconds) / 1000))
            Task { @MainActor [weak self] in
                guard let self else { return }
                let result = await self.host.handle(invocation)
                self.work.remove(id)
                // Duplicate, or the connection/registration changed: never deliver into another epoch.
                guard let result, self.registrationID == registration else { return }
                _ = try? await self.gateway.call(.pluginRPC(method: Self.prefix + "result",
                                                            params: self.resultParams(result, id: id, registration: registration)))
            }
        default: return
        }
    }

    private func resultParams(_ result: RemoteResult, id: String, registration: String) -> [String: HermesJSON] {
        var p: [String: HermesJSON] = ["protocol": .string(Self.protocolVersion), "session_id": .string(sessionID),
                                       "device_id": .string(deviceID), "registration_id": .string(registration),
                                       "invocation_id": .string(id)]
        switch result {
        case .success(let data):
            if let content = try? JSONDecoder().decode(HermesJSON.self, from: data) {
                p["ok"] = .bool(true); p["content"] = content
            } else {
                p["ok"] = .bool(false); p["error"] = .object(["code": .string("malformed"), "message": .string("result is not JSON")])
            }
        case .failure(let failure):
            p["ok"] = .bool(false)
            p["error"] = .object(["code": .string(failure.code), "message": .string(failure.message)])
        }
        return p
    }

    static func newID() -> String { UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() }
}
