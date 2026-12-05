import AppKit
import OSLog
import SwiftUI
import NemoCore

/// Screenshot search scope (`ss`): finds screenshots by the text in them. ↵ opens the image, ⌘Y quick looks it.
@MainActor
final class ScreenshotScopeProvider: ScopeProvider {
    let scope = SearchScope.screenshots

    private var hits: [String: ScreenshotSearchHit] = [:]
    private static let disabledKey = "screenshots.disabled"
    private static let emptyKey = "screenshots.empty"
    private static let displayLimit = 30
    private let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "Screenshots")

    func search(_ query: String) async -> [ResultSection] {
        guard Preferences.scopeEnabled(scope) else {
            return [ResultSection("Screenshots", items: [SearchItem(
                stableKey: Self.disabledKey,
                title: "Screenshot search is off",
                subtitle: "Turn it on in Settings › Screenshots",
                subtype: .systemCommand,
                target: .command(id: Self.disabledKey),
                symbolName: "pause.circle"
            )])]
        }
        let indexer = ScreenshotIndexer.shared
        guard let store = indexer.store else {
            return [ResultSection("Screenshots", items: [SearchItem(
                stableKey: "screenshots.unavailable",
                title: "The screenshot index couldn't be opened",
                subtitle: "Check the log for details",
                subtype: .systemCommand,
                target: .command(id: "screenshots.unavailable"),
                symbolName: "exclamationmark.triangle"
            )])]
        }
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let found: [ScreenshotSearchHit]
        do {
            found = try store.search(text, limit: Self.displayLimit)
        } catch {
            logger.error("Searching screenshots failed: \(String(describing: error), privacy: .public)")
            found = []
        }
        // Skip images that were deleted since the last scan.
        let present = found.filter { FileManager.default.fileExists(atPath: $0.screenshot.path) }
        hits = Dictionary(present.map { (ScreenshotThumbnails.stableKey(path: $0.screenshot.path), $0) }, uniquingKeysWith: { first, _ in first })
        await ScreenshotThumbnails.shared.prepare(present.map(\.screenshot.path))
        if Task.isCancelled { return [] }

        let status = Self.status(indexer)
        if present.isEmpty {
            return [ResultSection(status ?? "Screenshots", items: [Self.emptyItem(text: text, indexer: indexer)])]
        }
        let now = Date.now
        let items = present.map { Self.item(for: $0, now: now) }
        return [ResultSection(status ?? (text.isEmpty ? "Recent" : "Screenshots"), items: items)]
    }

    func primaryActionTitle(for item: SearchItem) -> String? {
        switch item.stableKey {
        case Self.disabledKey: "Open Settings"
        case Self.emptyKey: indexerIsUnreadable ? "Open Settings" : nil
        default: hit(for: item) == nil ? nil : "Open Image"
        }
    }

    func activate(_ item: SearchItem, context: ScopeActionContext) -> Bool {
        switch item.stableKey {
        case Self.disabledKey, Self.emptyKey:
            context.close()
            (NSApp.delegate as? AppDelegate)?.showSettings(pane: SettingsPane.screenshots.rawValue)
            return true
        default:
            return false
        }
    }

    func actions(for item: SearchItem, context: ScopeActionContext) -> [LauncherAction] {
        guard let hit = hit(for: item) else { return [] }
        let path = hit.screenshot.path
        var actions: [LauncherAction] = []
        if !hit.screenshot.text.isEmpty {
            actions.append(LauncherAction(id: "copyScreenshotText", title: "Copy Text", symbol: "doc.on.doc", shortcut: "⇧⌘T") {
                context.copyWithHUD(hit.screenshot.text)
            })
        }
        actions.append(LauncherAction(id: "copyScreenshotImage", title: "Copy Image", symbol: "photo.on.rectangle", shortcut: "⇧⌘I") {
            guard let image = NSImage(contentsOfFile: path) else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([image])
            context.close()
            HUD.show("Copied image")
        })
        return actions
    }

    func detail(for item: SearchItem, context: ScopeActionContext) -> AnyView? {
        guard let hit = hit(for: item) else { return nil }
        return AnyView(ScreenshotDetailView(hit: hit))
    }

    private var indexerIsUnreadable: Bool { ScreenshotIndexer.shared.phase == .unreadable }

    private func hit(for item: SearchItem) -> ScreenshotSearchHit? { hits[item.stableKey] }

    private static func status(_ indexer: ScreenshotIndexer) -> String? {
        switch indexer.phase {
        case .indexing(let done, let total): "Indexing \(done)/\(total)…"
        case .scanning: "Looking for new screenshots…"
        default: nil
        }
    }

    private static func emptyItem(text: String, indexer: ScreenshotIndexer) -> SearchItem {
        let title: String
        var subtitle: String?
        if indexer.phase == .unreadable {
            title = "Can't read the screenshots folder"
            subtitle = "Check the folder and its access in Settings › Screenshots"
        } else if indexer.isBusy {
            title = "Reading screenshots…"
            subtitle = "Results appear as they are indexed"
        } else if indexer.indexedCount == 0 {
            title = "No screenshots indexed yet"
            subtitle = "Watching \(indexer.folder.lastPathComponent)"
        } else {
            title = text.isEmpty ? "No screenshots" : "No screenshots contain “\(text)”"
        }
        return SearchItem(stableKey: emptyKey, title: title, subtitle: subtitle, subtype: .systemCommand,
                          target: .command(id: emptyKey), symbolName: "photo.on.rectangle")
    }

    private static func item(for hit: ScreenshotSearchHit, now: Date) -> SearchItem {
        let shot = hit.screenshot
        return SearchItem(
            stableKey: ScreenshotThumbnails.stableKey(path: shot.path),
            title: shot.name,
            subtitle: hit.snippet.isEmpty ? nil : hit.snippet,
            subtype: .file,
            target: .file(path: shot.path),
            accessory: RelativeTime.short(shot.file.modified, now: now)
        )
    }
}

private struct ScreenshotDetailView: View {
    let hit: ScreenshotSearchHit
    @State private var image: NSImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                if let image {
                    Image(nsImage: image).resizable().scaledToFit()
                } else {
                    Color.clear
                }
            }
            .frame(maxWidth: .infinity, maxHeight: 220)
            .padding(12)
            Divider()
            ScrollView {
                Text(hit.screenshot.text.isEmpty ? "No text found in this image." : hit.screenshot.text)
                    .foregroundStyle(hit.screenshot.text.isEmpty ? .secondary : .primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
        }
        .task(id: hit.screenshot.path) {
            let path = hit.screenshot.path
            image = nil
            let cg = await Task.detached(priority: .userInitiated) { ClipboardImage.thumbnail(at: URL(filePath: path), maxPixelSize: 900) }.value
            if !Task.isCancelled, let cg { image = NSImage(cgImage: cg, size: .zero) }
        }
    }
}
