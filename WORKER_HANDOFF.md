# Worker handoff: remote read-only capability bridge (2.1)

Status: **vertical slice implemented and tested locally. Not committed, installed, deployed or restarted.** The live Hermes checkout was only read. This is not an approval; Mira's review is pending.

## Transport rationale
Hermes already serves plugin JSON-RPC methods (`plugin.<id>.<name>`) on its authenticated web-session gateway. Before calling a plugin handler it checks that the connected account may control the named `session_id` (`gateway/session_plugin_rpc.py: call_plugin_rpc`, `session:control`). Plugins push session-scoped events to that session's viewers only (`ctx.emit_to_session`), and they can register model tools. So the bridge reuses the Chat's existing outbound, authenticated socket: Nemo opens no listener, there is no new channel, no Hermes core edit and no new dependency. TLS for remote hosts follows the existing `HermesConnection` rules.

## Files
- `integrations/hermes-nemo/nemo_remote/` — the Hermes plugin: bridge core, the `register|withdraw|result` RPCs, the `invoke|cancel` events, and the `nemo_device` model tool (list/invoke). Leases last 90 s.
- `integrations/hermes-nemo/tests/test_bridge.py` — 16 unit tests.
- `integrations/hermes-nemo/tests/test_loopback.py` — **new**. A real loopback test over websockets on 127.0.0.1 with token authentication and account-to-session authorization. The real plugin is loaded through `register(ctx)`, the model tool is invoked, and a fake Nemo client with a fake executor answers over the socket.
- `Packages/NemoCore/Sources/NemoCore/RemoteCapabilities/RemoteCapability.swift`, `RemoteCapabilityHost.swift` — backend-neutral types plus the local gate: opt-in, allowlist, size limits, deadline, concurrency, bounded duplicate memory and cancel.
- `Packages/NemoCore/Sources/NemoHermes/HermesRemoteCapabilityBridge.swift` — the Hermes adapter. **New:** lease renewal every 30 s, which re-registers with the same registration ID. Renewal is cancelled on stop or disconnect. A failed renewal drops the registration and moves to the `failed("lease")` state.
- `Packages/NemoCore/Sources/NemoHermes/HermesCall.swift` — the `pluginRPC` case, which accepts only `plugin.` methods.
- `Apps/macOS/Nemo/AI/Hermes/CalendarRemoteExecutor.swift` — **new**. Handles `calendar.upcoming_events` (days 1–14, limit up to 50). It reads only when `EKEventStore.authorizationStatus(.event) == .fullAccess` and otherwise returns `permission_denied`. It **never prompts** and never works around macOS privacy permissions (TCC). Read-only.
- `Apps/macOS/Nemo/AI/Hermes/HermesSessionController.swift` — **new wiring**. Adds `remoteCapabilitiesEnabled`, stored in UserDefaults and **off by default**. `syncRemote()` registers when the setting is on and the session is connected, both on open and after each recovery; each reconnect gets a fresh registration ID, so nothing is replayed. `stopRemote()` runs everywhere the session is closed or replaced, including `close()`. The device ID is a random install ID, not a hardware ID or a secret, and nothing secret is logged.
- `Apps/macOS/Nemo/AI/Hermes/HermesChatView.swift` — adds a Toggle to the Chat "Hermes" menu: "Let Hermes read this Mac's upcoming calendar events".
- `Packages/NemoCore/Tests/NemoCoreTests/RemoteCapabilityHostTests.swift` — 10 tests.
- `Packages/NemoCore/Tests/NemoHermesTests/HermesRemoteCapabilityBridgeTests.swift` — **new**. 6 adapter tests through the real `HermesGateway`/`HermesSession` with `ScriptedSocket`.
- `docs/ROADMAP.md` — the 2.1 milestone: remote machine boundary; writes, background availability and DSH deferred.

