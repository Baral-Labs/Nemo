import AppKit
import NemoCore

/// Borderless floating panel that can take keyboard focus without activating the app.
final class LauncherPanel: NSPanel {
    static let size = NSSize(width: 750, height: 474)

    init() {
        super.init(
            contentRect: NSRect(origin: .zero, size: Self.size),
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        isFloatingPanel = true
        hidesOnDeactivate = false
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        animationBehavior = .utilityWindow
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// The screen under the mouse pointer, at the position the user last dragged the launcher to there
    /// (when remembered), otherwise in its upper third.
    func positionOnActiveScreen() {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main else { return }
        let saved = Preferences.rememberLauncherPosition ? LauncherPositionStore.offset(for: screen) : nil
        let origin = LauncherPlacement.origin(savedOffset: saved, size: Self.size, in: screen.visibleFrame)
        setFrame(NSRect(origin: origin, size: Self.size), display: false)
    }

    /// Remembers the current position for the screen the panel is on.
    func savePosition() {
        guard let screen else { return }
        LauncherPositionStore.save(LauncherPlacement.offset(of: frame.origin, in: screen.visibleFrame), for: screen)
    }
}

/// Per-display launcher positions, stored as offsets from each screen's visible frame.
enum LauncherPositionStore {
    private static let key = "launcherPositions"

    private static func id(of screen: NSScreen) -> String {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.stringValue ?? screen.localizedName
    }

    static func offset(for screen: NSScreen) -> CGPoint? {
        guard let all = UserDefaults.standard.dictionary(forKey: key) as? [String: [Double]],
              let pair = all[id(of: screen)], pair.count == 2 else { return nil }
        return CGPoint(x: pair[0], y: pair[1])
    }

    static func save(_ offset: CGPoint, for screen: NSScreen) {
        var all = UserDefaults.standard.dictionary(forKey: key) as? [String: [Double]] ?? [:]
        all[id(of: screen)] = [offset.x, offset.y]
        UserDefaults.standard.set(all, forKey: key)
    }

    static var hasSavedPositions: Bool {
        !(UserDefaults.standard.dictionary(forKey: key)?.isEmpty ?? true)
    }

    static func reset() {
        UserDefaults.standard.removeObject(forKey: key)
    }
}
