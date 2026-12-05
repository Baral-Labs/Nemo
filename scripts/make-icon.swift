// Generates the Nemo app icon PNGs.
// Usage: swift scripts/make-icon.swift Apps/macOS/Nemo/Resources/Assets.xcassets/AppIcon.appiconset
import AppKit
import CoreGraphics

let output = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? ".")
let space = CGColorSpace(name: CGColorSpace.displayP3)!

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [
        CGFloat((hex >> 16) & 0xFF) / 255, CGFloat((hex >> 8) & 0xFF) / 255, CGFloat(hex & 0xFF) / 255, alpha,
    ])!
}

func gradient(_ stops: [(UInt32, CGFloat, CGFloat)]) -> CGGradient {
    CGGradient(colorsSpace: space, colors: stops.map { color($0.0, $0.1) } as CFArray, locations: stops.map(\.2))!
}

/// A 4-point sparkle centred at `c`.
func sparkle(_ c: CGPoint, _ r: CGFloat, waist: CGFloat = 0.22) -> CGPath {
    let p = CGMutablePath()
    let w = r * waist
    p.move(to: CGPoint(x: c.x, y: c.y + r))
    p.addQuadCurve(to: CGPoint(x: c.x + r, y: c.y), control: CGPoint(x: c.x + w, y: c.y + w))
    p.addQuadCurve(to: CGPoint(x: c.x, y: c.y - r), control: CGPoint(x: c.x + w, y: c.y - w))
    p.addQuadCurve(to: CGPoint(x: c.x - r, y: c.y), control: CGPoint(x: c.x - w, y: c.y - w))
    p.addQuadCurve(to: CGPoint(x: c.x, y: c.y + r), control: CGPoint(x: c.x - w, y: c.y + w))
    p.closeSubpath()
    return p
}

func render(_ px: Int) -> Data {
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let s = CGFloat(px) / 1024
    ctx.scaleBy(x: s, y: s)

    // macOS icon grid: 824pt rounded square centred in 1024, with a soft drop shadow.
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x000000, 0.35))
    ctx.addPath(shape); ctx.setFillColor(color(0x1B1446)); ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(shape); ctx.clip()
    ctx.drawLinearGradient(gradient([(0x2A1B7A, 1, 0), (0x5B2BD6, 1, 0.55), (0x9B3FE6, 1, 1)]),
                           start: CGPoint(x: 200, y: 100), end: CGPoint(x: 824, y: 924), options: [])
    // Warm glow behind the lens.
    ctx.drawRadialGradient(gradient([(0xFF9F5A, 0.55, 0), (0xFF6FB0, 0.18, 0.5), (0xFF6FB0, 0, 1)]),
                           startCenter: CGPoint(x: 460, y: 570), startRadius: 0,
                           endCenter: CGPoint(x: 460, y: 570), endRadius: 420, options: [])
    // Glassy top sheen.
    ctx.drawLinearGradient(gradient([(0xFFFFFF, 0.28, 0), (0xFFFFFF, 0.06, 0.45), (0xFFFFFF, 0, 0.5)]),
                           start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    ctx.restoreGState()

    // Inner rim.
    ctx.addPath(CGPath(roundedRect: tile.insetBy(dx: 2, dy: 2), cornerWidth: 183, cornerHeight: 183, transform: nil))
    ctx.setStrokeColor(color(0xFFFFFF, 0.22)); ctx.setLineWidth(4); ctx.strokePath()

    // Magnifying glass.
    let lensCenter = CGPoint(x: 460, y: 570)
    let lensRadius: CGFloat = 190
    let ring: CGFloat = 54
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: color(0x10082E, 0.5))
    // Handle.
    let angle = -CGFloat.pi / 4
    let start = CGPoint(x: lensCenter.x + cos(angle) * (lensRadius + ring * 0.2), y: lensCenter.y + sin(angle) * (lensRadius + ring * 0.2))
    let end = CGPoint(x: lensCenter.x + cos(angle) * 395, y: lensCenter.y + sin(angle) * 395)
    ctx.setLineCap(.round); ctx.setLineWidth(84)
    ctx.setStrokeColor(color(0xFFFFFF))
    ctx.move(to: start); ctx.addLine(to: end); ctx.strokePath()
    // Lens glass.
    ctx.addEllipse(in: CGRect(x: lensCenter.x - lensRadius, y: lensCenter.y - lensRadius, width: lensRadius * 2, height: lensRadius * 2))
    ctx.setFillColor(color(0xFFFFFF, 0.12)); ctx.fillPath()
    // Ring.
    ctx.setLineWidth(ring)
    ctx.addEllipse(in: CGRect(x: lensCenter.x - lensRadius, y: lensCenter.y - lensRadius, width: lensRadius * 2, height: lensRadius * 2))
    ctx.setStrokeColor(color(0xFFFFFF)); ctx.strokePath()
    ctx.restoreGState()

    // The "spot": a warm sparkle inside the lens, plus a small companion.
    for (center, radius) in [(CGPoint(x: lensCenter.x - 8, y: lensCenter.y + 4), CGFloat(118)),
                             (CGPoint(x: lensCenter.x + 82, y: lensCenter.y + 92), CGFloat(40))] {
        let path = sparkle(center, radius)
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 30, color: color(0xFFC46B, 0.9))
        ctx.addPath(path); ctx.setFillColor(color(0xFFD27A)); ctx.fillPath()
        ctx.restoreGState()
        ctx.saveGState()
        ctx.addPath(path); ctx.clip()
        ctx.drawLinearGradient(gradient([(0xFFF6D6, 1, 0), (0xFFC25A, 1, 0.6), (0xFF8A3D, 1, 1)]),
                               start: CGPoint(x: center.x, y: center.y + radius), end: CGPoint(x: center.x, y: center.y - radius), options: [])
        ctx.restoreGState()
    }

    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    return rep.representation(using: .png, properties: [:])!
}

var images: [String] = []
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"
        try! render(size * scale).write(to: output.appendingPathComponent(name))
        images.append(#"    { "filename" : "\#(name)", "idiom" : "mac", "scale" : "\#(scale)x", "size" : "\#(size)x\#(size)" }"#)
    }
}
let contents = "{\n  \"images\" : [\n" + images.joined(separator: ",\n") + "\n  ],\n  \"info\" : { \"author\" : \"xcode\", \"version\" : 1 }\n}\n"
try! contents.write(to: output.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
print("Wrote \(images.count) icons to \(output.path)")
