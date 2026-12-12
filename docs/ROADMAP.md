# Nemo — Roadmap

> **Current status:** v1.1.0 (build 33) is current. Adds Claude (Subscription) and OpenAI (Subscription) providers through their official CLIs (`claude` and `codex`) with Nemo's loopback MCP tool bridge, plus the Nemo 2.0 roadmap. Includes the native launcher, search scopes, productivity built-ins, bring-your-own-key AI, Chat, agent tools, memory, scheduled tasks, MCP connectors, Safari profile link routing, and App Intents. iOS is Phase 9. To pick the project up on a new computer, see [RESUME.md](RESUME.md).

## Decisions (confirmed / recommended)
- Company: **Baral Labs**. Product: **Nemo**.
- Extensions: **Raycast-compatible via isolated Node host** (confirmed).
- App: **native Swift** (AppKit + SwiftUI).
- Voice (dictation/TTS/audio/mic): **out of scope**.
- Distribution: Developer ID + notarization + Sparkle (not Mac App Store: Accessibility, event taps, Automation).
- Targets: macOS 14+ (Observation, CKSyncEngine, SMAppService); iOS 17+ later.
- Sync: CloudKit private DB via CKSyncEngine; secrets in Keychain (optional iCloud Keychain sync for AI keys).
- License: GPL-3.0 (open source). Third-party notices are in `THIRD_PARTY_NOTICES.md`.
- Privacy: local-first, no telemetry by default, AI requests go device → provider directly.
- Direction: Nemo grows into an **agentic AI assistant for the Mac** (launcher + Dia-style context awareness + tools). The agent framework and extension host come first; the iOS app follows the built-ins (Phase 9).
- Agent safety: every tool declares a risk tier (read / write / destructive); writes need approval unless the user granted it for that tool or scheduled task; destructive actions always ask. Content from mail, web pages and MCP servers is treated as untrusted (prompt-injection guard: no unconfirmed side effects triggered by it). All tool calls go to a local audit log.

## Target architecture
```
Nemo.app (Swift)
 ├─ Launcher: NSPanel (non-activating) + SwiftUI views, global hotkeys
 ├─ NemoCore (Swift package, shared with iOS): models, ranking, frecency, sync
 ├─ Providers: Apps, Files, Contacts, Calendar/Reminders, Web, Clipboard, Snippets,
 │             Quicklinks, Calculator, System, Windows, Menu items, Shortcuts.app, Scripts
 ├─ NemoAI (Swift package): provider adapters, streaming, Keychain keys
 ├─ NemoAgent (Swift package): tool registry + risk tiers, agent loop, approvals,
 │             scheduler, memory, audit log; native tools, MCP client, App Intents bridge
 ├─ ExtensionBridge ── JSON-RPC over stdio ── nemo-ext-host (bundled, signed Node)
 │                                             └─ worker_thread per command (heap limits)
 │                                                @raycast/api shim + custom react-reconciler
 │                                                → serialized UI tree → rendered in SwiftUI
 └─ Storage: SQLite (GRDB) w/ UUIDs + timestamps + tombstones (sync-ready); Keychain secrets
```

## Phases

### Phase 0 — Foundation & rebrand ✅
Status: done. The native skeleton builds and runs (menu bar app, Settings, `nemo://` deep links); CI is in `.github/workflows/ci.yml`.

1. Layout: `Apps/macOS/Nemo` (app), `Packages/NemoCore`, `Packages/NemoAI`, `ExtensionHost/` (TypeScript), `Tools/`.
2. Branding: name, bundle ID, `nemo://` scheme, icon.
3. License: ✅ GPL-3.0; don't use Raycast trademarks in branding ("Raycast-compatible" wording only).
4. CI: GitHub Actions macOS runner — build, test, sign, notarize.

### Phase 1 — Native launcher shell (MVP) ✅
1. Accessory app (menu bar), floating NSPanel, global hotkey, launch at login.
2. SwiftUI search field, result list, keyboard nav, ⌘K action panel, pop-to-root timeout.
3. Apps provider: NSMetadataQuery (app bundles) + LaunchServices, icons via NSWorkspace, live updates.
4. System Settings panes + system commands (sleep, lock, restart, empty trash, appearance).
5. Port `root-search-ranking.ts` to Swift; convert its JS tests into Swift Testing golden fixtures; frecency store.
6. ✅ Settings window, redesigned like System Settings: searchable sidebar with colored icons; panes for General, Appearance, Scopes & Hotkeys, Files & Terminal, Browser & Web, Clipboard, Scripts & Shortcuts, Aliases, Permissions (live status, request and open the right privacy pane) and About (version, acknowledgements); resizable, remembers its frame; deep links `nemo://settings/<pane>`. Later phases add their own panes (AI, Integrations, Extensions, Sync).
Exit: replaces Spotlight for launching apps.

### Phase 2 — Search scopes & native providers ✅
1. ✅ `SearchScope` model (keyword prefix, per-scope hotkey, deep link `?scope=`, scoped mode with chip; providers register per scope): id, providers, filters, own hotkey, keyword prefix, own result UI.
   Built-in scopes (default keywords): Files `ff`, Contacts `cc`, Web `w`, Clipboard, Calendar, Snippets — each bindable to a hotkey.
   - ✅ Tab to enter a scope: typing a scope keyword (`ff`, `bb`, `cc`, …) or highlighting a "Search X" row
     and pressing Tab enters the scope immediately. Space does not enter a scope or launch its shortcut; Tab enters
     the scope and Enter activates the selected result. Same for Tab on a `!bang` picker row.
