import AppKit

/// Two windows on one display: where the slide and the notes go, and where the presenter left them.
@MainActor enum WindowPair {
    typealias Frames = (slide: NSRect, notes: NSRect)
    static let key = "remarp.presenter.windows"
    /// The presenter window's smallest size.
    static let notesSize = NSSize(width: 640, height: 480)
    private static let gap: CGFloat = 8, leastSlide: CGFloat = 240

    /// The slide at the top left, 16:9 under its title bar, and the notes in the rest of the area.
    static func standard(in area: NSRect) -> Frames {
        let bar = NSWindow.frameRect(forContentRect: .zero, styleMask: AudienceWindow.windowStyle).height
        let share = area.width - max(notesSize.width, area.width * 0.4) - gap
        let width = min(max(share, leastSlide), (area.height - bar) * 16 / 9).rounded(.down)
        let height = (width * 9 / 16).rounded() + bar
        let left = min(area.minX + width + gap, area.maxX - notesSize.width)
        return (NSRect(x: area.minX, y: area.maxY - height, width: width, height: height),
                NSRect(x: left, y: area.minY, width: area.maxX - left, height: area.height))
    }

    /// The remembered frames while both still fit the display, or the standard ones.
    static func frames(in area: NSRect) -> Frames {
        let saved = (UserDefaults.standard.stringArray(forKey: key) ?? []).map(NSRectFromString)
        guard saved.count == 2, saved.allSatisfy({ !$0.isEmpty && area.contains($0) }) else { return standard(in: area) }
        return (saved[0], saved[1])
    }

    /// Remember frames the presenter chose. The standard ones follow the display instead. Frames that
    /// leave the display (it changed under them) say nothing about that choice.
    static func save(_ frames: Frames, in area: NSRect) {
        guard area.contains(frames.slide), area.contains(frames.notes) else { return }
        let chosen = frames != standard(in: area)
        UserDefaults.standard.set(chosen ? [frames.slide, frames.notes].map(NSStringFromRect) : nil, forKey: key)
    }

    /// The two windows change sides and keep their sizes.
    static func exchanged(_ frames: Frames) -> Frames {
        var (slide, notes) = frames
        let left = min(slide.minX, notes.minX), right = max(slide.maxX, notes.maxX)
        if slide.midX <= notes.midX {
            slide.origin.x = right - slide.width; notes.origin.x = left
        } else {
            slide.origin.x = left; notes.origin.x = right - notes.width
        }
        return (slide, notes)
    }
}
