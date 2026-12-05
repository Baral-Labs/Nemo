import AppKit
import SwiftUI
import NemoCore

/// Clipboard History scope: pinned items first, then everything copied, newest first.
/// ↵ pastes into the app that was in front; ⌘↵ only copies.
@MainActor
final class ClipboardScopeProvider: ScopeProvider {
    let scope = SearchScope.clipboard
    var numberedShortcuts: Bool { true }

    private var entries: [Int64: ClipboardEntry] = [:]
    private static let accessKey = "clipboard.access"
    private static let disabledKey = "clipboard.disabled"
    private static let displayLimit = 300

    func search(_ query: String) async -> [ResultSection] {
        guard Preferences.clipboardHistory else {
            return [ResultSection("Clipboard History", items: [SearchItem(
                stableKey: Self.disabledKey,
                title: "Clipboard history is off",
                subtitle: "Turn it on in Settings › Scopes",
                subtype: .systemCommand,
                target: .command(id: Self.disabledKey),
                symbolName: "pause.circle"
            )])]
        }
        let service = ClipboardService.shared
        let matches = ClipboardSearch.filter(service.entries(), query: query.trimmingCharacters(in: .whitespaces))
        entries = Dictionary(matches.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let now = Date.now
        let shown = matches.filter(\.isPinned) + matches.filter { !$0.isPinned }.prefix(Self.displayLimit)
        ClipboardIcons.shared.show(shown)
        let pinned = shown.filter(\.isPinned).map { Self.item(for: $0, now: now) }
        let recent = shown.filter { !$0.isPinned }.map { Self.item(for: $0, now: now) }
        var sections = [ResultSection("Pinned", items: pinned), ResultSection(query.isEmpty ? "Recent" : "Results", items: Array(recent))]
        if !PasteSimulator.canPostEvents, !matches.isEmpty {
            sections.append(ResultSection("Setup", items: [SearchItem(
                stableKey: Self.accessKey,
                title: "Allow Accessibility to Paste",
                subtitle: "Without it, ↵ copies and you paste with ⌘V",
                subtype: .systemCommand,
                target: .command(id: Self.accessKey),
                symbolName: "hand.raised"
            )]))
        }
        return sections
    }

    func primaryActionTitle(for item: SearchItem) -> String? {
        switch item.stableKey {
        case Self.accessKey: return "Open Accessibility Settings"
        case Self.disabledKey: return "Open Settings"
        default:
            guard entry(for: item) != nil else { return nil }
            guard PasteSimulator.canPostEvents else { return "Copy to Clipboard" }
            let app = NSWorkspace.shared.frontmostApplication?.localizedName
            return app.map { "Paste to \($0)" } ?? "Paste"
        }
    }

    func activate(_ item: SearchItem, context: ScopeActionContext) -> Bool {
        switch item.stableKey {
        case Self.accessKey:
            PasteSimulator.requestAccess()
            context.open(AppPermission.accessibility.settingsURL.absoluteString)
            return true
        case Self.disabledKey:
            context.close()
            (NSApp.delegate as? AppDelegate)?.showSettings(pane: "clipboard")
            return true
        default:
            guard let entry = entry(for: item) else { return false }
            ClipboardService.shared.write(entry)
            context.close()
            if PasteSimulator.canPostEvents { PasteSimulator.pasteToFrontApp() }
            return true
        }
    }

    func actions(for item: SearchItem, context: ScopeActionContext) -> [LauncherAction] {
        guard let entry = entry(for: item) else { return [] }
        var actions: [LauncherAction] = []
        if PasteSimulator.canPostEvents {
            actions.append(LauncherAction(id: "copyClip", title: "Copy to Clipboard", symbol: "doc.on.doc", shortcut: "⌘↵") {
                ClipboardService.shared.write(entry)
                context.close()
            })
        }
        if entry.kind == .link {
            actions.append(LauncherAction(id: "openLink", title: "Open Link", symbol: "safari", shortcut: "⌘O") {
                context.open(entry.text.trimmingCharacters(in: .whitespacesAndNewlines))
            })
        }
        if !entry.filePaths.isEmpty {
            actions.append(LauncherAction(id: "revealClip", title: "Show in Finder", symbol: "folder", shortcut: "⌘O") {
                context.close()
                NSWorkspace.shared.activateFileViewerSelecting(entry.filePaths.map { URL(filePath: $0) })
            })
        }
        if entry.kind == .image, let url = ClipboardService.shared.imageURL(for: entry) {
            actions.append(LauncherAction(id: "openImage", title: "Open in Preview", symbol: "photo", shortcut: "⌘O") {
                context.close()
                NSWorkspace.shared.open(url)
            })
        }
        actions.append(LauncherAction(id: "pin", title: entry.isPinned ? "Unpin" : "Pin", symbol: entry.isPinned ? "pin.slash" : "pin", shortcut: "⇧⌘P") {
            ClipboardService.shared.setPinned(!entry.isPinned, id: entry.id)
            context.refresh()
        })
        actions.append(LauncherAction(id: "deleteClip", title: "Delete", symbol: "trash", shortcut: "⌃X") {
            ClipboardService.shared.delete(id: entry.id)
            context.refresh()
        })
        actions.append(LauncherAction(id: "clearClips", title: "Delete All Unpinned…", symbol: "trash.slash", shortcut: "⌃⇧X") {
            let alert = NSAlert()
            alert.messageText = "Delete all unpinned clipboard history?"
            alert.informativeText = "Pinned items are kept."
            alert.addButton(withTitle: "Delete All")
            alert.addButton(withTitle: "Cancel")
            NSApp.activate()
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            ClipboardService.shared.clear()
            context.refresh()
        })
        return actions
    }

    func detail(for item: SearchItem, context: ScopeActionContext) -> AnyView? {
        guard let entry = entry(for: item) else { return nil }
        return AnyView(ClipboardDetailView(entry: entry, imageURL: ClipboardService.shared.imageURL(for: entry), context: context))
    }

    private func entry(for item: SearchItem) -> ClipboardEntry? {
        ClipboardEntry.id(fromKey: item.stableKey).flatMap { entries[$0] }
    }

    private static func item(for entry: ClipboardEntry, now: Date) -> SearchItem {
        SearchItem(
            stableKey: entry.stableKey,
            title: entry.title,
            subtype: .systemCommand,
            target: .command(id: entry.stableKey),
            accessory: RelativeTime.short(entry.lastCopiedAt, now: now)
        )
    }
}

enum RelativeTime {
    static func short(_ date: Date, now: Date) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        switch seconds {
        case ..<60: return "now"
        case ..<3600: return "\(Int(seconds / 60))m"
        case ..<86_400: return "\(Int(seconds / 3600))h"
        case ..<(86_400 * 7): return "\(Int(seconds / 86_400))d"
        default: return date.formatted(.dateTime.month(.abbreviated).day())
        }
    }
}

