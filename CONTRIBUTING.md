# Contributing to Nemo

## Before your first contribution

Read and accept the [Baral Labs Individual Contributor License Agreement](CLA.md). It lets Nemo stay open source under GPL-3.0 while preserving Baral Labs' ability to offer commercial editions. You keep ownership of your contribution.

After opening your pull request, post this exact comment:

> I have read the CLA Document and I hereby sign the CLA.

Do not edit or delete that comment after a maintainer has accepted it. A maintainer must see the acceptance before merging your first contribution and any contribution from a new author. Do not submit code you are not entitled to license under the CLA.

## Setup

See [Getting started](README.md#getting-started). Before opening a PR, make sure `make test` and `make build` both pass.

## Guidelines

- Prefer native frameworks: SwiftUI/AppKit for UI, Spotlight (`NSMetadataQuery`), Contacts, EventKit and Keychain for data and secrets.
- Put platform-independent logic in `Packages/NemoCore` so iOS can reuse it, and add tests with Swift Testing.
- Use Swift 6 strict concurrency. Annotate UI code with `@MainActor`.
- Don't add telemetry. Any network call must be user-initiated or clearly disclosed in [SECURITY.md](SECURITY.md).
- Edit `project.yml`, not the generated `.xcodeproj`.

## Commits

Keep commits small and focused, and write messages in the imperative mood (for example, `Add file search scope`).