## Commands run and results (this session)
- `python3 -m unittest discover -s tests -t .` (in integrations/hermes-nemo, system Python without websockets): 21 ran, OK. The 5 loopback tests were skipped.
- `/Users/vikrant/.hermes/hermes-agent/venv/bin/python -m unittest discover -s tests -t . -v`: **21/21 OK, including all 5 real-websocket loopback tests.** The Hermes venv interpreter was used read-only, only for its `websockets` 15.0.1. Loopback coverage:
  - unauthenticated connection refused (401)
  - round trip through the `nemo_device` tool, with provenance and the untrusted label
  - concurrent invocations correlated by invocation ID, and the run ID carried through
  - another account can't register into a session (`permission_denied`) and can't list or invoke (`no_device`)
  - disconnect makes the pending call fail, then the device is `device_unreachable` and removed
  - reconnecting with a new registration fails the old pending call as `superseded`, with no replay
- `swift build --package-path Packages/NemoCore`: Build complete.
- `swift test --package-path Packages/NemoCore --filter RemoteCapability`: 6/6 bridge tests and 10/10 host tests passed. Bridge coverage:
  - only its own session, device and registration are answered
  - duplicate invocations run once
  - opt-out advertises nothing
  - timeout and permission denial come back as structured errors
  - disconnect cancels local work and nothing is answered into the next connection
  - the lease renews with the same ID, stop withdraws and stops renewal, and a restart uses a new ID
- `swift test --package-path Packages/NemoCore` (full): all runs passed (450 tests/60 suites, 85/14, 138/24).
- `xcodegen generate` (`Nemo.xcodeproj` is gitignored), then `xcodebuild -project Nemo.xcodeproj -scheme Nemo -configuration Debug -destination 'platform=macOS' -derivedDataPath .build/xcode CODE_SIGNING_ALLOWED=NO build`: **BUILD SUCCEEDED**.

## Acceptance gaps (honest)
1. **The loopback server is a harness, not the Hermes gateway process.** It follows Hermes's plugin RPC and session-event contract, which I checked by reading the source, but `AuthorityConnection` was not exercised end to end. pytest isn't installed in the Hermes venv, and I didn't touch the live checkout. Next step: an in-tree Hermes test that uses `PluginManager` with this plugin, like `tests/gateway/test_session_plugin_rpc.py`.
2. **There is no Swift-client-to-Python-server test.** The Swift side is tested with `ScriptedSocket`; the Python side over real websockets.
3. **Hermes doesn't tell plugins when a viewer disconnects.** A pending server-side invoke fails only at its deadline (20 s by default, 60 s at most) or on the next failed emit. Nemo cancels its local work right away.
4. **No Xcode/app UI tests and no manual run.** The toggle, the open/close wiring and the EventKit executor compile in the app build but were not exercised at runtime. Denial is tested with a fake executor, not real TCC.
5. **Session binding uses the runtime session ID** (`HermesSession.runtimeID`). This needs to be confirmed against a live server where compression changes the agent's ID (Hermes's `_live` maps it back).
6. This is read-only relaying of allowlisted reads. It is **not** general approval enforcement.

## Install (NOT performed)
1. Copy or symlink `integrations/hermes-nemo/nemo_remote` into the target profile's Hermes `plugins/` directory, and add `nemo_remote` to `plugins.enabled` in that profile's `config.yaml`.
2. Restart the Hermes gateway/web server so `plugin.nemo_remote.*` and the `nemo_device` tool load. Enable the `nemo_remote` toolset for the agent if toolsets are restricted.
3. Rebuild Nemo. Turn on the toggle in Chat's Hermes menu. macOS Calendar access must already be granted in Nemo's settings; a remote request never prompts for it.


## Rollout-blocker pass (follows MIRA_REVIEW.md; review file not edited)
Status: still **not committed, installed or deployed**. Live Hermes was only read. No calendar data was read.

