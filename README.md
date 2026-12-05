# Nemo

By [Baral Labs](https://baral-labs.com). A fast, native macOS launcher and AI assistant: search apps, files and contacts, run commands, ask AI with your own API keys, and use Raycast-compatible extensions. Built in Swift, SwiftUI and AppKit, with iOS and cross-device sync planned.

> **Status:** v1.0.3 is current: native macOS launcher, search scopes, productivity built-ins, bring-your-own-key AI, Chat, local and remote-agent gateways, scheduled tasks, memory, MCP connectors, App Intents and Safari profile link routing. See [docs/ROADMAP.md](docs/ROADMAP.md) and [docs/RESUME.md](docs/RESUME.md).

## Download and Gatekeeper

Download and extract the [latest release](https://github.com/Baral-Labs/Nemo/releases/latest), then move `Nemo.app` to `/Applications`. Releases are **ad hoc-signed, not Developer ID-signed or notarized**, so Gatekeeper may block the first launch. Try **Open Anyway** in System Settings > Privacy & Security.

If it is still blocked, and you trust the release downloaded from this repository, run:

```bash
sudo xattr -rd com.apple.quarantine /Applications/Nemo.app
```

Then open Nemo again. This removes quarantine from this app only; it does not sign or notarize Nemo, or disable Gatekeeper system-wide.

## Features

### Launcher
- **Native and fast:** a SwiftUI and AppKit panel opened with ⌥Space (configurable). It uses Liquid Glass on macOS 26 and follows the system's light or dark appearance.
- **Search:** finds apps, System Settings panes, system commands and browser bookmarks. Results are ranked by how often and how recently you open them.
- **Inline answers:** math, unit and currency conversions, and time zones (`5 km in mi`, `100 usd to eur`, `time in tokyo`).
- **Favorites, aliases and hotkeys:** pin any result (⇧⌘F), give it a short alias (`sf` for Safari), or give it its own global hotkey.
- **Keyboard first:** an actions panel (⌘K) for every result, ⌘1–⌘9 quick paste, and contact cards you can move through with the keyboard.
- **Movable:** drag the launcher anywhere and it reopens in the same place on each display.
- **Deep links:** `nemo://` URLs open the launcher, a scope, Chat, an AI command or a Settings pane. Links that could run something always ask first.

### Search scopes
Type a keyword and press Tab to search only that scope:
- **Files (`ff`):** Spotlight search of file names and contents, with Quick Look, Open With and Open Terminal Here.
- **Contacts (`cc`):** full contact cards. Copy, call, email or open any field.
- **Calendar (`cal`) and Reminders (`rr`):** upcoming events with Join Meeting, and open reminders. Add a reminder in plain English (`rr call mom tomorrow 5pm !! #Home`).
- **Browser (`bb`):** open tabs (switch to or close them), bookmarks and history from Safari, Chromium browsers and Firefox.
- **Web (`w`):** your default search engine, live suggestions and `!bangs`. Optional inline results from Brave, Kagi, SearXNG or Google with your own key.
- **Safari Link Routing:** make Nemo the default browser and route websites from other apps to detected Safari profiles with ordered rules. Safari profile opening uses System & App Protection Override (or Accessibility on older macOS) plus Automation permission.
- **Clipboard history (`vv`):** text, links, images and files you copied. Password-manager copies are skipped, and you can exclude apps and set how long items are kept.
- **Transform clipboard (`tt`):** format or minify JSON, Base64 and URL encode or decode, change case, and more.
- **Emoji (`ee`):** a category grid with Frequently Used first. It can replace the system's emoji viewer.
- **Shell (`>` or `sh`):** runs a command in your login shell and streams its output and exit code. You can stop it, rerun it in your terminal, or reuse it from history.
- **Processes and ports (`ps`):** find a process by name, PID or port (`:3000`), then quit or force-quit it.
- **Notes (`nn`):** quick local notes (full-text search) in a floating window.
- **Screenshots (`ss`):** find screenshots by the text in them (opt-in, recognized on the device), then copy the text or image.
- **Dictionary (`define`):** offline definitions from the macOS dictionary.
- **Ask AI (`ai`):** streamed answers inside the launcher, with follow-ups.

### Commands and built-ins
- **Finder and developer tools:** Open Terminal Here (Terminal, iTerm2, Ghostty, Warp or Kitty), Open in Code Editor and New File Here.
- **Copying:** Copy Current Link or Path, and Copy as Markdown Link, from the front browser tab, Finder or document.
- **Screen tools:** Pick Color copies a hex color from anywhere on screen. Copy Text from Screen recognizes text on the device.
- **Timers and stopwatch:** `timer 25m tea` or `stopwatch`, with a countdown in the menu bar and a notification when it ends.
- **Focus mode:** blocks chosen apps and websites for a set time, with a countdown in the menu bar.
- **Next meeting:** shows a countdown to your next meeting in the menu bar, with Join and Open in Calendar.
- **Quick toggles:** Wi-Fi, Bluetooth, hidden files in Finder, Do Not Disturb and dark mode.
- **Script commands:** run scripts written in Raycast's format, with arguments, output modes and refresh.
- **Shortcuts:** shortcuts from the Shortcuts app appear as commands and run in the background.

### AI
- **Bring your own keys:**
  - Cloud: OpenAI, Anthropic, Gemini, OpenRouter, and any OpenAI-compatible endpoint (Groq, Together, Nous/Hermes, Liquid).
  - Local: Ollama, LM Studio, and Apple Intelligence on the device (macOS 26+). Apple Intelligence can use memory, Calendar, Reminders and timers.
  - GitHub Copilot models, by signing in with the Copilot CLI. Nemo runs Copilot in its own private profile, so your Copilot CLI MCP servers and plugins (and their sign-ins) don't start.
  - Keys are stored only in the Keychain, and requests go straight to the provider.
- **AI Chat:**
  - Chats are saved and searchable.
  - The input box has the model picker built in, and accepts file and image attachments.
  - You can edit and regenerate messages. Answers render Markdown and code.
  - Open it with ⌘J, from the menu bar, or with its own hotkey.
- **Ask AI in the launcher:** quick streamed answers. Switch models with `/model` or ⌘M, and continue a conversation in Chat with ⌘↵.
- **AI commands:** prompt templates that use `{selection}`, `{clipboard}`, `{browser-tab}`, `{argument}` and `{date}` (summarize, fix grammar, translate…). Each one can show, copy, paste or replace the selection, can have its own hotkey, and can be limited to on-device models.
- **AI at the cursor:** a hotkey opens a small prompt beside the text cursor in any app. The answer is inserted, or replaces the selected text.
- **Context chips:** attach the front app, the selected text, the current browser page or the text on screen to a chat message. Each chip can be removed, and nothing is sent without being shown.

#### Hermes API-key setup

Hermes' **web dashboard and OpenAI-compatible API server are separate services**. For password-free access, enable the API server with `API_SERVER_ENABLED=true` and a strong `API_SERVER_KEY` in Hermes' configuration, then start/restart `hermes gateway`. Its default endpoint is `http://127.0.0.1:8642/v1`.

In Nemo, choose **Hermes Agent Gateway**, enter the API server's `/v1` base URL and the matching **API_SERVER_KEY**, then click **Fetch Models** and **Test Connection**. This key is not the OpenAI/Nous/other model-provider key used by Hermes internally. Nemo requires the gateway key; username/password login and session-cookie authentication are no longer supported.

Remote HTTP endpoints are allowed, with a warning in Settings. HTTP does not encrypt API keys or conversations; use a trusted network or HTTPS. If the dashboard and API share a hostname, configure the reverse proxy to send `/v1/*` to the API server (normally port 8642), preserving the `/v1` path and `Authorization` header. Sending those requests to the dashboard instead produces a web-login redirect, even with an API key. Never expose an unauthenticated API or disable dashboard authentication to fix routing.

If Nemo cannot connect, check that Hermes is listening on the address and port in the Base URL. A server bound to `127.0.0.1` is reachable only through loopback on that machine, not through its other network addresses. If Nemo and Hermes run on the same Mac, use `http://127.0.0.1:8642/v1`; for another Mac, use a secure forwarding setup such as the one below.

##### Host the Hermes API over Tailscale

On the Mac running Hermes, keep its API bound to `127.0.0.1:8642` and enable Tailscale on both Macs. Check `tailscale serve status` first so you don't overwrite an existing service on port 8642. Then run on the Hermes Mac:

```bash
tailscale serve --bg --tcp=8642 tcp://127.0.0.1:8642
tailscale serve status
tailscale ip -4
```

In Nemo on the other Mac, use `http://<hermes-tailscale-ip>:8642/v1` and the existing `API_SERVER_KEY`, then fetch models and test the connection. Tailscale encrypts traffic between devices; its access controls determine which devices can reach the API. Keep the API key enabled and restrict tailnet access to trusted devices.

This forwards only the API port without changing Hermes' web dashboard or its existing public URL. To remove this forwarding later, run `tailscale serve --tcp=8642 off` on the Hermes Mac. If the connection fails, check Tailscale connectivity and access controls, the Serve status, and that the local API is running on port 8642.

See the [Hermes API server guide](https://hermes-agent.nousresearch.com/docs/user-guide/features/api-server).

### Agent
- **Tools on your Mac:**
  - Files: Spotlight search and reading.
  - Calendar, Reminders and Contacts.
  - Notes and Mail: search, read, create, and draft replies.
  - Open browser tabs and page text.
  - The clipboard and running apps.
  - Shortcuts, shell commands, focus mode, appearance and volume.
  - Nemo's own notes.
- **Every call shown:** tool calls appear step by step in the conversation.
- **Approval levels:**
  - Read tools run without asking.
  - Write tools ask once and can be set to Always Allow. They ask again after the agent has read untrusted content.
  - Destructive tools (delete, quit an app, run a shell command, send mail) always ask.
  - Every call is recorded in a local activity log.
- **Web access for the agent:** opt-in (off by default, in Settings › Web Results). The agent can search the web with your Brave, Tavily or similar provider key and read public HTTPS pages (private and local addresses are blocked, pages are size-limited), and cites its sources.
- **Memory:** short facts and preferences that you can view and edit, used in Chat, Ask AI and scheduled tasks. On by default.
  - Just ask, with any model including Apple Intelligence: "remember that I prefer metric units", "forget my old address", "what do you know about me?". Each change shows a chip with Undo.
  - The AI can also offer to save, change or forget a fact; it asks first.
- **Personalization (opt-in):**
  - **Learn About Me** reads the sources you pick (your account name, your contact card, calendar patterns, your city, installed apps, git and GitHub identity). You see every fact, can edit or untick it, and only the ones you keep are saved to Memory.
  - **Tell AI about this Mac's settings** adds your region, language, time zone, units, clock, currency and Mac model to each request. It's read fresh each time and never saved.
- **Scheduled tasks:** schedules in plain English or cron (for example "every weekday at 8am, summarize my calendar and unread mail"). Each task has its own model and allowed actions, and keeps a run history. Results arrive as notifications or are saved as a Note. Unattended runs never run destructive tools.
- **Small-model friendly:** tool names that a model gets slightly wrong are fixed automatically. If a tool doesn't exist, the model is told which tools have similar names.

### Integrations
- **MCP connectors:**
  - Supports local (stdio) and remote (streamable HTTP) MCP servers, with OAuth sign-in (PKCE, dynamic registration and token refresh). Secrets are kept in the Keychain.
  - Server tools, resources and prompts become agent tools. Their output is always treated as untrusted, and each tool can be switched off.
- **Connector catalog:** one-click setup for Notion, Linear, GitHub, Slack, Granola and Microsoft 365 (WorkIQ). You can also import existing `mcpServers` JSON configs. Imported local commands start switched off until you review them.
- **GitHub Copilot models:** Copilot models can use all of Nemo's tools and connectors, through a private local endpoint and with Nemo's approvals. Copilot's own tools and MCP servers stay off.
- **Shortcuts, Siri and Spotlight:** App Intents for Ask Nemo, Run Nemo AI Command, Search Nemo and Open Nemo Chat. AI commands are indexed in Spotlight on macOS 15+.

### Privacy
- **Local first:** no telemetry. Search, clipboard history, OCR, notes, memory and the activity log stay on your Mac.
- **Your data goes only to the AI provider you choose,** and only when you ask. On-device-only routing keeps sensitive commands off the network.

## Requirements

- macOS 14 Sonoma or later
- Xcode 16+ (Swift 6)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`

## Getting started

```bash
make project   # generate Nemo.xcodeproj from project.yml
make test      # run package tests, build the app, and check native input and Mail script compilation
make test-core # run Swift package tests only
make run       # build and launch (menu bar app, no Dock icon)
make release   # optimized build at .build/DerivedData/Build/Products/Release/Nemo.app
```

Only one copy runs at a time. Launching another copy (for example, `make run` while an installed copy is running) replaces the running one. A `nemo://` link that starts a second copy is handed to the copy that's already running.

To open in Xcode, run `make project`, then `open Nemo.xcodeproj`. The `.xcodeproj` is generated, so edit `project.yml` instead of the project file.

### Signing

Debug builds are ad-hoc signed. To sign with your own team, create `Configs/Local.xcconfig` (git-ignored):

```
DEVELOPMENT_TEAM = ABCDE12345
CODE_SIGN_IDENTITY = Apple Development
```

See [docs/RESUME.md](docs/RESUME.md) for setting up a new machine.

## Using the launcher

Press **⌥Space** to open the launcher. You can change the shortcut in Settings. It searches apps, System Settings panes, system commands and browser bookmarks, does math and unit conversions inline (`2x2`, `5 km in mi`, `100 usd to eur`, `time in tokyo`), and ranks results by how often and how recently you open them.

| Key | Action |
|---|---|
| ↑ / ↓, ⌃N / ⌃P | Move selection |
| ↵ | Open |
| ⌘↵ | Reveal in Finder |
| Tab | Enter a scope (on its keyword or a "Search …" row), otherwise accept inline completion |
| ⌘K | Show actions |
| ⌘J | Open AI Chat |
| ⇧⌘F | Add to or remove from Favorites |
| ⌘1–⌘9 | Paste a clipboard history item (in `vv`) |
| ⌘⇧C / ⌘⇧N | Copy path / copy name |
| ⌘, | Settings |
| Esc | Clear query, then close |

Drag the launcher by its search bar or footer to move it; it reopens there. Favorites (⇧⌘F) are listed first when the search is empty, and any item can get its own global hotkey from **Assign Hotkey…** in the actions menu. Both are managed in **Settings › Favorites & Hotkeys**.

An alias is a short keyword for any root item (for example, `sf` for Safari). Typing an exact alias puts that item first. To set one, choose **Set Alias…** from the item's actions (⌘K), or use **Add Alias…** in **Settings › Aliases**. That pane lists only items that have an alias.

### Scopes

Type a scope's keyword and press Tab to search only that scope (`cc john` then Tab searches Contacts for “john”). Space never switches scope, so you can type `cc something` as plain text. You can also give each scope its own hotkey. Keywords and hotkeys can be changed in **Settings › Scopes**.

| Scope | Keyword | Searches |
|---|---|---|
| Files | `ff` | Spotlight file names, then file contents; Quick Look (⌘Y), Open With, Open Terminal Here. Developer and man-page noise is hidden, and excluded folders can be edited. |
| Contacts | `cc` | Names, nicknames, companies, emails and phone numbers, with a full contact card. Press Tab or → to move into the card, ↑↓ to pick a value, ↵ to copy it and ⌘↵ to call, email or open it; ← or Esc goes back to the list. |
| Calendar | `cal` | Upcoming events, with a "Join meeting" action. |
| Reminders | `rr` | Open reminders. Add a reminder by typing it, for example `rr call mom tomorrow 5pm !! #Home`. |
| Browser | `bb` | Open tabs (Switch to Tab, Close Tab), bookmarks and history from Safari, Chromium-based browsers and Firefox. |
| Web | `w` | Your default engine, live suggestions and `!bangs` (`!yt`, `!gh`, …). Optionally shows results from Brave Search, Kagi, SearXNG or Google Programmable Search, using your own API key stored in the Keychain. |
| Clipboard History | `vv` | Text, links, images and files you copied. ↵ pastes into the front app. Password-manager and transient copies are skipped, and you can exclude apps and set retention in **Settings › Clipboard**. |
| Transform Clipboard | `tt` | Transforms the current clipboard text: format or minify JSON, base64 and URL encode or decode, change case, and more. ↵ pastes the result, ⌘↵ copies it. |
| Emoji | `ee` | A grid of emoji grouped by category, with Frequently Used first. Arrow keys move between tiles, and ↵ pastes the emoji. To replace the system viewer, give it the hotkey ⌃⌘Space in **Settings › Scopes** and accept the conflict warning. |
| Shell | `sh` or `>` | Type `> command` and press ↵ to run it in your login shell. Output streams beside the list with the exit code; ⇧⌘C copies it, ⌃C stops it (including any child processes and background jobs it started), ⌘T reruns it in your terminal. Recent commands are kept. Timeout and history are in **Settings › Shell Commands**. |
| Ask AI | `ai` | Type a question and press ↵ (or pick the "Ask AI" fallback row) for a streamed answer with your default model. Follow-ups stay in context; ⌘↵ continues in the chat window. |
| Processes & Ports | `ps` | Running processes by name or PID, or `:3000` to find what is listening on a port. ↵ quits the process (with confirmation); ⇧⌘⌫ force-kills it. |

### Commands

These run from the root search, next to apps:

- **Open Terminal Here**, **Open in Code Editor** and **New File Here** act on the front Finder window. The terminal (Terminal, iTerm2, Ghostty, Warp or Kitty) and the editor are chosen in **Settings › Files & Terminal**.
- **Copy Current Link or Path** copies the current browser tab's URL, the Finder selection or folder, or the front document's file path. **Copy as Markdown Link** copies `[title](url)` instead.
- **Pick Color** copies a hex color from anywhere on screen. **Copy Text from Screen** lets you drag over a region and copies its text, recognized on the device.
- **Script commands** work like Raycast's. Put scripts with `@raycast.*` metadata comments in `~/Library/Application Support/Nemo/Script Commands/` or in folders you add in **Settings › Scripts & Shortcuts**. Arguments, output modes and refresh are supported.
- **Shortcuts** from the Shortcuts app appear as commands and run in the background.
- **Toggle Wi-Fi**, **Toggle Bluetooth**, **Toggle Hidden Files** and **Toggle Do Not Disturb** are quick toggles. Bluetooth works best with `blueutil` (`brew install blueutil`). Do Not Disturb runs a Shortcut you create (Set Focus › Do Not Disturb › Toggle); its name is set in **Settings › General**.

### AI

Bring your own keys: OpenAI, Anthropic, Gemini, OpenRouter, any OpenAI-compatible endpoint (Groq, Together, Nous/Hermes…), Ollama or LM Studio, Apple Intelligence on-device models (macOS 26+), and GitHub Copilot by signing in through the Copilot CLI. Set them up in **Settings › AI**; keys are stored in the Keychain and requests go straight to the provider.

- **Ask AI** (`ai`) answers in the launcher. Its footer shows the current model; click it, press ⌘M, or type `/model` to switch the default model (the root command **Switch AI Model** does the same).
- **AI Chat** opens a window with saved, searchable chats, a model picker, file and image attachments, and editable messages. Open it with ⌘J in the launcher (from Ask AI this continues the conversation), from the menu bar icon, or with its own global hotkey in **Settings › AI**. While Chat or Settings is open, the app shows in the menu bar and Dock.
- **AI Commands** are prompt templates over `{selection}`, `{clipboard}`, `{browser-tab}`, `{argument}` and `{date}` (summarize, fix grammar, translate…). They can show, copy, paste or replace the selection, can be marked on-device only, and can each get a hotkey. Edit them in **Settings › AI**.
- **AI at the cursor**: set a hotkey in **Settings › AI**, then press it in any app to open a prompt beside the text cursor. ↵ asks, ↵ again inserts the answer (or replaces the selected text), Esc closes.

### Agent

In Chat and Ask AI, models that support tool calling can use 28 tools (on by default; **Let AI use tools on this Mac** in **Settings › AI** turns them off): Spotlight file search and reading, clipboard, running apps, Calendar and Reminders, Contacts, Shortcuts, shell commands, Notes (search, read, create, append), Mail (search by subject or sender, read, drafts), and open browser tabs (list, read page text). Each call is shown step by step. Apple Intelligence on-device models get a small set: memory, Calendar, Reminders and timers.

- **Read** tools run without asking. **Write** tools ask once and can be set to Always Allow (revoke them in Settings). They ask again after the agent has read untrusted content such as a web page. **Destructive** tools (delete, quit an app, run a shell command, send mail) always ask.
- Chat's **Add context** menu attaches the front app, the selected text, the current browser page or on-screen text as removable chips. They are gathered on demand and sent only with that message.
- Every tool call is recorded in an activity log on this Mac (**Show Activity Log in Finder** in Settings › AI).
- To read a page's text, enable **Allow JavaScript from Apple Events**: in Safari under Settings › Developer, in Chromium browsers under View › Developer.

**Settings › General › Appearance** chooses System, Light or Dark. The default, System, follows macOS.

### Permissions

macOS asks for each permission the first time a scope needs it. Everything is read locally; nothing is uploaded.

| Permission | Used for |
|---|---|
| Contacts, Calendars, Reminders | The matching scopes |
| Full Disk Access | Browser bookmarks and history |
| Automation (per browser, Finder, Notes, Mail, front app) | Open tabs, Finder commands, Copy Current Link or Path, and the agent's Notes, Mail and browser tools |
| Accessibility | Pasting into the front app (clipboard, emoji, transforms, AI commands), reading selected text and the text cursor position |
| Screen Recording | Copy Text from Screen and the Chat "Screen text" context |

To hide the menu bar icon, turn it off in **Settings › General**. To get back to Settings, open Nemo again from Finder, press ⌘, in the launcher, or go to `nemo://settings`.

## Repository layout

```
Apps/macOS/Nemo/          macOS app target (SwiftUI + AppKit)
Packages/NemoCore/        shared Swift package (macOS + iOS) with the NemoCore, NemoAI and NemoAgent libraries
Configs/                  xcconfig build settings
docs/                     roadmap and design docs
project.yml               XcodeGen project spec
```

## Deep links

| URL | Action |
|---|---|
| `nemo://open` | Show the launcher |
| `nemo://search?q=…` | Show the launcher with a query |
| `nemo://search?scope=files&q=…` | Search one scope by ID (`files`, `contacts`, `calendar`, `reminders`, `browser`, `web`, `clipboard`, `transform`, `emoji`, `processes`, `ai`) |
| `nemo://chat` / `nemo://chat/<id>` | Open AI Chat (a new or saved chat) |
| `nemo://ai-command/<id>` | Run an AI command, after you confirm it |
| `nemo://settings` | Open Settings |
| `nemo://settings/<pane>` | Open a Settings pane (`general`, `appearance`, `favorites`, `ai`, `scopes`, `files`, `shell`, `web`, `clipboard`, `scripts`, `aliases`, `permissions`, `about`) |

Any web page or app can open a link, so links never pre-fill a shell command: a link into the shell scope opens it empty. A link that runs an AI command asks first, because the command can read the selection, clipboard or browser tab and send it to your AI provider. Item hotkeys run without asking.

Links using the legacy URL scheme are still supported.

## Upgrading

On first launch, Nemo copies the previous installation's data, settings and Keychain keys; macOS may ask once before Nemo can read each saved key. The originals are left in place. Because the app identity changed, grant Nemo the privacy permissions again (Accessibility, Full Disk Access, Contacts, Calendars, Automation) and turn on **Launch at login** again. After confirming Nemo works, you can remove the previous app.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Nemo is distributed under GPL-3.0. First-time contributors accept the [Contributor License Agreement](CLA.md) in a pull-request comment. You retain ownership of your work while allowing Baral Labs to include it in open-source and commercial editions.

## License

Copyright © 2026 Baral Labs. Nemo is free software under the [GNU General Public License v3.0](LICENSE). You can use, change and share it, and changed versions you distribute must stay under GPL-3.0. Third-party notices are in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