2. ✅ Files: NSMetadataQuery name search (ranked, noise-filtered), Recent Files, Quick Look, actions (open with, reveal, copy path, open terminal here).
   - ✅ Content search (Settings toggle, on by default): a separate "Contents" section below name matches (or a toggle), using
     `kMDItemTextContent`; capped, debounced, ranked by relevance and recency.
   - ✅ Noise filtering: exclude SDK/toolchain trees (`/Library/Developer`, `/Applications/Xcode.app`,
     `/usr/share/man`, CommandLineTools SDKs) and man pages by default; user-editable exclusion list in settings.
3. ✅ Contacts: CNContactStore (cached in memory, reloaded on change), ranked by name/nickname/org/email/phone digits, photo or initials avatars; Raycast-style detail pane with the full card (phones, emails, addresses, websites, profiles, birthday; click to open, hover to copy); email/call/message/FaceTime/copy actions with shortcuts.
4. Web: ✅ engines; ✅ `!bangs` (31 built in, anywhere in the query, also at the root; unknown bangs go through DuckDuckGo; frecency-ranked picker); ✅ live suggestions (Google/YouTube/DuckDuckGo/Bing/Wikipedia/npm, per bang, debounced, cached, ephemeral session, Settings toggle); ✅ Browser scope `bb`: bookmarks + recent history from Safari, Chrome, Arc, Brave, Edge, Vivaldi, Helium, Chromium and Firefox (all profiles, merged by URL, opens in the source browser, bookmarks also in root search; needs Full Disk Access); ✅ open tabs from running Safari and Chromium-family browsers over Apple Events (Switch to Tab ↵, Close Tab ⌃X; needs Automation permission per browser; Firefox has no tab scripting); ✅ favicons from the browsers' local caches (Chromium, Firefox; Safari's cache format is undocumented, so Safari-only sites keep the browser icon); quicklinks with `{query}` (Phase 12).
   - ✅ In-launcher web results (Settings › Scopes › Web Results; detail pane shows title, URL and snippet): fetch and render results natively instead of only opening the browser —
     pluggable `WebResultsProvider` via user API keys in Keychain (Brave Search, Kagi, SearXNG/self-hosted, Google
     Programmable Search), with title/snippet/favicon rows, a detail preview, and "Open in browser" / "Copy link"
     actions. Debounced, cancellable, cached per query; off by default, and no scraping.
    - ✅ Agent web access: opt-in `search_web` reuses the selected Web Results API in Chat and Quick AI;
     `read_web_page` retrieves bounded public HTTPS text without opening tabs. Both return source URLs,
     mark content untrusted and guide the model to cite evidence. Search errors distinguish authorization,
     quota, connectivity and malformed responses. See Settings › Browser & Web › Web Results.
5. ✅ Calendar `cal` & Reminders `rr` (EventKit): day-grouped agenda, join meeting links, natural-language reminder creation (`rr call mom tomorrow 5pm !! #list`), mark complete; ✅ Calculator: pure-Swift engine behind `CalculatorEngine` (math, units, currency via ECB rates, time zones).
6. ✅ Fallback commands ("Search web for…", "Search Files for…", open URL); "Ask AI…" lands with Phase 4.

### Phase 3 — Productivity built-ins
1. ✅ Clipboard history `vv` scope (SQLite, respect concealed/transient pasteboard types, app exclusions, paste to front app).
2. ✅ Finder/dev integration: Open Terminal Here (Terminal, iTerm2, Ghostty, Warp, Kitty), Open in VS Code/Cursor, new file here; front-app aware Copy Current Link or Path / Copy as Markdown Link (browser tab, Finder, document apps).
3. ✅ Script commands (Raycast format, port runner), run Shortcuts.app shortcuts.
4. ✅ Extras: dev text transforms `tt` (JSON, base64, URL, case), kill process / port lookup `ps`, color picker, copy text from screen (OCR).
5. ✅ Emoji picker `ee` as a grid like Raycast: large square tiles grouped by category (Frequently Used, Smileys & People, …), arrow keys move across tiles, the selected name in the footer, ↵ pastes. Its own global hotkey, e.g. ⌃⌘Space to replace the system Emoji & Symbols viewer.
6. ✅ Appearance follows the system (light or dark) like Raycast, staying translucent glass with a neutral tint; Settings choice: System / Light / Dark. Replaces the always-dark purple theme. On macOS 26+ the backdrop is native Liquid Glass (`NSGlassEffectView`); older systems use a masked `NSVisualEffectView` blur.
- Dropped — Window management: not useful from a text launcher.
- Moved to Phase 12 — Quicklinks, Snippets, Menu-item search.

### Phase 3.5 — Quick additions ✅
Small items to finish before AI.
1. ✅ Movable launcher: drag it by the search bar or footer; the position is remembered per display and restored on show. Settings › General › Window has "Remember window position" and "Reset to Center".
2. ✅ Run shell commands without opening a terminal: a `>` prefix (or the `sh` scope) runs the command in the user's login shell (`$SHELL -l -c`, from the home folder), streams stdout/stderr into a detail pane, and shows the exit code and duration. ⇧⌘C copies the output, ⌃C (or the timeout) stops the whole process group, including pipelines and `&` jobs, and ⌘T reruns it in the chosen terminal. Recent commands are kept for reuse. Settings › Shell Commands sets the timeout and history size.
3. ✅ Better app icon: a generated macOS-grid icon (violet glass tile, white magnifier, warm "spot" sparkle) from `scripts/make-icon.swift`. Later: Icon Composer light/dark/tinted variants and a custom menu bar glyph.
4. ✅ Clipboard quick paste: ⌘1–⌘9 in `vv` paste one of the first nine entries; the clipboard hotkey is also in Settings › Clipboard.
5. ✅ Hotkeys and favorites for any result: ⇧⌘F pins an item to the Favorites section of the empty launcher; "Assign Hotkey…" (⌘K) gives any app, command, script or Shortcut a global hotkey. Settings › Favorites & Hotkeys reorders, adds and removes both.
6. ✅ Quick toggles: Wi-Fi, Bluetooth (via `blueutil`, falling back to the private IOBluetooth power call), show hidden files in Finder, and Do Not Disturb (runs a user Shortcut; the name is set in Settings › General › Quick Toggles), plus dark mode. Later: connect to a paired Bluetooth device.

