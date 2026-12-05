# Security & Privacy

Nemo is local-first.

- **No telemetry.** The app sends no analytics or tracking data.
- **Network requests** are made only when you ask for them, for example web search, AI requests sent directly to the provider you configured, or extension installs.
- **Secrets** such as AI API keys and extension passwords are stored in the macOS Keychain, never in plain-text files.
- **Local data** (clipboard history, chats, settings) is kept in `~/Library/Application Support/Nemo`, which only your user account can read (mode 0700). Logs redact queries, URLs, chat errors and script output.
- **AI** requests go directly from your Mac to the provider you chose; Nemo runs no relay server. Selected text, the clipboard or a browser tab is sent only when you run a command that uses it. AI commands can be marked on-device only, so they run only with Apple's on-device model or a local Ollama/LM Studio server. Chats are saved locally in SQLite.
- **API keys are sent only over HTTPS.** Plain `http://` is allowed only for keyless servers or servers on this Mac (`localhost`, `127.0.0.1`, `::1`), so a key can't leak over the network.
- **Deep links** (`nemo://`) can be opened by any web page or app, so they are treated as untrusted. A link never pre-fills a shell command, and a link that runs an AI command asks before it reads your selection, clipboard or browser tab.
- **Links in your data** (contact URLs, event and reminder links, copied links) open only with web, mail, phone, messaging, maps, calendar, settings and meeting-app schemes. Other schemes, and `http(s)` links without a host, are blocked, so a shared calendar invite or contact card can't use a link to launch an arbitrary app handler.
- **Pasting.** When Nemo pastes for you, it puts its temporary copy and the clipboard it restores afterwards in the clipboard marked as transient, so clipboard managers (including its own history) skip them.
- **Extensions** will run in a separate Node.js process, each in its own worker, and can reach the app only through a defined RPC API. *(Arrives with the extension phase.)*
- **Distribution:** Developer ID signed, notarized, hardened runtime.

## Reporting a vulnerability

Report vulnerabilities privately through [GitHub private vulnerability reporting](https://github.com/Baral-Labs/Nemo/security/advisories/new). Do not open a public issue.
