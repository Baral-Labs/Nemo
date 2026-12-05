import AppKit
import SwiftUI

/// Neutral translucent glass that follows the system light/dark appearance (or the user's override), like Raycast.
enum LauncherTheme {
    static let cornerRadius: CGFloat = 16
    /// `nil` follows the system appearance.
    @MainActor static var appearance: NSAppearance? {
        switch Preferences.appearance {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
    static let accentNS = NSColor.controlAccentColor
    static let accent = Color(nsColor: accentNS)
    /// Light wash over the blur so text stays legible on busy wallpapers.
    static let glassTint = dynamic(light: NSColor(white: 1, alpha: 0.35), dark: NSColor(white: 0.08, alpha: 0.38))
    static let selection = Color(nsColor: dynamic(light: NSColor(white: 0, alpha: 0.09), dark: NSColor(white: 1, alpha: 0.11)))
    static let subtleFill = Color(nsColor: dynamic(light: NSColor(white: 0, alpha: 0.035), dark: NSColor(white: 1, alpha: 0.05)))
    static let chrome = Color(nsColor: dynamic(light: NSColor(white: 1, alpha: 0.25), dark: NSColor(white: 0, alpha: 0.18)))
    static let hudFill = Color(nsColor: dynamic(light: NSColor(white: 0.97, alpha: 0.95), dark: NSColor(white: 0.14, alpha: 0.95)))
    static let rim = Color(nsColor: dynamic(light: NSColor(white: 0, alpha: 0.10), dark: NSColor(white: 1, alpha: 0.14)))

    private static func dynamic(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        }
    }

    /// Specular sheen and hairline rim drawn over the glass for a glossy finish.
    struct Gloss: View {
        var body: some View {
            ZStack {
                LinearGradient(
                    stops: [
                        .init(color: .white.opacity(0.10), location: 0),
                        .init(color: .white.opacity(0.03), location: 0.12),
                        .init(color: .clear, location: 0.35),
                    ],
                    startPoint: .top, endPoint: .bottom
                )
                if #unavailable(macOS 26.0) {
                    // Liquid Glass draws its own specular edge.
                    RoundedRectangle(cornerRadius: LauncherTheme.cornerRadius, style: .continuous)
                        .strokeBorder(LauncherTheme.rim, lineWidth: 1)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: LauncherTheme.cornerRadius, style: .continuous))
            .allowsHitTesting(false)
        }
    }

    /// The launcher's backdrop: Liquid Glass on macOS 26+, otherwise a vibrant blur clipped by a mask image,
    /// so corners stay transparent and the window shadow follows the rounded shape.
    @MainActor
    static func makeBackground(containing content: NSView) -> NSView {
        if #available(macOS 26.0, *) { return makeLiquidGlass(containing: content) }
        // NSVisualEffectView + maskImage gives a truly rounded window (and shadow) before Liquid Glass.
        let effect = NSVisualEffectView()
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.maskImage = roundedMask(radius: cornerRadius)
        let tint = TintView()
        for view in [tint, content] {
            view.translatesAutoresizingMaskIntoConstraints = false
            effect.addSubview(view)
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
                view.topAnchor.constraint(equalTo: effect.topAnchor),
                view.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
            ])
        }
        return effect
    }

    /// Liquid Glass inside a clear, corner-clipped container so the borderless panel has no square backing.
    @available(macOS 26.0, *)
    @MainActor
    private static func makeLiquidGlass(containing content: NSView) -> NSView {
        let container = NSView()
        container.wantsLayer = true
        container.layer?.backgroundColor = .clear
        container.layer?.cornerRadius = cornerRadius
        container.layer?.cornerCurve = .continuous
        container.layer?.masksToBounds = true

        let glass = NSGlassEffectView()
        glass.style = .regular
        glass.cornerRadius = cornerRadius
        glass.contentView = content
        glass.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(glass)
        NSLayoutConstraint.activate([
            glass.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            glass.topAnchor.constraint(equalTo: container.topAnchor),
            glass.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        return container
    }

    private static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

/// Fills with the glass tint, re-resolving it when the light/dark appearance changes.
private final class TintView: NSView {
    override var wantsUpdateLayer: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = LauncherTheme.glassTint.cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}