### Phase 4 — AI foundation (bring your own keys)
1. ✅ `NemoAI` provider adapters with streaming and tool-calling: OpenAI, Anthropic, Gemini, GitHub Copilot, OpenRouter, any OpenAI-compatible endpoint (Hermes/Nous models, Groq, Together…), Ollama/LM Studio, Apple Foundation Models (on-device, macOS 26+).
2. ✅ GitHub Copilot: sign in through the official Copilot CLI (Agent Client Protocol, `copilot --acp`) to use the models in the user's Copilot subscription; GitHub Models with a token through the OpenAI-compatible adapter.
3. ✅ Keys in Keychain only; per-provider model list; a default model plus a fast model. Later (with iOS): optional iCloud Keychain sync.
4. ✅ Quick AI: type a question and press Tab (or use the "Ask AI" fallback / its own hotkey) to get a streamed markdown answer right in the launcher with the default model — no browser. Follow-ups inline, copy/paste the answer, ⌘↵ continues in the chat window. Later: optional web-grounded answers through the Web Results providers.
5. ✅ AI chat window: history (SQLite, searchable), model picker per chat, markdown/code rendering, attach files, selection, clipboard or the current browser tab.
6. ✅ AI commands: prompt templates over `{selection}`, `{clipboard}`, `{query}`, `{browser-tab}` (summarize, rewrite, fix grammar, translate, explain code, define word); user-editable, assignable hotkeys.
7. ✅ AI at the cursor: a hotkey opens a small prompt next to the text cursor in any app; the answer streams in and is inserted (or replaces the selection) on ↵.
8. ✅ Privacy routing: per command "on-device only" (Apple Foundation Models / local Ollama) for sensitive content.
9. ✅ Liquid AI models (LFM family): run locally through the Ollama/LM Studio provider, and Liquid's hosted models through the OpenAI-compatible adapter. They work as the "fast model" and for on-device-only routing. Later: MLX or Liquid's LEAP SDK if it has a usable Swift/Apple API.

