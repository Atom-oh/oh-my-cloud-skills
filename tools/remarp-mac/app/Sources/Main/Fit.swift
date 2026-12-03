import AppKit

/// The largest rect of `aspect` inside `bounds` less `inset` on every side, centred.
func fitted(aspect: NSSize, in bounds: NSRect, inset: CGFloat) -> NSRect {
    let room = bounds.insetBy(dx: inset, dy: inset)
    guard room.width > 0, room.height > 0, aspect.width > 0, aspect.height > 0 else { return .zero }
    let scale = min(room.width / aspect.width, room.height / aspect.height)
    let size = NSSize(width: aspect.width * scale, height: aspect.height * scale)
    return NSRect(x: room.midX - size.width / 2, y: room.midY - size.height / 2, width: size.width, height: size.height)
}