### Fixed
- **Opt-in is per server and off by default.** `RemoteCapabilityConsent` (NemoCore) stores consent by server identity: scheme + lowercased host + port + path + `expectedInstallID`. A different host or install id starts off, and an unconfigured server can't be turned on. The old global `hermes.remoteCapabilities.enabled` key is **no longer read**, so earlier global consent doesn't carry over. The Chat toggle says "this Hermes server" and is disabled when no server is configured.
- **Registration readiness and errors are visible.** `HermesRemoteCapabilityBridge.onStateChange` reports state changes. The controller publishes `remoteStatus` (`off`, `waitingForConnection`, `registering`, `ready` or `failed(code)`), including lease loss and thrown start errors. The `try?` is gone. The Hermes menu shows "Calendar access: <status>", with plain messages for permission denied, plugin missing, too many devices, lease lost and transport errors.
- **Canonical session ID through compression.** The plugin now resolves every session ID it is given (in RPCs and in the `nemo_device` tool's list and invoke) to the canonical conversation ID. It uses Hermes's own resolver, `gateway.session_plugin_rpc._live`: the conversation ID, or the ID its resident agent currently has. The lookup runs on `active_authority(_ACTIVE_RUNNER)` inside `_plugin_home_scope(ctx._manager.owner_home)`, the same profile scoping `ctx.emit_to_session` uses, so it **never searches other profiles**. If the resolver is unavailable or fails, the ID passes through unchanged and scope never widens. Note: `_live` is a private Hermes helper, so this depends on Hermes internals. A Hermes update that renames it falls back to the identity mapping, which is the old behaviour, not a security hole.

### New tests
- `integrations/hermes-nemo/tests/test_canonical.py` (4 tests). Using the agent's post-compression ID, list and invoke reach the registration made under the conversation ID, and the invoke is emitted to the conversation ID. An unresolved or failing resolver never widens scope. `hermes_resolver` resolves only inside the plugin's own profile scope, never finds another profile's session, and is the identity when no runner is present. These tests use stand-ins with the exact Hermes symbols, **not the live gateway**.
- `RemoteCapabilityConsentTests` (3): off by default, specific to each server and install id, unconfigured server can't be enabled, status messages.
- `HermesRemoteCapabilityBridgeTests.registrationReadinessIsObservable`.

### Results this pass
- Hermes venv Python (`python -m unittest discover -s tests -t .` in integrations/hermes-nemo): **25/25 OK**.
- `swift test --package-path Packages/NemoCore` (full): all runs passed. See the counts in the log.
- xcodegen + `xcodebuild … Debug CODE_SIGNING_ALLOWED=NO build`: **BUILD SUCCEEDED**. `git diff --check` is clean.

### Still open (honest)
- **Swift-client-to-Python wire test: not done.** Exact requirement: a Swift test (or a small CLI target) that runs the real `HermesConnection`/`HermesGateway` against a Python process serving Hermes's real web auth and the session websocket. That means the login and token exchange `HermesConnection` performs, session open/resume, `plugin.*` dispatch through `AuthorityConnection` with this plugin loaded through `PluginManager`, and plugin events. The current loopback harness implements only plugin RPC and events, not the gateway handshake `HermesConnection` needs. So it needs either the in-tree Hermes test server (`tests/gateway` fixtures, `_authority`) wrapped in a websocket endpoint, or a disposable real Hermes web server on a scratch `HERMES_HOME`. Neither may touch the live install.
- Compression canonicalization is verified against the real resolver's contract but **not on a live compressing session**. Verify on a scratch Hermes: register, force compression, then call `nemo_device list` and `invoke`.
- Unchanged from the review: no native disconnect notice from the server (deadline-bounded), no manual app/TCC test on the remote Mac, and EventKit cancellation is cooperative only.

## Swift-client ↔ real Hermes authority integration test (this pass)
Status: **done and passing locally. Not committed, installed or deployed.** No live server, no personal data. The Hermes checkout was only read and imported.

### What runs
- `Packages/NemoCore/Tests/NemoHermesE2EClient/main.swift` + `Package.swift` `executableTarget` (test-only, **not a product**). It uses the real `HermesConnection` (password sign-in, cookie, `api/auth/me`, `api/auth/ws-ticket`, ticket subprotocol upgrade), the real `HermesGateway` (`gateway.ready` handshake, `client.capabilities`, JSON-RPC), `session.resume`, and the real `HermesRemoteCapabilityBridge` + `RemoteCapabilityHost`. **Only fake:** the calendar executor, which returns one fixture event.
- `integrations/hermes-nemo/verify_swift_e2e.py` (pytest). A disposable aiohttp server on 127.0.0.1:0 with a scratch `HERMES_HOME` (tmp_path). The HTTP auth routes are minimal stand-ins, but WS tickets use Hermes' real `dashboard_auth.ws_tickets.mint_ticket/consume_ticket`. The socket is served by Hermes' **real `tui_gateway.ws.handle_ws` → `AuthorityConnection`** (authority built like `tests.gateway.test_surface_admission._authority`), with `nemo_remote` loaded by the **real `PluginManager`**. The model side is the real registered `nemo_device` tool handler; the model reply callback is fake.
- Proven: forged or missing upgrade tickets get 401; a wrong password gives `rejected(401)` at sign-in. Then connect → resume → **register** (state `registered`) → tool `list` shows `device000` (and nothing for session `private`) → tool **invoke** → Hermes emits a plugin event → the Swift bridge runs the local executor (`{"days":2,"limit":3}`) → `plugin.nemo_remote.result` → the tool returns `ok` with the fixture event and `provenance.trust=untrusted_external_content` → **withdraw** (list is empty, invoke fails). Finally, a second non-operator account registering into a session it doesn't own → **`permission_denied`**.

### Real incompatibility found and fixed
Hermes refuses unauthorized `plugin.*` RPCs with a JSON-RPC **error** (`code 4001`, `data.reason=permission_denied`) before the plugin runs. `HermesGateway` reduced this to `rejected(4001)`, so the bridge showed **`failed("transport")`**. Fix: `HermesGateway` now throws `HermesPluginRefusal(code, reason)` for `plugin.*` methods that carry a reason. Other methods are unchanged. The bridge maps that to `failed(reason)` / `RemoteFailure(reason)`. Regression test: `HermesRemoteCapabilityBridgeTests.hermesAuthorityRefusalSurfacesItsReason` (plus a `ScriptedSocket.setRefusal(_:error:)` helper). It also checks that non-plugin calls still throw `rejected(4001)`.

### Finding (Hermes policy, not changed)
The dashboard socket (`chat_ws.py`) always runs with `operator=True`, and `session_authority.py:284` lets an operator control **any** session. So on a dashboard-gated connection, the owner can register into another user's session. Session isolation for Nemo holds only against non-operator accounts and grants. Worth a decision before multi-user rollout.

### Exact commands and results
- `swift build --package-path Packages/NemoCore --product NemoHermesE2EClient`: Build complete.
- `cd integrations/hermes-nemo && HERMES_DISABLE_LAZY_INSTALLS=1 PYTHONPATH=/Users/vikrant/.hermes/hermes-agent /Users/vikrant/.hermes/cache/scratch/nemo-review-venv/bin/python -P -m pytest --import-mode=importlib -c /dev/null -p no:cacheprovider verify_swift_e2e.py verify_authority.py`: **2 passed** (e2e 3.4 s, verify_authority 0.8 s).
  - `-P` is required, otherwise the local `tests/` package shadows Hermes' `tests`. `HERMES_DISABLE_LAZY_INSTALLS=1` is required, otherwise importing Hermes runs `hermes_bootstrap.prepare_launch`, which relaunches and "prepares dependencies for this data root". **That happened twice during this pass** before I found the opt-out; it failed with `No module named '_pytest'`. Afterwards the scratch venv still had pytest. I found no new files in the Hermes checkout, but did not exhaustively audit what the dependency step touched.
  - Pytest's stdout report is swallowed after Hermes import; use `--junitxml` to read failures.
- `swift test --package-path Packages/NemoCore --filter RemoteCapability`: 8/8 bridge, 13/13 host+consent.
- `swift test --package-path Packages/NemoCore` (full): all passed (143/23, 43/3, 453/61, 85/14, 138/24).
- `git diff --check`: clean. The Xcode app build was not rerun this pass; the app doesn't use the changed APIs directly.

### Still open
Compression canonicalization on a live compressing session; server-side disconnect notice; manual app/TCC run. The auth HTTP routes in the e2e are stand-ins (the full Starlette web app isn't installable in the scratch venv), so the real `dashboard_auth` route handlers and middleware weren't exercised. Ticket mint/consume and everything from the socket inward are real.
