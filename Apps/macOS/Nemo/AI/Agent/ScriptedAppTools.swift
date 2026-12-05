import Foundation
import NemoAI
import NemoAgent
import NemoCore

/// Runs AppleScript for an agent tool; failures become safe-to-show `ToolError`s (permission, timeout, hints).
func runScript(_ source: String, app: String, timeout: TimeInterval) async throws -> String {
    switch await AppleScriptRunner.run(source, timeout: timeout) {
    case .success(let output): return output
    case .failure(let message): throw ToolError(AppleScriptFailure.message(for: message, app: app))
    }
}

/// `text` cut to `limit` characters, with a note when something was dropped.
func capped(_ text: String, to limit: Int) -> String {
    text.count > limit ? String(text.prefix(limit)) + "\n[truncated after \(limit) characters]" : text
}

/// A short single-line excerpt for approval summaries.
func excerpt(_ text: String, limit: Int = 400) -> String {
    let flat = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return flat.count > limit ? String(flat.prefix(limit)) + "…" : flat
}
