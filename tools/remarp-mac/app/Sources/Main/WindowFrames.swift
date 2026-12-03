import AppKit

/// First launch: 85 % of the screen's visible frame, centred, never below 960 × 640.
func initialFrame(visible: NSRect) -> NSRect {
    let width = max(visible.width * 0.85, min(960, visible.width))
    let height = max(visible.height * 0.85, min(640, visible.height))
    return NSRect(x: visible.midX - width / 2, y: visible.midY - height / 2, width: width, height: height)
}

/// A remembered frame stays if at least 200 × 120 of it is on some screen; otherwise it moves
/// onto the main screen, shrunk to fit.
func repairedFrame(saved: NSRect, screens: [NSRect], main: NSRect) -> NSRect {
    let onScreen = screens.contains { screen in
        let part = screen.intersection(saved)
        return part.width >= 200 && part.height >= 120
    }
    if onScreen { return saved }
    let width = min(saved.width, main.width), height = min(saved.height, main.height)
    return NSRect(x: main.midX - width / 2, y: main.midY - height / 2, width: width, height: height)
}
