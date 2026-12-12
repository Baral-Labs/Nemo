# Mira review — remote read-only capability bridge

Verdict: development checkpoint only; not approved for deployment or a claim of cross-machine end-to-end completion.

## Independently exercised
- Full `swift test --package-path Packages/NemoCore`: exit 0 (parent log in scratch).
- Xcode Debug app build with signing disabled: exit 0.
- Python unit + real-websocket harness tests under Hermes venv: all 21 passed, none skipped.
- `verify_authority.py` under a scratch review venv: 1 passed. Loads the actual plugin through Hermes PluginManager and exercises AuthorityConnection registration/withdrawal plus read-only actor and other-owner refusals. No live install changed.
- `git diff --check`: passed.

## Architecture review
Nemo outbound existing authenticated Chat gateway; session-scoped plugin RPC/events; explicit default-off calendar opt-in; no remote TCC prompt; allowlisted reads only; source/untrusted labels; bounded request/result sizes and concurrency; deadlines and registration epochs; renewal only while connected. Backend-neutral executor types remain separate from Hermes adapter.

## Remaining gates
- Resolved locally: real Swift client communicates over websocket with actual Hermes socket handler/AuthorityConnection and plugin manager: register, invoke fake native calendar, result with provenance, withdraw, and unauthorized refusals. Parent independently ran both integration tests: 2 passed. Parent fixed scratch profile-home discovery (nested ~/.hermes scratch was resolving to live root) without bypassing authorization. HTTP login routes remain test stand-ins; actual ticket mint/consume is exercised.
- Real Nemo app lifecycle/toggle/EventKit permission testing on the user's remote Mac. No private calendar was read by parent review.
- Canonical conversation/runtime IDs through compaction: current plugin keys registrations by supplied ID while agent tool calls can use a changing runtime ID. Must verify/fix before deployment.
- Server disconnect detection only bounded by invoke timeout or failed emit; harness immediate disconnect behavior must not be presented as native Hermes behavior.
- Resolved in hardening: registration readiness/errors are observable in the controller and visible in Chat; remote consent is per configured server address and expected install identity, default off. Parent reran full Swift tests + Xcode build successfully after these changes.
- Canonical ID resolver added and tested with profile-scoped stand-ins; actual compressing-session behavior is still a rollout gate. Parent reran all 25 Python tests successfully.
- Cancel cooperative EventKit work; no claim cancellation can interrupt a blocking EventKit call.

Do not install/enable the server plugin or deploy the app from this checkpoint until these gates are resolved. Existing live Hermes and canonical Nemo worktree remain untouched. Preserve changes in this isolated branch.
