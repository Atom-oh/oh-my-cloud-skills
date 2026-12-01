// Draws the remarp app icon and writes an .iconset folder for iconutil.
// Usage: swift scripts/make-icon.swift <output.iconset>
// The design: a macOS rounded-square tile with a deep indigo gradient, a white 16:9 slide card
// with a title bar and two text lines, and an orange play badge — "open a deck and present".
import AppKit

func drawIcon(size: CGFloat) -> NSImage {
    NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
        let s = size / 1024
        // Tile: the macOS icon grid keeps the body at 824 of 1024 with room for its shadow.
        let tile = NSRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s)
        let tilePath = NSBezierPath(roundedRect: tile, xRadius: 185 * s, yRadius: 185 * s)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.28)
        shadow.shadowBlurRadius = 28 * s
        shadow.shadowOffset = NSSize(width: 0, height: -12 * s)
        shadow.set()
        NSColor(srgbRed: 0.13, green: 0.15, blue: 0.33, alpha: 1).setFill()
        tilePath.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGradient(colors: [NSColor(srgbRed: 0.33, green: 0.30, blue: 0.86, alpha: 1),
                            NSColor(srgbRed: 0.12, green: 0.16, blue: 0.42, alpha: 1)])?
            .draw(in: tilePath, angle: -60)
        // A soft highlight across the top of the tile.
        NSGradient(colors: [NSColor.white.withAlphaComponent(0.16), NSColor.white.withAlphaComponent(0)])?
            .draw(in: NSBezierPath(roundedRect: tile.insetBy(dx: 0, dy: 0), xRadius: 185 * s, yRadius: 185 * s), angle: -90)

        // Slide card, 16:9, slightly raised.
        let card = NSRect(x: 196 * s, y: 330 * s, width: 632 * s, height: 356 * s)
        NSGraphicsContext.saveGraphicsState()
        let cardShadow = NSShadow()
        cardShadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
        cardShadow.shadowBlurRadius = 30 * s
        cardShadow.shadowOffset = NSSize(width: 0, height: -14 * s)
        cardShadow.set()
        NSColor.white.setFill()
        NSBezierPath(roundedRect: card, xRadius: 34 * s, yRadius: 34 * s).fill()
        NSGraphicsContext.restoreGraphicsState()
        // Title bar and text lines on the card.
        NSColor(srgbRed: 0.16, green: 0.18, blue: 0.40, alpha: 1).setFill()
        NSBezierPath(roundedRect: NSRect(x: 250 * s, y: 596 * s, width: 330 * s, height: 42 * s), xRadius: 21 * s, yRadius: 21 * s).fill()
        NSColor(srgbRed: 0.78, green: 0.80, blue: 0.90, alpha: 1).setFill()
        for (y, w) in [(522.0, 420.0), (466.0, 300.0)] {
            NSBezierPath(roundedRect: NSRect(x: 250 * s, y: CGFloat(y) * s, width: CGFloat(w) * s, height: 26 * s),
                         xRadius: 13 * s, yRadius: 13 * s).fill()
        }
        // Accent underline below the title, like the decks' title rule.
        NSColor(srgbRed: 1.0, green: 0.60, blue: 0.0, alpha: 1).setFill()
        NSBezierPath(roundedRect: NSRect(x: 250 * s, y: 572 * s, width: 90 * s, height: 10 * s), xRadius: 5 * s, yRadius: 5 * s).fill()

        // Play badge overlapping the card's lower-right corner.
        let badge = NSRect(x: 588 * s, y: 196 * s, width: 268 * s, height: 268 * s)
        NSGraphicsContext.saveGraphicsState()
        let badgeShadow = NSShadow()
        badgeShadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
        badgeShadow.shadowBlurRadius = 24 * s
        badgeShadow.shadowOffset = NSSize(width: 0, height: -10 * s)
        badgeShadow.set()
        NSGradient(colors: [NSColor(srgbRed: 1.0, green: 0.70, blue: 0.20, alpha: 1),
                            NSColor(srgbRed: 0.97, green: 0.47, blue: 0.0, alpha: 1)])?
            .draw(in: NSBezierPath(ovalIn: badge), angle: -90)
        NSGraphicsContext.restoreGraphicsState()
        NSColor.white.withAlphaComponent(0.9).setStroke()
        let ring = NSBezierPath(ovalIn: badge.insetBy(dx: 7 * s, dy: 7 * s))
        ring.lineWidth = 10 * s
        ring.stroke()
        let play = NSBezierPath()
        play.move(to: NSPoint(x: 690 * s, y: 270 * s))
        play.line(to: NSPoint(x: 690 * s, y: 390 * s))
        play.line(to: NSPoint(x: 792 * s, y: 330 * s))
        play.close()
        play.lineJoinStyle = .round
        play.lineWidth = 18 * s
        NSColor.white.setFill()
        NSColor.white.setStroke()
        play.fill()
        play.stroke()
        return true
    }
}

func writePNG(_ image: NSImage, pixels: Int, to url: URL) throws {
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                                     samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                     bytesPerRow: 0, bitsPerPixel: 0) else { throw CocoaError(.fileWriteUnknown) }
    rep.size = NSSize(width: pixels, height: pixels)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    image.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
    NSGraphicsContext.restoreGraphicsState()
    guard let data = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
    try data.write(to: url)
}

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.iconset")
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
for point in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = point * scale
        let name = scale == 1 ? "icon_\(point)x\(point).png" : "icon_\(point)x\(point)@2x.png"
        try writePNG(drawIcon(size: CGFloat(pixels)), pixels: pixels, to: out.appendingPathComponent(name))
    }
}