/// Row icons for clipboard items: color swatches, image thumbnails, file icons, kind symbols.
@MainActor
final class ClipboardIcons {
    static let shared = ClipboardIcons()
    private var entries: [String: ClipboardEntry] = [:]

    /// Remembers only the entries currently listed, so deleted items and old text don't pile up.
    func show(_ shown: [ClipboardEntry]) {
        entries = Dictionary(shown.map { ($0.stableKey, $0) }, uniquingKeysWith: { first, _ in first })
    }

    func icon(for item: SearchItem) -> NSImage? {
        guard let entry = entries[item.stableKey] else { return nil }
        switch entry.kind {
        case .color:
            let color = NSColor(hex: entry.text.trimmingCharacters(in: .whitespacesAndNewlines)) ?? .gray
            return NSImage(size: NSSize(width: 22, height: 22), flipped: false) { rect in
                color.setFill()
                let path = NSBezierPath(roundedRect: rect.insetBy(dx: 3, dy: 3), xRadius: 4, yRadius: 4)
                path.fill()
                NSColor.separatorColor.setStroke()
                path.stroke()
                return true
            }
        case .image:
            // A small decoded thumbnail, not the full image, which can be tens of MB once drawn.
            guard let url = ClipboardService.shared.imageURL(for: entry),
                  let image = ClipboardImage.thumbnail(at: url, maxPixelSize: 64) else { return nil }
            return Self.thumbnail(NSImage(cgImage: image, size: .zero))
        case .file:
            return entry.filePaths.first.map { NSWorkspace.shared.icon(forFile: $0) }
        case .link:
            return Self.symbol("link")
        case .text:
            return Self.symbol("text.alignleft")
        }
    }

    private static func thumbnail(_ image: NSImage) -> NSImage {
        let side: CGFloat = 22
        return NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            let scale = min(side / max(image.size.width, 1), side / max(image.size.height, 1))
            let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
            let origin = NSPoint(x: (side - size.width) / 2, y: (side - size.height) / 2)
            image.draw(in: NSRect(origin: origin, size: size))
            return true
        }
    }

    private static func symbol(_ name: String) -> NSImage {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)) ?? NSImage()
        image.isTemplate = true
        return image
    }
}

struct ClipboardDetailView: View {
    let entry: ClipboardEntry
    let imageURL: URL?
    let context: ScopeActionContext

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            preview
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Divider()
            VStack(spacing: 4) {
                info("Source", entry.sourceName ?? "Unknown")
                info("Type", entry.kind.title)
                switch entry.kind {
                case .text, .link:
                    info("Characters", entry.text.count.formatted())
                    info("Words", entry.text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count.formatted())
                case .image:
                    info("Dimensions", "\(entry.imageWidth) × \(entry.imageHeight)")
                case .file:
                    info("Items", entry.filePaths.count.formatted())
                case .color:
                    EmptyView()
                }
                if entry.copyCount > 1 { info("Times copied", entry.copyCount.formatted()) }
                info("Last copied", entry.lastCopiedAt.formatted(date: .abbreviated, time: .shortened))
                if entry.copyCount > 1 { info("First copied", entry.firstCopiedAt.formatted(date: .abbreviated, time: .shortened)) }
            }
            .padding(12)
        }
    }

    @ViewBuilder
    private var preview: some View {
        switch entry.kind {
        case .image:
            if let imageURL, let image = NSImage(contentsOf: imageURL) {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(12)
            }
        case .color:
            VStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color(hex: entry.text.trimmingCharacters(in: .whitespacesAndNewlines), fallback: .gray))
                    .frame(height: 120)
                Text(entry.text.trimmingCharacters(in: .whitespacesAndNewlines))
                    .font(.system(size: 15, weight: .medium, design: .monospaced))
                    .textSelection(.enabled)
            }
            .padding(16)
        case .file:
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(entry.filePaths, id: \.self) { path in
                        HStack(spacing: 8) {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                                .resizable()
                                .frame(width: 28, height: 28)
                            VStack(alignment: .leading, spacing: 1) {
                                Text((path as NSString).lastPathComponent)
                                    .font(.system(size: 13, weight: .medium))
                                Text((path as NSString).deletingLastPathComponent)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                    }
                }
                .padding(14)
            }
            .scrollIndicators(.never)
        case .text, .link:
            ScrollView {
                Text(entry.text.count > 20_000 ? String(entry.text.prefix(20_000)) + "\n…" : entry.text)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
            }
            .scrollIndicators(.never)
        }
    }

    private func info(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .font(.system(size: 11))
    }
}
