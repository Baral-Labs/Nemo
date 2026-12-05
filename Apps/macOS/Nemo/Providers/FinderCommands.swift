import AppKit
import ApplicationServices
import OSLog
import NemoCore

/// Context-aware commands that act on the front app: a browser's active tab, Finder's folder or selection,
/// or the document open in any other app. Folder commands fall back to Finder when the front app has no folder.
@MainActor
enum FinderCommands {
    private static let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "FrontContext")
    private static let finderBundleID = "com.apple.finder"
    private static let automationHint = "Allow Nemo to control it in System Settings → Privacy → Automation."

    static func run(_ command: SystemCommand) {
        // The launcher panel never activates Nemo, so this is still the user's app.
        let front = NSWorkspace.shared.frontmostApplication
        Task {
            switch command {
            case .finderCopyPath, .copyMarkdownLink:
                if let browser = BrowserDefinition.all.first(where: { $0.bundleIdentifier == front?.bundleIdentifier }),
                   !Preferences.browserEnabled(browser.id) {
                    HUD.show("Enable \(browser.name) in Nemo Settings › Web › Browser Access", symbol: "lock.shield", duration: 4)
                    return
                }
                guard let context = await frontContext(for: front) else {
                    HUD.show("Couldn't read the front app. \(automationHint)", symbol: "exclamationmark.triangle.fill", duration: 4)
                    return
                }
                copy(command == .copyMarkdownLink ? context.markdownLink : context.copyText,
                     message: command == .copyMarkdownLink ? "Copied Markdown link" : "Copied \(context.summary)")
            default:
                let fromFront = await frontContext(for: front)?.workingFolder(isDirectory: isDirectory)
                let folder: String
                if let fromFront {
                    folder = fromFront
                } else if let finder = await finderContext() {
                    folder = finder.workingFolder(isDirectory: isDirectory)
                } else {
                    HUD.show("Couldn't read Finder. \(automationHint)", symbol: "exclamationmark.triangle.fill", duration: 4)
                    return
                }
                perform(command, in: folder)
            }
        }
    }

    /// Resolves what the front app is showing; falls back to Finder for apps without a document.
    static func frontContext(for app: NSRunningApplication?) async -> FrontContext? {
        if let app, app.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            let bundleID = app.bundleIdentifier ?? ""
            if bundleID != finderBundleID {
                if let browser = BrowserDefinition.all.first(where: { $0.bundleIdentifier == bundleID }) {
                    guard Preferences.browserEnabled(browser.id) else { return nil }
                    if let tab = await activeTab(in: browser) {
                        return .browser(url: tab.url, title: tab.title)
                    }
                }
                if let path = documentPath(of: app) {
                    return .document(path: path)
                }
            }
        }
        return await finderContext().map(FrontContext.finder)
    }

    private static func activeTab(in browser: BrowserDefinition) async -> (url: String, title: String)? {
        guard Preferences.browserEnabled(browser.id), let script = BrowserTabScript.activeTabScript(for: browser) else { return nil }
        switch await AppleScriptRunner.run(script, timeout: 3) {
        case .success(let output):
            guard Preferences.browserEnabled(browser.id) else { return nil }
            return BrowserTabScript.parseActiveTab(output)
        case .failure(let message):
            logger.error("\(browser.name, privacy: .public) tab script failed: \(message, privacy: .public)")
            return nil
        }
    }

    /// The file open in the app's focused (or main) window, via Accessibility.
    private static func documentPath(of app: NSRunningApplication) -> String? {
        guard PasteSimulator.canReadAccessibility else { return nil }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        for attribute in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            var window: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, attribute as CFString, &window) == .success,
                  let window, CFGetTypeID(window) == AXUIElementGetTypeID() else { continue }
            var document: CFTypeRef?
            if AXUIElementCopyAttributeValue(window as! AXUIElement, kAXDocumentAttribute as CFString, &document) == .success,
               let value = document as? String,
               let path = FrontContext.documentPath(fromAXDocument: value),
               FileManager.default.fileExists(atPath: path) {
                return path
            }
        }
        return nil
    }

    static func finderContext() async -> FinderContext? {
        switch await AppleScriptRunner.run(FinderContext.script, timeout: 4) {
        case .success(let output):
            return FinderContext(scriptOutput: output)
        case .failure(let message):
            logger.error("Finder script failed: \(message, privacy: .public)")
            return nil
        }
    }

    private static func perform(_ command: SystemCommand, in folder: String) {
        switch command {
        case .finderTerminal:
            TerminalLauncher.open(folder)
        case .finderEditor:
            if !TerminalLauncher.openInEditor(folder) {
                HUD.show("No supported code editor installed", symbol: "exclamationmark.triangle.fill")
            }
        case .finderNewFile:
            createFile(in: folder)
        default:
            break
        }
    }

    private static func copy(_ text: String, message: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        HUD.show(message)
    }

    private static func createFile(in folder: String) {
        let existing = Set((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [])
        let name = FinderContext.untitledFileName(in: existing)
        let url = URL(filePath: folder).appending(path: name)
        guard FileManager.default.createFile(atPath: url.path(percentEncoded: false), contents: Data()) else {
            HUD.show("Couldn't create a file in \(abbreviate(folder))", symbol: "exclamationmark.triangle.fill")
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
        HUD.show("Created \(name)")
    }

    private static func isDirectory(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    private static func abbreviate(_ path: String) -> String {
        (path as NSString).abbreviatingWithTildeInPath
    }
}
