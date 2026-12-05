import AppKit
import NemoCore

/// Resolves and caches icons for search items.
@MainActor
final class IconCache {
    static let shared = IconCache()

    private let cache = NSCache<NSString, NSImage>()
    /// Browser icons are kept apart so they can be dropped when favicons load.
    private let browserCache = NSCache<NSString, NSImage>()

    private init() {
        // Bounded so long sessions over many files, clipboard images and pages don't keep every icon.
        cache.countLimit = 600
        browserCache.countLimit = 300
    }
    private static let systemSettingsPath = "/System/Applications/System Settings.app"

    func icon(for item: SearchItem) -> NSImage {
        let key = item.stableKey as NSString
        let cache = item.source == .browser ? browserCache : cache
        if let cached = cache.object(forKey: key) { return cached }
        let image = resolve(item)
        cache.setObject(image, forKey: key)
        return image
    }

    func invalidateBrowserIcons() {
        browserCache.removeAllObjects()
    }

    static func emojiImage(_ emoji: String) -> NSImage {
        NSImage(size: NSSize(width: 64, height: 64), flipped: false) { rect in
            let text = emoji as NSString
            let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 50)]
            let textSize = text.size(withAttributes: attributes)
            text.draw(at: NSPoint(x: rect.midX - textSize.width / 2, y: rect.midY - textSize.height / 2), withAttributes: attributes)
            return true
        }
    }

    private static func scriptIcon(_ command: ScriptCommand?) -> NSImage {
        switch command?.icon {
        case .emoji(let emoji):
            return emojiImage(emoji)
        case .file(let path):
            if let image = NSImage(contentsOfFile: path) { return image }
        case .remote, nil:
            break
        }
        return NSImage(systemSymbolName: "terminal", accessibilityDescription: nil) ?? NSImage()
    }

    private func resolve(_ item: SearchItem) -> NSImage {
        if item.stableKey.hasPrefix(ClipboardEntry.keyPrefix), let icon = ClipboardIcons.shared.icon(for: item) { return icon }
        if let thumbnail = ScreenshotThumbnails.shared.cached(forKey: item.stableKey) { return thumbnail }
        if item.stableKey.hasPrefix(EmojiScopeProvider.keyPrefix) {
            return Self.emojiImage(String(item.stableKey.dropFirst(EmojiScopeProvider.keyPrefix.count)))
        }
        if let name = item.symbolName { return symbol(name) }
        if item.stableKey.hasPrefix("menu:"), let icon = Self.menuAppIcon(item.stableKey) { return icon }
        if item.subtype == .event || item.subtype == .reminder {
            return AgendaColors.shared.icon(for: item)
        }
        if item.subtype == .contact, item.stableKey.hasPrefix("contact:") {
            return ContactAvatars.shared.image(id: String(item.stableKey.dropFirst("contact:".count)))
        }
        if item.source == .browser, let icon = BrowserDataStore.shared.icon(for: item) {
            return icon
        }
        switch item.target {
        case .application(let path), .file(let path):
            return NSWorkspace.shared.icon(forFile: path)
        case .url(let url) where url.hasPrefix("x-apple.systempreferences:"):
            return NSWorkspace.shared.icon(forFile: Self.systemSettingsPath)
        case .url:
            return symbol("globe")
        case .command(let id) where id.hasPrefix(ShortcutCatalog.keyPrefix):
            return NSWorkspace.shared.icon(forFile: "/System/Applications/Shortcuts.app")
        case .command(let id) where id.hasPrefix(ScriptCommand.keyPrefix):
            return Self.scriptIcon(ScriptCommandStore.shared.command(id: String(id.dropFirst(ScriptCommand.keyPrefix.count))))
        case .command(let id):
            if let command = SystemCommand(rawValue: id) {
                if command == .openSettings || command == .quit {
                    return NSApp.applicationIconImage
                }
                return symbol(command.symbolName)
            }
            return symbol("command")
        case .scope:
            return symbol("magnifyingglass")
        }
    }

    /// Menu item keys are "menu:<bundle id>:<path>"; show the owning app's icon.
    private static func menuAppIcon(_ key: String) -> NSImage? {
        let bundleID = key.dropFirst("menu:".count).prefix { $0 != ":" }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: String(bundleID)) else { return nil }
        return NSWorkspace.shared.icon(forFile: url.path(percentEncoded: false))
    }

    private func symbol(_ name: String) -> NSImage {
        let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(config) ?? NSImage()
        image.isTemplate = true
        return image
    }
}

extension SystemCommand {
    var symbolName: String {
        switch self {
        case .sleep: "moon.zzz"
        case .lockScreen: "lock"
        case .restart: "arrow.clockwise"
        case .shutDown: "power"
        case .logOut: "rectangle.portrait.and.arrow.right"
        case .emptyTrash: "trash"
        case .toggleDarkMode: "circle.lefthalf.filled"
        case .toggleWiFi: "wifi"
        case .toggleBluetooth: "dot.radiowaves.left.and.right"
        case .toggleHiddenFiles: "eye"
        case .toggleFocus: "moon"
        case .finderTerminal: "apple.terminal"
        case .finderEditor: "chevron.left.forwardslash.chevron.right"
        case .finderCopyPath: "doc.on.doc"
        case .finderNewFile: "doc.badge.plus"
        case .copyMarkdownLink: "link"
        case .pickColor: "eyedropper"
        case .captureText: "text.viewfinder"
        case .aiChat: "bubble.left.and.text.bubble.right"
        case .openSettings: "gearshape"
        case .quit: "xmark.circle"
        }
    }
}
