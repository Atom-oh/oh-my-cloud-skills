import AppKit
import WebKit

/// A thumbnail run; cancelling stops it and suppresses any image not yet delivered.
@MainActor final class ThumbnailJob {
    fileprivate(set) var cancelled = false
    /// Every slide was delivered, the job was cancelled, or the page failed to load.
    fileprivate(set) var finished = false
    func cancel() { cancelled = true }
}

/// Snapshots of each slide at its first step, made in a hidden window so Canvas and scenes
/// render, one slide at a time, and cached per generation under `cache/<folderName>/<n>.png`.
@MainActor final class ThumbnailRenderer {
    static let width: CGFloat = 320
    let cache: URL
    /// Deck pages loaded so far; a fully cached render loads none.
    private(set) var webLoads = 0

    init(cache: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("remarp/thumbnails")) {
        self.cache = cache
    }

    /// The cache folder of a deck generation. A URL deck's generation hashes only the page, so the
    /// same HTML served from two addresses (with different relative images) needs the address too.
    static func folderName(_ deck: Deck) -> String {
        guard let remote = deck.remote else { return deck.generation }
        return deck.generation + "-" + String(sha256Hex(remote.absoluteString).prefix(16))
    }

    func render(deck: Deck, address: URL, onImage: @escaping @MainActor (Int, NSImage) -> Void) -> ThumbnailJob {
        let job = ThumbnailJob()
        let folder = cache.appendingPathComponent(Self.folderName(deck))
        var missing: [Int] = []
        for index in deck.slides.indices {
            if let image = NSImage(contentsOf: folder.appendingPathComponent("\(index).png")) {
                onImage(index, image)
            } else {
                missing.append(index)
            }
        }
        if missing.isEmpty {
            job.finished = true
        } else {
            Task {
                await self.snapshot(missing, of: address, into: folder, job: job, onImage: onImage)
                job.finished = true
            }
        }
        return job
    }

    private func snapshot(_ slides: [Int], of address: URL, into folder: URL, job: ThumbnailJob,
                          onImage: @escaping @MainActor (Int, NSImage) -> Void) async {
        let frame = NSRect(x: 0, y: 0, width: 1280, height: 720)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        let view = DeckView(presenting: true)
        view.frame = frame
        window.contentView = view
        window.orderFrontRegardless()
        defer { window.orderOut(nil); window.contentView = nil }
        webLoads += 1
        // Ready, failed, or 30 s without either: the job never waits forever.
        let loaded = await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
            var resumed = false
            let finish = { (ok: Bool) in if !resumed { resumed = true; done.resume(returning: ok) } }
            view.onReady = { finish(true) }
            view.onFail = { _ in finish(false) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) { finish(false) }
            view.open(address)
        }
        guard loaded else { view.stopLoading(); return }
        _ = try? await view.evaluateJavaScript("window.__remarpPresenter && __remarpPresenter.stage(true)")
        try? await Task.sleep(nanoseconds: 400_000_000) // decks load some styles from script
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let config = WKSnapshotConfiguration()
        config.snapshotWidth = NSNumber(value: Double(Self.width))
        for index in slides {
            if job.cancelled { return }
            view.show(slide: index)
            try? await Task.sleep(nanoseconds: 150_000_000) // layout settles; scenes start on their first step
            guard let image = try? await view.takeSnapshot(configuration: config), !job.cancelled else { continue }
            if let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: folder.appendingPathComponent("\(index).png"))
            }
            onImage(index, image)
        }
    }
}
