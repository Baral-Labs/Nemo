import AppKit
import OSLog
import NemoCore

/// Watches the general pasteboard and records copies into `ClipboardStore`.
@MainActor
final class ClipboardService {
    static let shared = ClipboardService()

    private(set) var store: ClipboardStore?
    private var timer: Timer?
    private var lastChangeCount = NSPasteboard.general.changeCount
    /// Change count of a write made by Nemo itself, which isn't recorded again.
    private var ownChangeCount: Int?
    private var pauseCount = 0
    private var cache: [ClipboardEntry]?
    private var lastPrune = Date.distantPast
    private let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "Clipboard")

    private init() {
        do {
            store = try ClipboardStore(directory: AppPaths.supportDirectory.appending(path: "Clipboard"))
        } catch {
            logger.error("Opening clipboard history failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// Starts or stops polling to match the preference.
    func updateMonitoring() {
        if Preferences.clipboardHistory {
            guard timer == nil else { return }
            lastChangeCount = NSPasteboard.general.changeCount
            let timer = Timer(timeInterval: 0.5, repeats: true) { _ in
                MainActor.assumeIsolated { ClipboardService.shared.poll() }
            }
            timer.tolerance = 0.2
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
            prune()
        } else {
            timer?.invalidate()
            timer = nil
        }
    }

    // MARK: Reading history

    func entries() -> [ClipboardEntry] {
        if let cache { return cache }
        let loaded = (try? store?.entries()) ?? []
        cache = loaded
        return loaded
    }

    func imageURL(for entry: ClipboardEntry) -> URL? { store?.imageURL(for: entry) }

    func setPinned(_ pinned: Bool, id: Int64) {
        try? store?.setPinned(pinned, id: id)
        cache = nil
    }

    func delete(id: Int64) {
        try? store?.delete(id: id)
        cache = nil
    }

    func clear() {
        try? store?.clear(keepPinned: true)
        cache = nil
    }

    // MARK: Writing back

    /// Puts `entry` back on the pasteboard and moves it to the top of the history.
    func write(_ entry: ClipboardEntry) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        switch entry.kind {
        case .text, .link, .color:
            pasteboard.setString(entry.text, forType: .string)
        case .file:
            pasteboard.writeObjects(entry.filePaths.map { URL(filePath: $0) as NSURL })
        case .image:
            if let url = imageURL(for: entry), let image = NSImage(contentsOf: url) {
                pasteboard.writeObjects([image])
            }
        }
        ownChangeCount = pasteboard.changeCount
        lastChangeCount = pasteboard.changeCount
        try? store?.touch(id: entry.id)
        cache = nil
    }

    /// Runs `body` without recording the pasteboard changes it makes (AI commands borrow the
    /// pasteboard to read a selection or paste an answer, then restore it).
    func withoutRecording<T>(_ body: () async throws -> T) async rethrows -> T {
        pauseCount += 1
        defer {
            pauseCount -= 1
            lastChangeCount = NSPasteboard.general.changeCount
        }
        return try await body()
    }

    // MARK: Polling

    private func poll() {
        let pasteboard = NSPasteboard.general
        let changeCount = pasteboard.changeCount
        guard pauseCount == 0, changeCount != lastChangeCount else { return }
        lastChangeCount = changeCount
        guard changeCount != ownChangeCount, store != nil else { return }

        let types = pasteboard.types?.map(\.rawValue) ?? []
        let sourceID = pasteboard.string(forType: NSPasteboard.PasteboardType("org.nspasteboard.source"))
        let front = NSWorkspace.shared.frontmostApplication
        let bundleID = sourceID ?? front?.bundleIdentifier
        guard !ClipboardRules.shouldSkip(types: types, sourceBundleID: bundleID, excludedApps: Set(Preferences.clipboardExcludedApps)) else {
            logger.debug("Skipped private or excluded clipboard change")
            return
        }
        let sourceName = bundleID.flatMap(Self.appName(bundleID:)) ?? front?.localizedName
        if let capture = Self.capture(from: pasteboard, bundleID: bundleID, sourceName: sourceName) {
            save(capture)
        } else if let raw = Self.imageData(from: pasteboard) {
            // Decoding and PNG-encoding a large image can take a while, so it happens off the main thread.
            let date = Date.now
            Task.detached(priority: .utility) {
                guard let png = Self.png(fromImageData: raw) else { return }
                let capture = ClipboardCapture(kind: .image, imageData: png.data, imageWidth: png.width, imageHeight: png.height,
                                               sourceBundleID: bundleID, sourceName: sourceName, date: date)
                await MainActor.run { ClipboardService.shared.save(capture) }
            }
        }
    }

    private func save(_ capture: ClipboardCapture) {
        guard let store else { return }
        do {
            try store.add(capture)
            cache = nil
            if Date.now.timeIntervalSince(lastPrune) > 3600 { prune() }
        } catch {
            logger.error("Saving clipboard item failed: \(String(describing: error), privacy: .public)")
        }
    }

    private func prune() {
        lastPrune = .now
        try? store?.prune(maxEntries: Preferences.clipboardMaxEntries, maxAge: Preferences.clipboardRetention)
        cache = nil
    }

    private static func capture(from pasteboard: NSPasteboard, bundleID: String?, sourceName: String?) -> ClipboardCapture? {
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            let paths = urls.map { $0.path(percentEncoded: false) }
            return ClipboardCapture(kind: .file, text: paths.joined(separator: "\n"), sourceBundleID: bundleID, sourceName: sourceName)
        }
        if let text = pasteboard.string(forType: .string) {
            return ClipboardCapture.text(text, sourceBundleID: bundleID, sourceName: sourceName)
        }
        return nil
    }

    /// Raw image bytes on the pasteboard, best type first; decoding happens later, off the main thread.
    private static func imageData(from pasteboard: NSPasteboard) -> Data? {
        let types = (ClipboardImage.pasteboardTypes + NSImage.imageTypes).map { NSPasteboard.PasteboardType($0) }
        guard let type = pasteboard.availableType(from: types) else { return nil }
        return pasteboard.data(forType: type)
    }

    /// PNG for any image data: ImageIO for common formats, AppKit to rasterize the rest (PDF, EPS…).
    /// The `NSImage` stays local to the calling thread.
    nonisolated private static func png(fromImageData data: Data) -> (data: Data, width: Int, height: Int)? {
        if let png = ClipboardImage.png(from: data) { return png }
        return NSImage(data: data)?.tiffRepresentation.flatMap(ClipboardImage.png(from:))
    }

    static func appName(bundleID: String) -> String? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        return FileManager.default.displayName(atPath: url.path(percentEncoded: false)).replacingOccurrences(of: ".app", with: "")
    }
}