### Phase 4.5 — Command-line and Chat workflow polish ✅
1. ✅ Switch the default AI model from the launcher: type `/model` (optionally with a filter) in Ask AI, press ⌘M or click the footer model, or run the root command **Switch AI Model**. Providers with no models yet (Copilot, Ollama, LM Studio) are filled from their live lists the first time the picker opens.
2. ✅ Open Chat in one step: ⌘J in the launcher (results with their own ⌘J action, such as Join, keep it), **Open AI Chat** in the menu bar menu, and a configurable global hotkey in Settings › AI that toggles the Chat window.
3. ✅ While Chat or Settings is open, the app becomes a regular app, so the menu bar and Dock show it instead of the previous foreground app; closing them returns it to a menu bar-only app.
4. ✅ Space never enters a scope or launches a shortcut; Tab enters a scope and carries the rest of the query (`cc john` + Tab searches Contacts for "john"), and Enter activates the selected result.
5. ✅ The Ask AI footer shows the current model.
6. ✅ Fixed model switching in Ask AI: choosing an action in the ⌘K panel ran the first action instead of the selected one. The action panel now also scrolls when there are many actions.
7. ✅ Established **Nemo** by **Baral Labs** ([baral-labs.com](https://baral-labs.com)): bundle ID `com.baral-labs.nemo` and `nemo://` links, with legacy links still supported. On first launch Nemo migrates the previous installation's data, settings and Keychain keys, and closes it before migration.
8. ✅ Keyboard-only contact cards: Tab or → (with the caret at the end of the query) moves into the card, ↑↓ pick a phone number, email, address or link, ↵ copies it and ⌘↵ calls, emails or opens it; ←, ⇧Tab or Esc return to the list. Other scopes can opt in by listing their detail fields.
9. ✅ Simpler aliases: Settings › Aliases lists only aliased items (instead of every app and bookmark), with **Add Alias…**, a remove button and a warning for duplicate aliases; launcher actions (⌘K) include **Set Alias…**.

### Phase 5 — Agent: act on the Mac
1. `NemoAgent`: tool registry (typed JSON-schema tools, risk tier, required permission), multi-step agent loop on top of Phase 4 providers, cancel/stop, step-by-step transcript in Quick AI and chat.
2. Approvals UI: inline approve / deny / "always allow for this tool"; per-tool settings; local audit log with undo where possible (e.g. delete a reminder it created).
3. Native tools (first set):
   - System: read/change appearance, volume, brightness, Wi-Fi, Bluetooth, Focus/DND, default apps; open any Settings pane; safe `defaults` keys.
   - Reminders & Calendar (EventKit): list, create, update, complete; find free time.
   - Notes and Mail (Apple Events): search/read notes, create/append; search/read mail, draft replies; sending always asks.
   - Contacts, Files (Spotlight search, read text, move/rename/trash with approval), Clipboard, running apps, browser tabs.
   - Shortcuts.app: list and run shortcuts with input — a bridge to everything Shortcuts can do.
   - Shell: commands with approval, shown before running (reuses the Phase 3.5 runner).
4. Context awareness (Dia-style): optionally include the front app, selected text, current browser tab text (Safari/Chromium via Apple Events) or a screen OCR snapshot; always visible as removable chips, never sent silently.
5. Scheduled agent tasks ("cron"): "every weekday at 8am summarize my calendar and unread mail", natural-language or cron syntax; in-app scheduler (plus a launch agent so tasks run at login), run history, results as notifications or a note; each task stores its own pre-approved tools.
6. Memory: small local, user-visible and editable facts/preferences the agent may use; on by default (see 5d).

Progress:
- ✅ **5a — agent core and first tools.**
  - `NemoAgent` package: the tool registry with risk tiers (read, write, destructive), a multi-step loop (up to 12 steps), an approval policy and a JSONL audit log.
  - Tool calls work with OpenAI-compatible, Anthropic and Gemini models, including Gemini thought signatures.
  - Agent tools are on by default in Chat and Quick AI when the model supports them; one switch in Settings › AI turns them off.
  - Approvals:
    - Read tools run without asking.
    - Write tools ask once, with an "always allow" option.
    - Destructive tools ask every time.
    - Write tools also ask every time after the agent has read untrusted content such as files or the clipboard.
    - Settings lists the always-allowed tools so you can revoke them.
  - Tools:
    - Reminders and Calendar: list, create, complete.
    - Files: Spotlight search, read text.
    - Clipboard: read, write.
    - Running apps: list, open, quit.
    - System: appearance, volume.
    - Shortcuts: list, run.
    - Shell: commands, with approval.
  - Every tool call shows up step by step in the conversation, with its arguments and result.
- ✅ **5b — Notes, Mail, browser tabs and context chips.**
  - Notes: search (full text), read, create, append.
  - Mail: search by subject or sender, read, create a draft, draft a reply. Sending always asks (destructive tier). Body search isn't offered because it hangs Mail.
  - Browser: list open tabs, read a page's text (Safari and Chromium browsers; needs "Allow JavaScript from Apple Events").
  - Chat: an "Add context" menu with the front app, selected text, the current browser page and screen text. They show as removable chips, are gathered on demand and sent only with that message. Failures are shown, never sent silently.
  - 28 agent tools in total.
- ✅ **5c — Scheduled tasks.**
  - Settings › Scheduled Tasks: name, prompt, schedule, model, allowed actions, optional "save result as a Note", run history and Run Now.
  - Schedules are plain English ("every weekday at 8am", "monthly on the 1st at 9am") or five-field cron, with a live next-run preview.
  - The scheduler lives in the menu-bar app: it checks every 30 seconds and after wake. A run missed while Nemo was closed or asleep still happens if it's under 24 hours old; older ones are logged as skipped. A task never overlaps itself.
  - Runs are unattended, so there is no approval prompt. Reading is always allowed. Destructive tools (shell, send mail, quit app) never run. Write tools run only if ticked for that task, and are blocked once the run has read untrusted content (mail, notes, files, web pages). Blocked calls are listed in the run.
  - A notification is posted when each run finishes; clicking it opens the task history.
  - Core logic (`Schedule`, `ScheduledTaskStore`, `TaskScheduler`, `TaskRunner`, `UnattendedApproval`) is in `NemoAgent` and unit-tested.
- ✅ **5d — Memory.** On by default since v0.7.0 (a saved config is migrated once, then the user's choice sticks; a user who already had saved memories and Memory off keeps it off; Settings › AI › Memory). Short facts (300 characters, 100 at most) live in `AI/memory.json`; the user can add, edit and delete them. When on, they are added to the system prompt of Chat, Quick AI and scheduled tasks (not inline Cursor AI). The `remember` and `forget` tools exist only while Memory is on and are write-tier, so they ask first, are denied in unattended runs unless allowed for the task, and are blocked after untrusted content is read.
   - ✅ v0.8.0: memory by asking. "Remember that …", "forget …" and "what do you know about me?" are parsed natively (`MemoryCommand`), so they work with every model, are logged in the audit log and show a chip with Undo; the user's own command needs no approval. New `update_memory` and `list_memories` tools; forget and update match fuzzily. Apple Intelligence gets tools through FoundationModels `Tool` (`AppleToolBridge`), limited to memory, Calendar, Reminders and timers. Opt-in personalization: Learn About Me (account, contact card, calendar patterns, city, apps, git/gh identity; every fact previewed and editable, sensitive ones unticked, saved with source `.mac`) and a toggle that adds region, units, clock, currency and Mac model to each request without saving them.

### Phase 6 — Integrations: MCP, connectors, Apple Intelligence
1. ✅ **6.1 — MCP client.** Settings › Connectors adds stdio (command, arguments, working directory, environment) and streamable-HTTP (URL, headers) servers. `NemoMCP` holds the protocol, line framing, client (handshake, paginated `tools/list`, `tools/call`, 60-second timeout, `notifications/tools/list_changed`), server store and the descriptor → `AgentTool` bridge; the stdio transport lives in the app because `Process` is macOS-only. Each server's tools are namespaced (`server_tool`), always marked as untrusted output, and are write-tier unless the user ticks "treat as read-only" — a server's own `readOnlyHint` is never trusted. Secrets (tokens, API keys) live in Keychain and are injected as environment variables or headers; child processes get a minimal environment so Nemo's own keys never leak. Individual tools can be switched off per server.
   - ✅ Also done in v0.7.0: OAuth for remote servers (401 discovery, RFC 9728/8414 metadata, dynamic client registration or a user-supplied client id, PKCE S256, RFC 8707 resource, refresh with rotation; tokens only in Keychain and only sent to the server address they were issued for, signed out when the address changes; the loopback receiver ignores callbacks with the wrong `state`; https only except localhost), and MCP resources and prompts as four tools per server (`<server>_list_resources`, `_read_resource`, `_list_prompts`, `_get_prompt`; write-tier unless the server is marked read-only; output untrusted). Not supported: Client ID Metadata Documents, legacy SSE servers.
2. ✅ **6.2 — Curated connectors.** Settings › Connectors › Add from Catalog: Granola, Microsoft 365 via WorkIQ (runs locally through `npx -y @microsoft/workiq@latest mcp`; needs tenant admin consent), Notion, Linear, GitHub (personal access token header, not OAuth) and Slack (needs the user's own Slack app; fixed loopback port 53682, unconfirmed that Slack accepts it). "Import JSON" reads `mcpServers` configs; imported local commands are added switched off so nothing runs until the user reviews and enables it. Things was dropped.
3. ✅ **6.3 — App Intents (Nemo's actions out).** Ask Nemo, Run Nemo AI Command, Search Nemo and Open Nemo Chat (`nemo://chat?prompt=`, which prefills and never auto-sends) are available to Shortcuts, Siri and Spotlight; AI commands are indexed for Spotlight on macOS 15+. No public API exists on macOS 14–26 for calling other apps' App Intents, so Shortcuts is the only bridge (`list_shortcuts` and `run_shortcut`; their output is untrusted). Writing Tools is dropped.

### Phase 7 — More built-ins ✅
Status: done in v0.7.0 (source only); unit-tested and compile-checked, not live-verified.
1. ✅ Notes (`nn`): SQLite/FTS5 store, floating note window, Settings pane; agent tools `nemo_notes_read` (read tier) and `nemo_notes_write` (write tier). Their output is untrusted (a note can hold pasted web text). Synced in Phase 10. Saving an open note keeps text appended to it meanwhile (by the agent or another window). A database that can't be opened is moved aside only when SQLite reports corruption, and never deleted.
2. ✅ Screenshots by their text (`ss`): opt-in Vision OCR index of the screenshots folder (folder watcher plus 5-minute rescan); Copy Text, Copy Image, Reveal, ⌘Y quick look.
3. ✅ Focus mode: blocked apps are terminated (never force-quit), blocked sites are checked over Apple Events in the frontmost browser only (~2 s, paused after 30 s without input, and straight away when a browser comes to the front) and only the front window's active tab is closed, if its URL is unchanged; menu bar countdown. Agent tool `set_focus`.
4. ✅ Next meeting in the menu bar: countdown (refreshed on the minute, no 1 Hz ticker), Join and Open in Calendar, from EventKit. Join links are limited to http(s) and Zoom app links.
5. ✅ Dictionary (`def`, `define`): offline, via `DCSCopyTextDefinition`.
6. ✅ Timers and stopwatch (`timer 25m tea`, `stopwatch`): natural-language parsing, persistence, notifications. Absolute times (`at 15:30`) are not supported. The menu bar is now an AppKit status item (`StatusItemCoordinator`) with priority timer, focus, meeting, default.

### Phase 7.2 — Safari profile link routing
Status: v0.12.5 (build 27), implemented, unit-tested and compile-checked.
1. Nemo registers as an `http` and `https` handler and can be selected as the Mac's default web browser.
2. Settings › Link Routing detects Safari profiles from Safari's Accessibility-exposed File menu and uses detected-only profile selectors for the default and each ordered website/profile rule. A plain domain matches that domain and its subdomains; `*.example.com` matches subdomains only. The first enabled match wins.
3. Nemo opens an existing matching Safari profile window when possible, otherwise uses System & App Protection Override on newer macOS (Accessibility on older versions) to choose Safari's direct **New [Profile] Window** item or **File › New Window › [Profile]** submenu, then uses Safari Automation to load the URL.
4. With routing disabled, Nemo forwards links directly to Safari's existing behavior. Safari profile names are canonicalized from the detected list; missing profiles and denied permissions are reported rather than silently opening in the wrong profile.
5. Scope: Safari profiles only. Chrome, Firefox and other browser destinations are intentionally later work.

### Phase 7.5 — Delegate Quick Chat to remote agents (Hermes first) ✅
Status: v0.12.6, unit-tested and compile-checked.
1. **Hermes Agent Gateway provider.** Settings › AI accepts a Hermes base URL and bearer API key, normalizes a frontend root to `/v1`, and can use the gateway's username/password login as a Keychain-backed session-cookie fallback. It fetches the model list from `/v1/models` when the provider is selected and treats that server response as authoritative; Nemo handles OpenAI-compatible SSE and JSON chat responses through `/v1/chat/completions`.
2. **Remote agent ownership.** Hermes executes its own terminal, web, memory and skill tools on the machine where the gateway runs. Nemo does not send its Mac tool definitions or run its local agent loop for that provider, so there are no competing tool systems.
3. **Any OpenAI-compatible agent endpoint.** The generic OpenAI-compatible provider has a “Server runs its own agent tools” option. Turn it on for an agent gateway; leave it off for a normal hosted/local model that should use Nemo's Mac tools.
4. **Quick Chat first.** Quick AI, AI Chat and AI commands send their conversation and supported attachments to the selected remote endpoint and stream back the final answer. Existing local chat history remains in Nemo. Scheduled tasks continue to require Nemo's local agent tools and therefore do not use remote-agent providers.
5. **Trust boundary.** API keys stay in Keychain. Endpoint and provider names are shown in Settings, and remote-agent mode explicitly warns that prompts and attachments go to that endpoint and tool execution/approval is owned by the remote server. Plain HTTP bearer keys remain blocked except for loopback.
6. Later: cancellation/idempotency, Hermes Runs API progress and status, and optional deeper session reuse. GitHub Copilot delegation is no longer the primary direction; its existing provider remains available as an independent client integration.

### Phase 8 — Raycast-compatible extension host
**Go/no-go gate (do first):** Phase 7.5 may already cover much of the need for third-party integrations, so re-check what is still missing first. A short spike runs 3–5 extensions the owner actually uses (List and Detail views only) through a minimal host. Continue with the items below only if they work well enough; otherwise move this phase to Phase 12. Start the store as "install from a folder or git URL"; add the catalog and build pipeline only after that works.
1. `nemo-ext-host` in TypeScript on a bundled, codesigned Node runtime.
2. Process model: one child host process; one worker_thread per running command with heap limits; idle unload; host crash never takes down the app.
3. Versioned JSON-RPC protocol; host exposes only defined APIs; Swift validates every request.
4. Custom `react-reconciler` → serialized tree (List/Grid/Detail/Form/ActionPanel/MenuBarExtra) → diffs → native SwiftUI rendering; UI events go back over RPC.
5. Port non-DOM parts of current shim: `@raycast/utils` hooks, LocalStorage/Cache semantics, Toast/HUD, preferences, OAuth PKCE flow. System APIs (clipboard, open, selected text, apps, AI, trash, alerts) bridge to Swift.
6. Per-extension encrypted storage + password preferences in Keychain.
7. Store: catalog from `raycast/extensions`, build with esbuild (locally or via own CI + CDN).
8. Beyond Raycast: show declared capabilities at install; optional per-extension permissions later.
9. No-view, menu-bar, background-interval commands.
10. AI extensions: extension tools (Raycast AI Extensions format) become agent tools with risk tiers.
11. Compatibility suite: smoke tests for the top ~50 extensions.

### Phase 9 — iOS foundation
1. Build a native SwiftUI iPhone app with a focused companion experience, not a port of the Mac launcher.
2. Validate and share the platform-independent `NemoCore` and `NemoAI` packages across macOS and iOS 17+, with an iOS package build in CI so macOS-only APIs can't slip into them.
3. Bring Quick AI and chat to iPhone, including provider/model selection and per-device credentials stored in Keychain.
4. Add a share-sheet action to send selected text, links, or files into Quick AI or chat.
5. Keep Mac-only capabilities (global launcher/hotkeys, Spotlight file search, shell, and Apple Events) on macOS; defer cross-device data sync to Phase 10.

### Phase 10 — Sync
1. CKSyncEngine sync: AI chats, AI commands, scheduled tasks, MCP/integration config (not secrets), memory, notes, scopes/hotkey settings, aliases, installed-extension list.
   Not synced: clipboard history (opt-in later), credentials (except optional iCloud Keychain for AI keys).
2. Extend sync to the iOS app from Phase 9, covering the agreed user data while keeping credentials in Keychain.
3. Add iOS-available agent tools (EventKit, Contacts, Shortcuts/App Intents, remote MCP), widgets, Siri/App Intents, and richer share-sheet workflows.
   Mac-only tools (shell, Apple Events) can be delegated to the user's Mac when it's online. (Node extensions are not available on iOS.)

### Phase 11 — Polish & ship
1. Onboarding + permission center (Accessibility, Automation, Contacts, Calendars, Full Disk Access optional) and an agent-permissions overview.
2. Raycast `.rayconfig` import (only if the extension host in Phase 8 ships).
3. Deep links.
4. Performance budgets: hotkey→visible < 50 ms; keystroke→local results < 16 ms; idle RAM < 100 MB; first AI token as fast as the provider allows.
5. Opt-in crash reporting, Sparkle updates, docs; acknowledgements screen with third-party notices.
6. ✅ (done early) Launcher visual refresh: clean rounded corners and translucent glass; native Liquid Glass on macOS 26+; system-following theme.
7. ✅ (done early) Option to hide the menu bar icon (like Raycast); Settings stays reachable by relaunching the app, `nemo://settings`, or the launcher.

### Phase 12 — Later / maybe (deprioritized)
Decide later whether to build these.
1. Quicklinks: saved URLs/folders opened by name, with an optional `{query}` argument (e.g. `jira 1234`).
2. Snippets + text expansion: saved text with placeholders, inserted by keyword or from the launcher.
3. Menu-item search `mm` (front app's menus via Accessibility). Partially built: Core `MenuItem`/`MenuSearch` + tests, `MenuBarService`, `MenuScopeProvider` (not registered). Pressing items via AX is unverified.
4. Hyper key (Caps Lock → ⌃⌥⇧⌘): needs a low-level event tap or a HID remap; Karabiner-Elements already does it well.
5. Browser actions for the agent (click/fill in pages) via a companion browser extension.

## Nemo 2.0 — Native Hermes Desktop Client & Modular Architecture

Nemo 2.0 turns the Chat window into a Mac-native client for the full Hermes Dashboard/Gateway protocol (rather than polishing an iPad Catalyst port), while keeping the always-on launcher lean and near-idle whenever Chat is closed. Existing local/direct-provider chats (`ChatStore` + `AIConversation`) and the stateless `/v1` remote-agent provider stay intact rather than being forced into the same storage schema as remote Hermes sessions.

### Architectural boundaries
- **New `NemoHermes` package target** inside `Packages/NemoCore` (macOS 14+ and iOS 17+): houses the pure-Foundation Hermes Dashboard/Gateway transport, auth, and protocol models, isolated from `NemoAI` and `NemoAgent` so it can also back the Phase 9 iOS app.
- **Reuse Hermex's protocol core, not its UI:** lift and trim the pure-Foundation transport layer from Hermex (`HermesConnection`, `HermesGateway`, `HermesREST`, `HermesCall`, tolerant JSON decoding) rather than rewriting reconnect/replay edge cases from scratch. Keep Hermex's UIKit/SwiftData/Catalyst views out of Nemo. Hermex is MIT-licensed; carry attribution in `THIRD_PARTY_NOTICES.md`.
- **Separate runtimes, separate storage:** local Nemo threads remain in `AI/chats.sqlite`; Hermes sessions stay server-owned and are accessed through `NemoHermes`.
- **Chat-native in Nemo, dashboard-native on the web:** keep daily chat, session sync, thinking/tools, approvals, `clarify`, context chips, and light memory/skill helpers inside Nemo; link out to the Hermes web dashboard for heavy management screens instead of cloning the full dashboard.

### 2.0a — `NemoHermes` transport & Hermes Server connection
1. **Protocol layer:** port and trim `HermesConnection`, `HermesGateway`, `HermesREST`, and `HermesCall` into `NemoHermes`, stripping legacy `hermes-webui`, push relay, Bots rooms, and Screen/VNC routes. Pin against a tested `hermes-agent` commit and decode server payloads tolerantly.
2. **Authentication & host identity:** store credentials in the macOS Keychain with support for password login (cookie session), browser PKCE OAuth (reusing Nemo's loopback OAuth receiver), open-localhost page tokens, and custom proxy headers (such as Cloudflare Access). Verify host `install_id` and server version compatibility on sign-in.
3. **Shared persistent gateway:** maintain one WebSocket per server (or profile on a gateway Webapp) with ticketed upgrades, 15-second heartbeats, silence detection, single-flight 401 re-auth, and `replay_epoch` / `session.events_since` recovery so network drops reattach cleanly instead of duplicating prompts.
4. **Settings clarity:** present **Hermes Server** (Dashboard URL + WebSocket for full sessions) clearly alongside the existing stateless **Hermes Agent Gateway (`/v1`)** provider used by Quick AI, Cursor AI, and AI commands, with an option later to route Quick AI through the configured Hermes Server.
5. **Protocol verification first:** cover auth, ticketed upgrades, fence refusals, reconnect replay, and event decoding with fixture-backed unit tests in `NemoHermes` before wiring UI.

### 2.0b — Native Hermes Chat mode & turn UX
1. **Dual-mode Chat window:** add a Hermes mode behind `ChatWindowController` without modifying launcher callers or forcing remote session IDs into Nemo's local `ChatHistoryStore`.
2. **Sessions & projects sidebar:** list Hermes sessions grouped by profile and Hermes project/workspace, with search, new/resume/rename/delete/fork, and live `sessions.changed` sync across devices.
3. **Rich transcript & turn controls:** extend Nemo's existing `MarkdownView`, `ToolStepRow`, `ToolSteps`, `ToolApprovalCard`, and `ChatInput` with collapsible **Thinking** blocks, grouped tool-call cards (running, succeeded, failed), inline **`clarify`** prompt cards, remote tool approvals (with the Hermes server retaining execution authority), file/image attachments, and mid-turn **Stop**, **Steer**, and **Queue** controls.
4. **Mac-native context chips:** keep Nemo's removable context chips (front app, selected text, current browser tab, screen OCR) working when sending prompts to Hermes.
5. **Compact session bar:** show model, reasoning effort, profile, working folder/project, connection state, and live context-window/token usage in a compact header or popover rather than adding a permanent third column.
6. **Streaming scroll policy:** follow streamed output only while the user is already near the bottom, without fighting manual scrollback.

### 2.0c — Light Hermes extras & near-idle launcher hygiene
1. **Skills & slash commands:** wire `/` slash-command and skill autocomplete into the Hermes composer (`commandsCatalog` / `skills`), plus an optional lightweight read-only skill viewer sheet.
2. **Hermes Memory sheet:** add a compact viewer/editor sheet for Hermes agent and user memory, kept strictly separate from Nemo's local `AI/memory.json`.
3. **Dashboard handoff:** provide an "Open in Dashboard" action from Chat for full analytics, Kanban, and server administration.
4. **Clean socket teardown on close:** update `ChatWindowController` so closing the Hermes chat window cleanly disconnects `HermesGateway` and releases remote view/session state — no background heartbeats or socket activity while Chat is closed.
5. **Launcher idle hygiene:** measure baseline idle CPU, wakeups, and RAM first, then gate Nemo's resident services (`MCPService`, `ScreenshotIndexer`, `ScheduledTasksService`, `FocusService`, `NextMeetingService`, `BrowserDataStore`) so nothing polls or runs unless enabled and non-empty (lazy-start MCP on first local-agent or scheduled run; zero timers when no schedules or focus sessions are active).

### 2.0d — Claude & OpenAI subscription sign-in (no API key required)
Let users link their existing Claude (Pro/Max) and OpenAI (ChatGPT Plus/Pro) subscriptions for Nemo's own Quick AI, Cursor AI, AI commands, local Chat, and scheduled tasks — following the same local-CLI architecture Nemo already uses for GitHub Copilot (`CopilotACPClient`), rather than scraping web cookies or mimicking private first-party OAuth clients.
1. **Official CLI backends (macOS):**
   - **Claude subscription:** integrate via the official `claude` CLI (streaming JSON protocol) authenticated with the user's own `claude login` session.
   - **OpenAI subscription:** integrate via the official `codex` CLI (structured JSON / `app-server` stdio protocol) authenticated with the user's own `codex login` (ChatGPT) session.
2. **Credential & config isolation:** sign-in stays inside each official CLI and macOS Keychain; Nemo never reads or copies raw subscription tokens. Run both CLIs with isolated Nemo working directories/configs (mirroring `CopilotCLI.isolatedHome`) so the user's personal CLI plugins, hooks, and MCP servers do not leak into Nemo sessions.
3. **Tool & approval ownership:** disable each CLI's built-in file/shell tools and expose Nemo's own `AgentTool` registry over a private local MCP bridge (mirroring `CopilotToolBridge`), keeping Nemo's risk tiers, approvals, untrusted-content guard, and audit log intact.
4. **Settings › AI UX:** add **Claude (Subscription)** and **OpenAI (Subscription)** provider options with CLI detection, install/login guidance, account status, live model selection, and clear rate-limit/quota errors when a subscription window is exhausted.
5. **Native OAuth later:** only add direct in-app OAuth (needed for Phase 9 iOS) if Anthropic or OpenAI expose an officially supported third-party OAuth flow for consumer subscriptions.

### 2.0e — Two-process split (go/no-go after 2.0c profiling)
**Go/no-go gate:** build this only if 2.0c measurements still show undesirable idle RAM/CPU after closing Chat, or if independent Dock, `⌘Tab`, and `⌘Q` behavior for Chat justifies the added complexity.
1. **Single-bundle, two-process layout:** embed **Nemo Chat** as a helper app inside `Nemo.app` (for example `Contents/Helpers/Nemo Chat.app`), keeping the lightweight launcher as the sole `SMAppService` Login Item so installation, signing, and Sparkle updates stay a single `/Applications/Nemo.app` bundle.
2. **Process boundaries:** the launcher owns global hotkeys, the menu bar, the search panel, and lightweight scopes; `Nemo Chat` owns Hermes connections, transcripts, and heavy chat/MCP state. Quitting `Nemo Chat` with `⌘Q` drops Chat to 0% CPU and 0 MB RAM without quitting the launcher.
3. **IPC & ownership contract:** keep `nemo://` owned solely by the launcher and forward chat/session requests to `Nemo Chat` over a small versioned IPC or app-to-app URL contract. Share credentials via a matching Team ID and Keychain access group, and explicitly assign ownership of scheduled tasks and notifications before splitting.

### Out of scope for Nemo 2.0 (keep on the Hermes web dashboard or defer)
- **Full Kanban board UI** (dispatcher controls, bulk actions, dependency editing, and the separate Kanban WebSocket). If Kanban enters Nemo later, start with a lightweight `kb` launcher scope for quick card lookup, creation, and unblocking.
- **Multi-day Usage analytics charts** and weekly usage reports (live per-session context/token usage in Chat is enough for 2.0).
- **Full Skills file editor**, **Bots rooms**, **Git diff/commit UI**, **Screen/VNC viewer**, mobile push, and voice/AV controls.

## Risks
- Extension reconciler + API parity is the largest effort; stage it (List/Detail first).
- Signing/hardened runtime for the bundled Node binary (JIT entitlement).
- Spotlight gaps (excluded/unindexed volumes) — show indexing status; user's Spotlight privacy settings are respected.
- Raycast trademark use.
- Agent safety: prompt injection through mail/web/MCP content, over-broad tool access, scheduled tasks acting unattended — mitigated by risk tiers, approvals, untrusted-content rules and the audit log.
- Apple Events/Accessibility automation is brittle across app versions; prefer EventKit, Contacts, Shortcuts and App Intents where possible.
- Upstream Hermes Dashboard/Gateway protocol drift — mitigated by isolating `NemoHermes`, pinning against a tested `hermes-agent` commit, tolerant decoding, and fixture tests.
- Two-Hermes-setup confusion (`/v1` API key vs. Dashboard WebSocket) and approval-authority boundaries — keep local vs. remote session ownership explicit in UI and storage.
- License attribution when reusing MIT-licensed transport code from Hermex inside GPL-3.0 Nemo — document in `THIRD_PARTY_NOTICES.md`.
- Subscription-backed providers (Claude/OpenAI): official CLI protocols and subscription usage policies can change without notice, and consumer subscriptions are not available via official third-party OAuth on iOS — mitigate by keeping adapters isolated behind `NemoAI`, relying strictly on official CLIs rather than unofficial token scraping, and keeping API-key providers first-class.
- If 2.0e proceeds, cross-process IPC, Keychain access-group signing, and single-owner deep-link routing add operational complexity compared to single-process window teardown.

## 2.1 Remote read-only capabilities (Nemo → Hermes) — in progress, not shipped

- **Remote machine boundary:** Nemo and Hermes run on different Macs. Nemo only makes an outbound, authenticated connection (the existing Hermes Chat gateway socket; TLS required for remote hosts). Nemo never listens, and the two machines share no files.
- **Ownership:** Hermes owns reasoning, runs and sessions. Nemo owns local permission checks and running the read. Capabilities are scoped to one connected device and one Hermes session. Nothing goes into a global registry.
- **Scope:** only allowlisted read tools (the first is upcoming calendar events through EventKit, which never bypasses macOS privacy permissions). The local opt-in is OFF by default. Results are labelled untrusted and carry their source. This is not general approval enforcement.
- **Server side:** a standalone Hermes plugin in `integrations/hermes-nemo`. It is not installed live.
- **Deferred:** writes, availability in the background or while Chat is closed, the DSH adapter, a generic agent registry UI and automatic meeting workflows.
