import CoreGraphics

/// Where the launcher window goes on a screen. Coordinates are bottom-left based (AppKit), and saved
/// positions are offsets from the screen's visible frame so they survive Dock and menu bar changes.
public enum LauncherPlacement {
    /// Fraction of the visible height between its top edge and the launcher's top edge.
    public static let defaultTopInset = 0.18

    /// Centered horizontally, in the upper part of `visible`.
    public static func defaultOrigin(size: CGSize, in visible: CGRect) -> CGPoint {
        CGPoint(
            x: visible.midX - size.width / 2,
            y: visible.maxY - visible.height * defaultTopInset - size.height
        )
    }

    /// The saved position for this screen, kept fully on screen, or the default when there is none.
    public static func origin(savedOffset: CGPoint?, size: CGSize, in visible: CGRect) -> CGPoint {
        guard let savedOffset else { return defaultOrigin(size: size, in: visible) }
        let origin = CGPoint(x: visible.minX + savedOffset.x, y: visible.minY + savedOffset.y)
        return clamp(origin, size: size, in: visible)
    }

    /// Offset to save for a window at `origin` on a screen with `visible` frame.
    public static func offset(of origin: CGPoint, in visible: CGRect) -> CGPoint {
        CGPoint(x: origin.x - visible.minX, y: origin.y - visible.minY)
    }

    /// Moves `origin` so a window of `size` lies inside `visible` (pinned to the top-left if it can't fit).
    public static func clamp(_ origin: CGPoint, size: CGSize, in visible: CGRect) -> CGPoint {
        let x = min(max(origin.x, visible.minX), max(visible.maxX - size.width, visible.minX))
        let y = max(min(origin.y, visible.maxY - size.height), min(visible.minY, visible.maxY - size.height))
        return CGPoint(x: x, y: y)
    }
}