/// Synthesizes ⌘V into the frontmost app, which needs Accessibility access.
enum PasteSimulator {
    static var usesSplitAppControlPermission: Bool {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        // Developer betas exposed this split under the 26.3 label before the shipping 27.3 label.
        return version.majorVersion > 27
            || (version.majorVersion == 27 && version.minorVersion >= 3)
            || (version.majorVersion == 26 && version.minorVersion >= 3)
    }

    /// Whether synthesized keystrokes (⌘V) are allowed via either Accessibility or PostEvent access.
    static var canPostEvents: Bool { AXIsProcessTrusted() || CGPreflightPostEventAccess() }
    /// Whether Nemo has global System & App Protection Override (macOS 26.3/27.3+) or Accessibility access
    /// (`TCCServiceAccessibility`), which is required for `AXUIElement` app/window/menu inspection.
    static var canControlApps: Bool { AXIsProcessTrusted() }
    static var canControlProfileWindows: Bool { canControlApps }
    static var profileControlPermissionName: String {
        usesSplitAppControlPermission ? "System & App Protection Override" : "Accessibility"
    }

    /// Whether the Accessibility API can read another app's focus, selection, menus, and windows.
    static var canReadAccessibility: Bool { AXIsProcessTrusted() }

    /// Shows the system prompts that register Nemo in System & App Protection Override / Accessibility.
    static func requestAccess() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        if !CGPreflightPostEventAccess() { _ = CGRequestPostEventAccess() }
    }

    /// Prompts macOS to register Nemo for app control if not already granted.
    static func requestAppControlAccess() {
        if !AXIsProcessTrusted() {
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        }
        if !CGPreflightPostEventAccess() { _ = CGRequestPostEventAccess() }
    }

    static func pasteToFrontApp() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            let source = CGEventSource(stateID: .combinedSessionState)
            let keyV: CGKeyCode = 9
            let down = CGEvent(keyboardEventSource: source, virtualKey: keyV, keyDown: true)
            let up = CGEvent(keyboardEventSource: source, virtualKey: keyV, keyDown: false)
            down?.flags = .maskCommand
            up?.flags = .maskCommand
            down?.post(tap: .cghidEventTap)
            up?.post(tap: .cghidEventTap)
        }
    }
}
