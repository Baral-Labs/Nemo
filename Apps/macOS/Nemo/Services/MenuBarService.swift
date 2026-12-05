import AppKit
import ApplicationServices
import OSLog
import NemoCore

/// Reads and presses an app's menu bar items through Accessibility.
@MainActor
final class MenuBarService {
    static let shared = MenuBarService()

    private let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "MenuBar")
    private var cache: (pid: pid_t, items: [MenuItem], at: Date)?
    private var lastExternalApp: NSRunningApplication?
    private static let cacheLifetime: TimeInterval = 4

    private init() {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated {
                if let app, app.bundleIdentifier != AppIdentity.bundleIdentifier { MenuBarService.shared.lastExternalApp = app }
            }
        }
    }

    /// The app whose menus the scope searches: the frontmost app, or the last one before Nemo took focus.
    var targetApp: NSRunningApplication? {
        let front = NSWorkspace.shared.frontmostApplication
        if let front, front.bundleIdentifier != AppIdentity.bundleIdentifier { return front }
        if let last = lastExternalApp, !last.isTerminated { return last }
        return nil
    }

    func items(for app: NSRunningApplication) async -> [MenuItem] {
        let pid = app.processIdentifier
        if let cache, cache.pid == pid, Date().timeIntervalSince(cache.at) < Self.cacheLifetime { return cache.items }
        let started = Date()
        let items = await Task.detached(priority: .userInitiated) { MenuBarReader.read(pid: pid) }.value
        logger.debug("Read \(items.count) menu items from \(app.localizedName ?? "?", privacy: .public) in \(Date().timeIntervalSince(started), format: .fixed(precision: 2))s")
        cache = (pid, items, Date())
        return items
    }

    func invalidate() { cache = nil }

    /// Brings `app` forward and presses the item at `path` + `title`.
    func press(_ item: MenuItem, in app: NSRunningApplication) {
        invalidate()
        app.activate()
        let pid = app.processIdentifier
        let crumbs = item.path + [item.title]
        Task.detached(priority: .userInitiated) {
            try? await Task.sleep(for: .milliseconds(150))
            let pressed = MenuBarReader.press(pid: pid, crumbs: crumbs)
            if !pressed {
                await MainActor.run { HUD.show("Couldn't run “\(item.title)”") }
            }
        }
    }
}

/// Accessibility traversal; runs off the main thread.
enum MenuBarReader {
    private static let maxItems = 4000
    private static let maxDepth = 8

    static func read(pid: pid_t) -> [MenuItem] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1.5)
        guard let bar = element(app, kAXMenuBarAttribute) else { return [] }
        var result: [MenuItem] = []
        collect(bar, path: [], depth: 0, into: &result)
        return result
    }

    static func press(pid: pid_t, crumbs: [String]) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1.5)
        guard let bar = element(app, kAXMenuBarAttribute),
              let target = find(in: bar, crumbs: crumbs[...]) else { return false }
        return AXUIElementPerformAction(target, kAXPressAction as CFString) == .success
    }

    private static func collect(_ element: AXUIElement, path: [String], depth: Int, into result: inout [MenuItem]) {
        guard depth < maxDepth, result.count < maxItems else { return }
        for child in children(element) {
            let title = string(child, kAXTitleAttribute)
            if depth == 0, title == "Apple" { continue }
            let grandchildren = children(child)
            let childPath = title.isEmpty ? path : path + [title]
            if !grandchildren.isEmpty {
                collect(child, path: childPath, depth: depth + 1, into: &result)
                continue
            }
            guard !title.isEmpty, depth > 0 else { continue }
            let character = string(child, kAXMenuItemCmdCharAttribute)
            let modifiers = int(child, kAXMenuItemCmdModifiersAttribute) ?? 0
            let shortcut = MenuShortcut.format(
                character: character,
                modifiers: modifiers,
                glyph: int(child, kAXMenuItemCmdGlyphAttribute),
                virtualKey: int(child, kAXMenuItemCmdVirtualKeyAttribute)
            )
            let enabled = (value(child, kAXEnabledAttribute) as? Bool) ?? true
            result.append(MenuItem(path: path, title: title, shortcut: shortcut, isEnabled: enabled, order: result.count))
        }
    }

    /// Walks the same structure as `collect`, matching one crumb per titled level.
    private static func find(in element: AXUIElement, crumbs: ArraySlice<String>) -> AXUIElement? {
        guard let first = crumbs.first else { return nil }
        for child in children(element) {
            let title = string(child, kAXTitleAttribute)
            if title.isEmpty {
                if let found = find(in: child, crumbs: crumbs) { return found }
                continue
            }
            guard title == first else { continue }
            if crumbs.count == 1 { return child }
            if let found = find(in: child, crumbs: crumbs.dropFirst()) { return found }
        }
        return nil
    }

    private static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &ref) == .success else { return nil }
        return ref
    }

    private static func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let ref = value(element, attribute), CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        return (ref as! AXUIElement)
    }

    private static func children(_ element: AXUIElement) -> [AXUIElement] {
        (value(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String {
        ((value(element, attribute) as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func int(_ element: AXUIElement, _ attribute: String) -> Int? {
        (value(element, attribute) as? NSNumber)?.intValue
    }
}
