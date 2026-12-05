# Nemo — agent instructions

Nemo by Baral Labs (baral-labs.com) is a native macOS launcher and AI assistant (iOS later) written in Swift. The roadmap is in `docs/ROADMAP.md`. Current status, new-machine setup, the release process and hard-won gotchas are in `docs/RESUME.md`; read it first.

## Principles
- Native first: SwiftUI + AppKit (NSPanel launcher), Spotlight/`NSMetadataQuery`, Contacts, EventKit, Keychain, CloudKit.
- Local-first and private: no telemetry; secrets go only in Keychain.
- Extensions are Raycast-compatible. They run in an isolated Node host process, one worker per command, communicating over JSON-RPC and rendered natively in SwiftUI. Compatibility fixes go in Nemo, never in extension code.
- No voice features (dictation, TTS, Whisper, and so on).
- Don't use "Raycast" in branding. "Raycast-compatible" is fine.

## Layout
- `Apps/macOS/Nemo/` — macOS app target
- `Packages/NemoCore/` — shared, platform-independent logic (must also build for iOS 17): libraries `NemoCore`, `NemoAI` (providers, `JSONValue`) and `NemoAgent` (tool registry, risk tiers, agent loop)
- `Configs/Base.xcconfig` — build settings; `Configs/Local.xcconfig` holds personal signing and is git-ignored
- `project.yml` — XcodeGen spec; the `.xcodeproj` is generated and git-ignored

## Build & test
- `make test`: Swift package tests (Swift Testing)
- `make build`: generate the project and build the app
- `make run`: build and launch

## Conventions
- Swift 6 strict concurrency; UI types are `@MainActor`.
- Put testable logic in packages, not in the app target.
- Log with `OSLog`, using subsystem `AppIdentity.bundleIdentifier`.
- Bump `MARKETING_VERSION` (patch for bug fixes, minor for features) and `CURRENT_PROJECT_VERSION` in `Configs/Base.xcconfig` with every bug fix or feature.
