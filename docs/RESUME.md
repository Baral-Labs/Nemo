# Resuming Nemo on a new computer

Everything an agent or a human needs to continue from where work stopped. The AI agent's session history does not travel with the repo, so decisions, gotchas and status live here and in `docs/ROADMAP.md`.

## Status

- **v1.1.0 (build 33):** adds **Claude (Subscription)** and **OpenAI (Subscription)** providers backed by their official CLIs (`claude` and `codex`), matching the GitHub Copilot CLI pattern so Nemo never handles raw account tokens. Both strip shell API-key env vars (`ANTHROPIC_API_KEY`/`ANTHROPIC_AUTH_TOKEN`, `OPENAI_API_KEY`/`CODEX_API_KEY`), run in isolated `0700` working folders, and expose Nemo's own `AgentTool` registry over the private loopback `CopilotToolBridge` (`HostedToolCall`) so Nemo keeps approval and audit ownership. Settings › AI unifies Copilot, Claude CLI (with live `claude auth status` account display), and Codex CLI under `SubscriptionCLIStatusView`. **Live-verified on this Mac:** `ClaudeCLI.checkAuthStatus`, streaming text + thinking deltas, and a real loopback MCP `HostedToolCall` round-trip all succeeded against Claude Code 2.1.218 (`--disable-slash-commands --setting-sources "" --tools "" --strict-mcp-config` with `ENABLE_TOOL_SEARCH=false`). **Not yet live-verified:** `codex` is not installed on this Mac, so `CodexCLIClient` is unit-tested against the `codex exec --json` / `mcp_servers` contract. Also adds the Nemo 2.0 roadmap to `docs/ROADMAP.md`.
- **v1.0.3 (build 32):** fixes the v1.0.2 ATS configuration: on supported macOS versions, `NSAllowsLocalNetworking` overrides `NSAllowsArbitraryLoads`, so the former has been removed. Native build tests check the generated app plist for this conflict. Connection-refused errors now mention checking the server's listening address and port. The reported `100.66.41.45:8642` address refused connections on this Mac because Hermes listens only on `127.0.0.1:8642`; use the loopback URL on this Mac or configure the gateway's listen interface for a remote client. The prior v1.0.2 non-loopback HTTP proxy test used a standalone helper whose executable did not match the app's `CFBundleExecutable`, so it did not prove the actual app's ATS behavior.
- **v1.0.2 (build 31):** allows remote HTTP AI providers, displaying a warning that HTTP does not encrypt API keys or conversations; macOS App Transport Security permits arbitrary loads so HTTP hosts can actually connect. This is an app-wide ATS relaxation. Test Connection now discovers a model if none is configured, tests a chat response, and reports empty responses as errors. Gatekeeper instructions are prominent at the top of the README; note the README on `main` only updates when PR #24 merges.
- **v1.0.1 (build 30):** Hermes is now API-key-only, with username/password UI, `HermesGatewayAuth`, cookie storage and cookie request support removed after successful live verification. Hermes providers require a key, so missing credentials open setup instead of appearing configured. Model-fetch login redirects explain the separate API server's `/v1` endpoint and `API_SERVER_KEY`, with reverse-proxy routing to port 8642. **Live-verified on this Mac:** the running local gateway at `http://127.0.0.1:8642/v1` rejects missing keys with HTTP 401; its configured `API_SERVER_KEY` returns `hermes-agent` from `/v1/models`. Nemo's actual `AIClientFactory` and `OpenAICompatibleClient` fetched that model and streamed an `ok` reply without login. Keys were read in memory and never printed or written into the repo. **Remote setup still needed:** the reported public URL's `/v1/models` redirects to the dashboard login; route `/v1/*` to the API listener, preserving the path and Authorization header, before using that URL. The dashboard password or upstream model-provider key is not `API_SERVER_KEY`. Old Keychain session items are no longer read or used.
- **v1.0.0 (build 29):** first 1.0 release, hardening Hermes Agent Gateway and Safari profile link routing across the whole stack. Hermes auth now enforces HTTPS for remote credentials (both login and session cookies), isolates login/API requests from `HTTPCookieStorage.shared`, preserves `Set-Cookie` on 302 login responses without following redirects, clears Keychain session cookies even when a provider's URL is cleared, and strips repeated trailing slashes from base URLs. Non-2xx HTML proxy errors (502/503/404) now report `AIError.http` instead of a misleading sign-in error, multi-line pretty-printed non-SSE JSON completions/errors and SSE `reasoning_content` + `message.content` fallbacks parse cleanly, `AISettings` tracks Keychain credential revisions for `@Observable` UI updates, and `fetchMissingModels()` replaces stale remote-agent models without a 12-model cap. Safari link routing now runs AX calls on a dedicated serial queue with async new-window polling (no cooperative-pool `Thread.sleep`), restores accurate `AXIsProcessTrusted()` reporting for `canControlApps`, avoids false-positive window matches on ASCII `" - "` page titles while reusing unprefixed windows for the default profile, no longer auto-launches Safari merely on opening Settings › Link Routing, and retries transient default-only states during launch before accepting single-profile discovery.
- **v0.12.6 (build 28):** makes Hermes Agent Gateway connections and models robust end-to-end. Gateway roots are normalized to `/v1`; configured bearer API keys remain the primary auth, while the gateway's username/password web login is also supported with a host-bound session cookie stored in Keychain. Gateway providers start with no seeded model IDs, fetch `/v1/models`, and replace stale selections with the live server list. Web login redirects and HTML responses now fail as explicit sign-in errors instead of becoming an empty model list/chat, and OpenAI-compatible JSON completions are accepted in addition to SSE. A completed request with no assistant text now shows an actionable error. The hosted provider is plainly named **Nous Research** to distinguish it from **Hermes Agent Gateway**. Quick AI is considered configured only when the selected provider has any required key, and Settings › AI replaces nested fixed-height lists with normal selectable rows so the pane owns wheel/touchpad scrolling.
- **v0.12.5 (build 27):** detects Safari profiles automatically from Safari's own Accessibility-exposed File menu when Settings › Link Routing opens or **Refresh Profiles** is clicked. Default and per-rule profile fields are detected-only selectors; an existing saved name is canonicalized to a detected profile (or replaced with Safari's first detected profile), and there is no manual typing fallback. Safari is launched without stealing focus for discovery. The picker uses the same `SafariProfileMatcher` parsing as routing, including direct `New <Profile> Window` items, `New Window` submenus and the `Personal` single-profile fallback.
- **v0.12.4 (build 26):** fixes Safari profile link routing and macOS 26.3/27.3 permissions end-to-end. On macOS 26.3/27.3, `SecurityPrivacyExtension.appex` maps `Privacy_Accessibility` (`TCCServiceAccessibility`) to **System & App Protection Override** and reserves `Privacy_AccessibilityApps` strictly for assistive screen readers; v0.12.2–v0.12.3 had those inverted. Nemo now unifies the single `Privacy_Accessibility` pane under the OS-appropriate title (`System & App Protection Override` on macOS 26.3/27.3+, `Accessibility` earlier), checks `AXIsProcessTrusted() || CGPreflightPostEventAccess()`, and no longer pre-blocks per-target Safari grants. Safari window/profile selection now runs in-process via `AXUIElement` (supporting both direct `New <Profile> Window` File menu items and `New Window` submenus, plus single-profile fallback) before handing off to Safari-only AppleScript that opens a new tab instead of overwriting an existing tab. Also fixes the SwiftUI `NSApp.delegate as? AppDelegate` bug by wiring `SafariLinkRoutingService.shared.openRoutingSettings`, surfaces `lastError` and a live **Open** test button in Settings › Link Routing, and adds unit tests for `SafariProfileMatcher`.
- **v0.12.3 (build 25):** attempted to fix the System & App Protection Override Settings deep link on macOS 26.3/27.3, superseded by v0.12.4 after verifying the real `SecurityPrivacyExtension.appex` anchors (`Privacy_Accessibility` vs `Privacy_AccessibilityApps`).
- **v0.12.2 (build 24):** adapts Safari profile routing to the newer macOS Device Control split. UI automation uses the post-event/System & App Protection Override grant (`Privacy_AccessibilityApps`) rather than requiring the assistive Accessibility grant, while selected-text/caret reading still uses Accessibility. “Request Safari Access” registers both Safari and System Events under Nemo's Automation permissions.
- **v0.12.1 (build 23):** fixes Safari-link-router setup: default-browser selection opens the single macOS Default Web Browser setting instead of requesting HTTP and HTTPS separately; ⌘, opens Nemo Settings while Nemo is active; and the routing pane can register Safari Automation with a read-only Apple Event.
- **v0.12.0 (build 22):** Phase 7.5 adds a `Hermes Agent Gateway` provider and remote-agent mode for any OpenAI-compatible endpoint. Nemo streams questions, conversation history and supported attachments to `/v1/chat/completions`; Hermes or the configured gateway executes its own tools remotely. Nemo's local tool definitions and agent loop are disabled for those providers. The generic OpenAI-compatible provider exposes this as `Server runs its own agent tools`; ordinary model providers keep Nemo's local tools. The endpoint is meant to be HTTPS, with the gateway API key stored in Keychain; non-loopback plain HTTP is still refused when a key is sent. Unit tests cover provider defaults, backward-compatible config and the Hermes SSE request shape. Live-check with the actual gateway key: Fetch Models, one Quick AI question, multi-turn Chat, a Hermes tool-using question, and a missing-key response.
- **v0.11.0 (build 21):** Phase 7.2 adds Safari profile link routing. After Nemo is made the default browser, Settings › Link Routing maps ordered website rules to named Safari profiles, with a default-profile fallback and a rule tester. Nemo reuses an open profile window when its title identifies the profile; otherwise it drives Safari's File › New Window menu through Accessibility, then loads the URL through Automation. This is intentionally Safari-only; Chrome and Firefox targets are later work. Unit tests cover matching and precedence; live-check making Nemo the default, opening an existing profile, creating a profile window, missing-profile errors, and permission recovery.
- **v0.10.0 (build 20):** native Chat input handles Enter to send, Shift/Option-Enter at the caret for newlines, and IME composition without sending prematurely. Keyboard quitting requires two distinct ⌘Q presses within two seconds; explicit Quit actions and system termination remain unchanged. Settings › Web › Browser Access has an opt-in switch for each supported browser, all off by default, covering bookmarks/history, tabs, AI page reading and Focus site blocking; turning a browser off clears cached results and discards in-flight loads. Currency codes may precede amounts (`KRW 90,000 to usd`); calculator numbers accept Western and Indian grouping. Mail's unfiltered listing bounds its range by the actual mailbox size, including empty mailboxes; body-read failures now surface rather than returning an empty body, and an empty result checks whether Mail has any account turned on and says so (live-verified against empty mailboxes on a machine whose accounts were all disabled; populated-mailbox listing and reading still need a manual check).
- **v0.9.6 (build 19):** a smaller tool surface, so small models pick the right tool more often. Overlapping tools were merged (43 built-ins down to 35): the four Apple Notes tools became `apple_notes_read`/`apple_notes_write`, Nemo's own notes became `nemo_notes_read`/`nemo_notes_write`, the four mail reading and drafting tools became `mail_read`/`mail_draft` (`send_mail` stays separate because only it is destructive), `start_focus`/`end_focus` became `set_focus(on:)`, and `update_memory` folded into `remember`. The three note families are now symmetric (`apple_notes_*`, `nemo_notes_*`, `notion_*`), which removes the name collision behind the v0.9.5 routing bug. Tools are also only offered when their feature is on: memory, web and Nemo Notes drop out when switched off, and the Reminders and Calendar tools drop out once that permission is **denied** (never while it is merely undecided, or asking for it could never raise the system prompt). Mail, Apple Notes and the browser go through Apple Events, whose status is never reported, so they cannot be gated this way. The old tool names are gone with no alias layer, so a scheduled task or an "Always Allow" approval that names a merged tool has to be saved or approved again. The browser, web search and file tools were deliberately *not* merged: their names are ones every model already knows, and merging would trade a smaller count for `query`-vs-`path` ambiguity that hurts small models more.
- **v0.9.5 (build 18):** tool routing fix. The agent no longer confuses an MCP connector with a Mac app that has a similar name — asking about Apple Notes used to make a small local model reach for a Notion connector tool. The system prompt now tells the model that Nemo's own tools cover this Mac's apps while a connector tool belongs only to the outside service it is named after, and every MCP tool description now says which connector provides it and that it is not a substitute for a local app.
- **v0.9.4 (build 17):** security and efficiency fixes from a review of v0.8.0–v0.9.2. Prompt-injection taint now survives a narrowed tool set, so turning web access or Memory off, or switching to the Apple on-device model, no longer lets always-approved write tools run unprompted on text an untrusted page supplied; unknown tool names fail closed as untrusted. The Accessibility check is split from the Device Control (post-event) check, so pure Accessibility reads and the Permissions pane no longer treat the keystroke grant as Accessibility. A corrupt memory file is moved aside instead of being silently replaced by an empty store. Search responses are drained off the main actor in chunks, and page text is normalized in a single pass.
- **v0.8.0 (build 12):** memory by asking ("remember that …", "forget …", "what do you know about me?", handled natively so it works with every model and shows an Undo chip); `update_memory` and `list_memories` tools; Apple Intelligence tool calling (memory, Calendar, Reminders, timers) through FoundationModels `Tool`; opt-in personalization (Settings › AI › Memory › Learn About Me, and Settings › AI › Personalization); and Copilot now runs with an isolated `COPILOT_HOME` that copies only the sign-in, so the user's Copilot MCP servers and plugins (WorkIQ) never start. Before it, v0.7.2 (build 11) had the rest of Phase 6, all of Phase 7 and the first Copilot fixes.
- **Web access manual checks:** with a configured provider, ask Chat and Quick AI a current question and check search calls and clickable source citations; read a public HTTPS article without opening tabs; verify disabled access, invalid keys and quota errors. Private-network pages, sign-ins and JavaScript-only pages are not supported. Search results are cached for five minutes. Package tests and the macOS build must be run on an Apple development machine (the Linux agent environment lacks SQLite3 and Xcode).
- **Done:** Phases 0–4.5 (foundation and rebrand, launcher shell, search scopes, productivity built-ins, bring-your-own-key AI, Chat and command-line polish), Phase 5a (agent core, 17 tools) and Phase 5b (Notes, Mail, browser tabs, Chat context chips; 28 tools in total) Phase 5c (scheduled agent tasks in Settings › Scheduled Tasks), Phase 5d (memory in Settings › AI) Phase 6 (MCP client, OAuth, resources/prompts, connector catalog, App Intents), Phase 7 (Notes, screenshot OCR, dictionary, timers, focus mode, next meeting), and the Phase 7.2 Safari profile router implementation. Memory is now on by default.
- **Next:** confirm the owner's remote HTTPS reverse-proxy routing to the Hermes API server (local key-only model discovery and Chat are live-verified), then use Phase 7.5's result to reassess the Phase 8 Raycast-compatible extension-host go/no-go spike. iOS is Phase 9. See `docs/ROADMAP.md`.
- **Not yet confirmed by the owner:**
  - v0.8.0: with a Copilot model, no WorkIQ or Microsoft sign-in opens (on the Mac that has WorkIQ installed); "remember that …", "forget …" and "what do you know about me?" work with a cloud model and with Apple Intelligence, and Undo on the chip works; Apple Intelligence can list calendar events and create a reminder (with approval); Learn About Me asks for Contacts, Calendar and Location access and saves only ticked facts; the Mac settings toggle changes answers (for example units).
  - v0.7.2 Copilot: with a Copilot model, check that no WorkIQ or Microsoft sign-in opens, that a Notion question calls the Notion connector (with Nemo's approval sheet for writes) and answers, and that the new composer's model menu switches models.
  - v0.7.x as a whole: unit-tested and compile-checked only. Check by hand: OAuth sign-in to a real remote MCP server (Notion or Linear); the connector catalog entries (WorkIQ, GitHub, Slack); Ask Nemo and the other App Intents in Shortcuts and Siri; Notes (`nn`); screenshot OCR (`ss`); `define`; `timer 1m` with the menu bar countdown and notification; Focus mode (blocked apps and sites, Automation prompts); and the next-meeting menu bar item. Also: ⌘, from the Chat or note window opens Settings; editing an open note while the agent appends to it keeps both.
  - 5d memory: unit-tested and compile-checked only. Turn it on, add a fact, ask Chat something that uses it, and check that "remember …" prompts for approval.
  - 5c scheduled tasks: unit-tested and compile-checked only. Create a task, use Run Now, and check the notification and run history in the app.
  - The 0.2.1 launcher highlight and Settings sidebar fixes.
  - 6.1 MCP connectors: unit-tested and compile-checked only, never run against a real MCP server. Add a stdio server (for example `npx -y @modelcontextprotocol/server-filesystem ~/Documents`) in Settings › Connectors, check that it reaches "Connected · N tools", and use one of its tools from Chat.
  - The Chat "Add context" menu has only been launch-checked, never used interactively.
  - Mail: empty mailbox listing was live-checked; searching and reading populated mailboxes and drafting still need a manual check.
  - Chromium and Arc page reading was never live-tested.
  - v0.11.0 Safari routing: use at least two Safari profiles and live-check exact rule selection, subdomains, first-match precedence, reuse of an existing profile window, creation of a new profile window, routing from another app, routing with Nemo disabled, and errors for a misspelled profile. On newer macOS, check recovery after granting System & App Protection Override and Automation; on older macOS, grant Accessibility and Automation. Also check the File menu profile submenu in the current UI language.
  - v0.12.0 Hermes: add the gateway endpoint and API key, fetch `hermes-agent`, ask one Quick AI question, continue it in Chat, ask it to use a harmless Hermes tool, and verify local Nemo tools are neither offered nor executed. Confirm the selected gateway and remote-execution disclosure are understandable.

## Set up the new machine

1. Install Xcode 16+ (Swift 6), then `brew install xcodegen`. Optional: `brew install gh` and run `gh auth login`.
2. Clone the public repo: `gh repo clone Baral-Labs/Nemo`. Sign in with `gh auth login` if you plan to push changes or open pull requests.
3. Create `Configs/Local.xcconfig` (git-ignored; never commit it):
   ```
   DEVELOPMENT_TEAM = <your 10-character Team ID>
   CODE_SIGN_IDENTITY = Apple Development
   ```
   - The Team ID is in Xcode › Settings › Accounts. Signing in to Xcode creates the Apple Development certificate in the Keychain.
   - Without this file, builds fall back to ad-hoc signing (`CODE_SIGN_IDENTITY = -` in `Configs/Base.xcconfig`). That works, but macOS then forgets privacy grants after each rebuild.
   - A different certificate means a different code signature, so macOS asks for the permissions again.
4. Verify: `make test`, then `make build`, then `make run`. `make release` makes the optimized universal build at `.build/DerivedData/Build/Products/Release/Nemo.app`.
   - `make test` includes package tests and a native harness (Return, keypad Enter, modifier newlines, IME, repeat/disabled handling and browser opt-in) plus compilation-only Mail script checks. It builds the app but never launches Nemo or executes Mail scripts. Browser checks use process-local volatile preferences and never enable live browser reads. Use `make test-core` for packages only.
5. Generated or local-only files, all git-ignored: `Nemo.xcodeproj/` (from `project.yml` via XcodeGen), `Apps/macOS/Nemo/Info.plist`, `Configs/Local.xcconfig`, `.build/`.
6. Node is not needed yet. It arrives with the extension host in Phase 8.

## What does not travel with the repo

| What | Where it lives | On the new Mac |
|---|---|---|
| AI API keys and web-result keys | Keychain, service `com.baral-labs.nemo` | Enter them again in **Settings › AI** and **Settings › Web**. They never leave the Keychain, so copy them from your password manager. |
| GitHub Copilot models | The Copilot CLI's own sign-in | Install the Copilot CLI, then use **Sign In with GitHub…** in **Settings › AI**. |
| Old SuperCmd Electron code | `legacy/`, git-ignored via `.git/info/exclude` | Not needed to build. It was removed from the repo in `fcf4950`. To read it, run `git show fcf4950^:legacy/LEGACY.md` or `git checkout fcf4950^ -- legacy`. Don't commit it back. |
| Chats, AI config, agent approvals, audit log | `~/Library/Application Support/Nemo/AI/` | Optional. Copy the folder with the app quit to keep chats and settings. |
| Launch history, aliases, clipboard history, script commands | `~/Library/Application Support/Nemo/` | Optional. Copy it with the app quit. |
| Settings (hotkeys, scopes, favorites) | UserDefaults domain `com.baral-labs.nemo` | Optional. `defaults export com.baral-labs.nemo out.plist` on the old Mac, then `defaults import com.baral-labs.nemo out.plist` on the new one with the app quit. |
| Privacy permissions | macOS TCC | Grant them again (below). |

Cross-device sync (CloudKit) is Phase 10. Until then, moving data is manual.

## Permissions to grant again

macOS asks the first time a feature needs each one. **Settings › Permissions** shows live status.

- Accessibility: pasting into the front app, selected text, text cursor position.
- Full Disk Access: browser bookmarks and history.
- Contacts, Calendars, Reminders: the matching scopes and agent tools.
- Automation (per app): browsers (open tabs), Finder, Notes and Mail (agent tools).
- Screen Recording: Copy Text from Screen and the "Screen text" context.
- Safari: Settings › Developer › **Allow JavaScript from Apple Events**. Chromium browsers: View › Developer › **Allow JavaScript from Apple Events**. Needed for the agent to read page text.

## Releasing

1. Bump `MARKETING_VERSION` (patch for bug fixes, minor for features) and `CURRENT_PROJECT_VERSION` in `Configs/Base.xcconfig` with every bug fix or feature.
2. Run `make test` and `make release`.
3. Check the app: `codesign --verify --deep --strict` and the version in `Info.plist`.
4. Zip it: `ditto -c -k --keepParent Nemo.app Nemo-<version>-macOS.zip`.
5. Tag and publish with `gh release create v<version> Nemo-<version>-macOS.zip --title "Nemo v<version>" --notes-file <notes>`. Attach the app zip; GitHub also provides source archives automatically.
6. Without a signing override, release builds are **ad hoc-signed**, and they are **not notarized**. Gatekeeper may require explicit approval in System Settings › Privacy & Security, and privacy permissions may need to be granted again after rebuilding. Notarization and Sparkle updates are Phase 11.
7. Install locally: quit Nemo, replace `/Applications/Nemo.app`, relaunch.

## Gotchas learned the hard way

**Agent core** (`Packages/NemoCore/Sources/NemoAgent/`)
- Tool risk tiers: read never asks; write asks once, with "always allow", and asks again after the agent read untrusted content; destructive always asks.
- `JSONValue` lives in `NemoAI`, so app-side tool files (`Apps/macOS/Nemo/AI/Agent/`) need `import NemoAI`.
- Testable logic goes in `Packages/NemoCore` (it must also build for iOS 17). AppKit and `Process` glue goes in the app target.

**GitHub Copilot (ACP)** (`Packages/NemoCore/Sources/NemoAI/Providers/CopilotACPClient.swift`, `CopilotToolBridge.swift`)
- Copilot runs its own agent loop, so Nemo exposes its tools as a private MCP server on 127.0.0.1 (random port, a random bearer token per prompt, `Origin` refused) and passes it in `session/new`. Each call becomes `.hostedToolCall`, and `AgentLoop` runs it with the normal approvals and audit. Copilot waits at least 150 s for a tool, so approval sheets don't time out.
- Launch flags matter: `--available-tools` with no value enables every built-in tool. Nemo passes `--available-tools=nemo --allow-tool=nemo`, so only the bridge is visible and Copilot sends no permission requests of its own.
- Copilot starts every configured MCP server (user, workspace and plugin) on each `session/new`, even if its tools are disallowed. Nemo reads `copilot mcp list --json` at launch and passes `--disable-mcp-server` for each one, plus `--disable-builtin-mcps`.
- The CLI writes "Info: Disabled tools: …" into the reply stream; `CopilotACPClient.event(for:)` drops it.
- Each prompt is a new session, so the flattened transcript carries earlier tool calls and results.

**Menu bar, focus and timers**
- The status item is `StatusItemCoordinator` (AppKit), not a SwiftUI `MenuBarExtra`. Priority: timer, focus, meeting, default icon.
- Focus polls browsers over Apple Events and closes only the front window's active tab. Don't widen that.
- `ScheduledTasksService`'s notification handler must ignore identifiers starting `nemo.timer.` and `nemo.focus.`.

**MCP OAuth and links**
- Keychain accounts: `mcp-oauth.<uuid>` (tokens) and `mcp-oauth-client.<uuid>` (client secret). The loopback receiver is in the app (`LoopbackOAuthReceiver.swift`).
- `nemo://chat?prompt=` prefills Chat and never sends. There is no public API to call other apps' App Intents; Shortcuts is the only bridge.

**Mail**
- Searching message bodies (`whose content contains`) hangs Mail.app. The tools search subject and sender only. Don't add body search.
- Empty mailbox listing was live-checked; populated-mailbox searches, reads and drafts still need a manual check. Never send real mail in tests; sending is the destructive tier.

**Notes**
- A full-body search takes about 2.4–3.1 s, so the tool allows about 30 s.
- Use `set c to container of n`. `name of container of n` fails with error `-1700`.
- Notes returns some matches twice, so the script dedupes by id. It skips "Recently Deleted" when no folder is given.

**Browsers**
- Safari window ids are not 1-based.
- Firefox has no tab or page-text scripting.
- Safari's AppleScript dictionary has no profile API. Link routing uses the Safari window title to find an open profile window and File › New Window's profile submenu to create one, so exact profile names, UI language and macOS Safari changes matter. Do not silently fall back to another profile.

**Building**
- `make build` is quiet. Check the exit code, and look for `error:` in the log if it fails.
- The macOS app target uses Swift 6 strict concurrency. UI types are `@MainActor`.
- Only one copy of Nemo runs at a time. Launching another replaces the running copy.

**Tooling for agents** (if you drive this with an AI agent)
- Shell edits: heredocs and Python are safer than long one-liners when the shell is fish.
- The UI can't be driven from a script, because System Events needs Accessibility permission. Test UI by hand.

## Conventions

- Native first (SwiftUI + AppKit, Spotlight, EventKit, Contacts, Keychain). No voice features. No telemetry. Secrets only in the Keychain.
- Don't use "Raycast" in branding. "Raycast-compatible" is fine.
- Log with OSLog, subsystem `AppIdentity.bundleIdentifier`.
- Edit `project.yml`, not the generated `.xcodeproj`.
- Commit messages are imperative and focused.
