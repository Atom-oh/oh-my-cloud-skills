import AppKit
import WebKit

/// Finds the slides of an HTML deck Remarp did not build. The page loads offscreen with the
/// adapter (app/compat.js), whose probe also checks that one press of next moves the deck.
/// The app installs it as `ForeignSlides.probe` at launch.
@MainActor enum ForeignProbe {
    /// The slides found at `url` and the page's text nodes as shown, or nil (no slide group, the
    /// deck does not move, the page failed to load, or `timeout` passed).
    static func slides(at url: URL, timeout: TimeInterval = 20) async -> ForeignFound? {
        let frame = NSRect(x: 0, y: 0, width: 1280, height: 720)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        let view = DeckView()
        view.frame = frame
        window.contentView = view
        window.orderFrontRegardless()
        defer { view.stopLoading(); window.orderOut(nil); window.contentView = nil }
        let loaded = await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
            var resumed = false
            let finish = { (ok: Bool) in if !resumed { resumed = true; done.resume(returning: ok) } }
            view.onReady = { finish(true) }
            view.onFail = { _ in finish(false) }
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { finish(false) }
            view.open(url)
        }
        guard loaded,
              let reply = try? await view.callAsyncJavaScript("return await window.__remarpProbe()", arguments: [:],
                                                             in: nil, contentWorld: .page) as? [String: Any],
              let rows = reply["slides"] as? [[String: Any]], !rows.isEmpty else { return nil }
        let slides = rows.map { Slide(title: $0["title"] as? String ?? "", body: "", notes: $0["notes"] as? String ?? "") }
        // The page can replace the adapter: keep bounded, well-formed rows only, within a total text
        // budget (as the draft conversion does). Past the budget no text is sent (nil, not an empty
        // list), so nothing is offered for editing from a partial list.
        guard let textRows = reply["texts"] as? [[String: Any]], textRows.count <= 20000 else {
            return ForeignFound(slides: slides, texts: nil)
        }
        var budget = 8 << 20
        var texts: [[String: Any]]? = []
        for row in textRows {
            guard let text = row["text"] as? String else { return ForeignFound(slides: slides, texts: nil) }
            budget -= text.utf8.count
            if budget < 0 { texts = nil; break }
            texts?.append(["slide": (row["slide"] as? NSNumber)?.intValue ?? -1, "text": text, "dynamic": row["dynamic"] as? Bool == true])
        }
        return ForeignFound(slides: slides, texts: texts)
    }
}
