// Usage: swift scripts/make-icon.swift <output.iconset>
import AppKit

let resources = URL(fileURLWithPath: #filePath).absoluteURL
    .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("app/Resources")
guard let master = NSImage(contentsOf: resources.appendingPathComponent("AppIcon.png")),
      let small = NSImage(contentsOf: resources.appendingPathComponent("AppIcon-small.png")) else {
    throw CocoaError(.fileReadCorruptFile)
}

func writePNG(_ image: NSImage, pixels: Int, to url: URL) throws {
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                                     samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                     bytesPerRow: 0, bitsPerPixel: 0) else { throw CocoaError(.fileWriteUnknown) }
    rep.size = NSSize(width: pixels, height: pixels)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high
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
        // The small artwork has a heavier easel and a larger play symbol.
        try writePNG(pixels <= 64 ? small : master, pixels: pixels, to: out.appendingPathComponent(name))
    }
}
