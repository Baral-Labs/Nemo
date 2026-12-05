import AppKit
import SwiftUI
import NemoCore

/// `tt`: developer transforms (JSON, base64, URL, case, lines) applied to the clipboard's text.
/// ↵ pastes the result into the front app; ⌘↵ copies it.
@MainActor
final class TextTransformScopeProvider: ScopeProvider {
    let scope = SearchScope.transform

    private var outputs: [String: (transform: TextTransform, output: String)] = [:]
    private var input = ""
    private static let emptyKey = "transform.empty"

    func search(_ query: String) async -> [ResultSection] {
        input = NSPasteboard.general.string(forType: .string) ?? ""
        outputs = [:]
        guard !input.isEmpty else {
            return [ResultSection("Transform Clipboard", items: [SearchItem(
                stableKey: Self.emptyKey,
                title: "The clipboard has no text",
                subtitle: "Copy some text, then come back",
                subtype: .systemCommand,
                target: .command(id: Self.emptyKey),
                symbolName: "doc.on.clipboard"
            )])]
        }
        let terms = query.lowercased().split(separator: " ").map(String.init)
        var valid: [SearchItem] = []
        for transform in TextTransform.allCases {
            let haystack = ([transform.title, transform.rawValue] + transform.keywords).joined(separator: " ").lowercased()
            guard terms.allSatisfy({ haystack.contains($0) }) else { continue }
            guard let output = transform.apply(input), transform.isReport || output != input else { continue }
            let key = "transform.\(transform.rawValue)"
            outputs[key] = (transform, output)
            valid.append(SearchItem(
                stableKey: key,
                title: transform.title,
                subtitle: Self.preview(output),
                subtype: .systemCommand,
                target: .command(id: key),
                symbolName: transform.symbolName
            ))
        }
        return [ResultSection("Clipboard: \(Self.preview(input))", items: valid)]
    }

    func primaryActionTitle(for item: SearchItem) -> String? {
        guard let entry = outputs[item.stableKey] else { return nil }
        return entry.transform.isReport ? "Copy Result" : ScopeActionContext.pasteTitle
    }

    func activate(_ item: SearchItem, context: ScopeActionContext) -> Bool {
        if item.stableKey == Self.emptyKey { context.close(); return true }
        guard let entry = outputs[item.stableKey] else { return false }
        if entry.transform.isReport {
            context.copyWithHUD(entry.output)
        } else {
            context.paste(entry.output)
        }
        return true
    }

    func actions(for item: SearchItem, context: ScopeActionContext) -> [LauncherAction] {
        guard let entry = outputs[item.stableKey], !entry.transform.isReport, PasteSimulator.canPostEvents else { return [] }
        return [LauncherAction(id: "copyTransform", title: "Copy Result", symbol: "doc.on.doc", shortcut: "⌘↵") {
            context.copyWithHUD(entry.output)
        }]
    }

    func detail(for item: SearchItem, context: ScopeActionContext) -> AnyView? {
        guard let entry = outputs[item.stableKey] else { return nil }
        return AnyView(TextTransformDetailView(output: entry.output, input: input))
    }

    private static func preview(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.count > 80 ? String(trimmed.prefix(80)) + "…" : trimmed
    }
}

private struct TextTransformDetailView: View {
    let output: String
    let input: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                Text(output.count > 20_000 ? String(output.prefix(20_000)) + "\n…" : output)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(14)
            }
            .scrollIndicators(.never)
            Divider()
            HStack {
                Text("Input").foregroundStyle(.secondary)
                Spacer()
                Text("\(input.count.formatted()) → \(output.count.formatted()) characters")
            }
            .font(.system(size: 11))
            .padding(12)
        }
    }
}
