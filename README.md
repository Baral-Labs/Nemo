# Nemo

Nemo is a native macOS launcher and AI assistant from [Baral Labs](https://baral-labs.com). Search your Mac, run commands, use AI models you choose, and let an agent perform tasks with your approval. Built with Swift, SwiftUI and AppKit.

**Current release:** v1.1.0 · macOS 14 Sonoma or later · GPL-3.0

[All features](https://baral-labs.com/nemo/features/) · [Latest release](https://github.com/Baral-Labs/Nemo/releases/latest) · [Roadmap](docs/ROADMAP.md)

## Download and Gatekeeper

Download and extract the [latest release](https://github.com/Baral-Labs/Nemo/releases/latest), then move `Nemo.app` to `/Applications`.

Releases are ad hoc-signed, not Developer ID-signed or notarized, so Gatekeeper may block the first launch. Open Nemo, then choose **Open Anyway** in **System Settings > Privacy & Security**.

If it is still blocked, and you trust the release downloaded from this repository, run:

```bash
sudo xattr -rd com.apple.quarantine /Applications/Nemo.app
```

Open Nemo again. This removes quarantine from Nemo only; it does not sign or notarize the app or disable Gatekeeper system-wide.

## What you can do

- **Launch and search:** press ⌥Space to find apps, files, contacts, events, browser tabs and more. Use keywords and Tab to search a single scope.
- **Use built-in tools:** clipboard history, notes, screenshots, dictionary, emoji, shell commands, process management, timers, focus mode and text transforms.
- **Choose your AI:** OpenAI, Anthropic, Gemini, OpenRouter, compatible endpoints, Ollama, LM Studio, Apple Intelligence and GitHub Copilot. Includes quick answers, Chat, reusable AI commands and AI at the text cursor.
- **Act on your Mac:** compatible models can work with files, Calendar, Reminders, Contacts, Notes, Mail, browser tabs, Shortcuts and the shell.
- **Control approvals:** reading runs freely; writing asks once or always asks, depending on your choice; destructive actions always ask. Every tool call is recorded locally.
- **Automate and connect:** scheduled tasks, editable memory, MCP connectors, App Intents for Shortcuts and Siri, and `nemo://` deep links.

See the [complete feature list](https://baral-labs.com/nemo/features/) for details. Hermes Agent users have separate [gateway setup instructions](docs/HERMES.md).

## Privacy and permissions

Nemo has no telemetry. Search data, clipboard history, notes, memory and the activity log stay on your Mac. API keys and connector tokens are stored in the macOS Keychain. AI requests go directly to the provider you choose, and only when you make a request. Sensitive AI commands can be restricted to on-device models.

macOS requests Contacts, Calendars, Reminders, Full Disk Access, Automation, Accessibility or Screen Recording only when a feature needs them. **Settings > Permissions** shows their status. See [SECURITY.md](SECURITY.md) for security details and reporting.

## Build from source

Requirements: macOS 14 or later, Xcode 16+ with Swift 6, and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
brew install xcodegen
make project   # generate Nemo.xcodeproj
make test      # package tests, app build and native checks
make test-core # Swift package tests only
make run       # build and launch
make release   # optimized build in .build/DerivedData/Build/Products/Release
```

To open the project in Xcode, run `make project`, then `open Nemo.xcodeproj`. The project file is generated, so edit `project.yml` instead.

Only one copy runs at a time. Launching another copy replaces the running one, and deep links go to the copy already running.

### Signing

Debug and release builds are ad hoc-signed by default. To use your development team, create the git-ignored `Configs/Local.xcconfig`:

```xcconfig
DEVELOPMENT_TEAM = ABCDE12345
CODE_SIGN_IDENTITY = Apple Development
```

See [docs/RESUME.md](docs/RESUME.md) for setup, release and maintenance details.

## Repository layout

```text
Apps/macOS/Nemo/      macOS app target
Packages/NemoCore/    shared NemoCore, NemoAI and NemoAgent libraries
Configs/              xcconfig build settings
docs/                 roadmap and technical notes
project.yml           XcodeGen project specification
```

## Upgrading

On first launch after an upgrade, Nemo may copy the previous installation's data, settings and Keychain keys while leaving the originals in place. If the app identity changed, grant privacy permissions and enable **Launch at login** again.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). First-time contributors accept the [Contributor License Agreement](CLA.md) in a pull-request comment. You keep ownership of your work while allowing Baral Labs to include it in open-source and commercial editions.

## License

Copyright © 2026 Baral Labs. Nemo is free software under [GPL-3.0](LICENSE). Changed versions you distribute must remain under GPL-3.0. Third-party notices are in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
