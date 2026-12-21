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

    /// Prune the cache: every save makes a new generation folder. Folders unused for 30 days go,
    /// then the least recently used beyond 500 MB or 400 folders. Empty folders older than a minute go.
    nonisolated static func prune(_ cache: URL, now: Date = Date(), maxAge: TimeInterval = 30 * 86_400,
                                  maxBytes: Int = 500 << 20, maxFolders: Int = 400) {
        let manager = FileManager.default
        guard let names = try? manager.contentsOfDirectory(atPath: cache.path) else { return }
        var entries: [CacheEntry] = []
        for name in names {
            let folder = cache.appendingPathComponent(name)
            var isFolder: ObjCBool = false
            guard manager.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue else { continue }
            let bytes = CachePrune.size(of: folder)
            let files = (try? manager.contentsOfDirectory(atPath: folder.path)) ?? []
            if files.isEmpty {
                // A render creates its folder just before the first image; leave a fresh one alone.
                if CachePrune.modified(folder) < now.addingTimeInterval(-60) { try? manager.removeItem(at: folder) }
                continue
            }
            entries.append(CacheEntry(urls: [folder], bytes: bytes, used: CachePrune.modified(folder)))
        }
        CachePrune.delete(CachePrune.expired(entries, now: now, maxAge: maxAge, maxCount: maxFolders, maxBytes: maxBytes))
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
            CachePrune.touch(folder)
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
        let config = WKSnapshotConfiguration()
        config.snapshotWidth = NSNumber(value: Double(Self.width))
        for index in slides {
            if job.cancelled { return }
            view.show(slide: index)
            try? await Task.sleep(nanoseconds: 150_000_000) // layout settles; scenes start on their first step
            guard let image = try? await view.takeSnapshot(configuration: config), !job.cancelled else { continue }
            if let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                // The folder appears with its first image, so a cancelled or failed render leaves none.
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try? png.write(to: folder.appendingPathComponent("\(index).png"))
            }
            onImage(index, image)
        }
    }
}
