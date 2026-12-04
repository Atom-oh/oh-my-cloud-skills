// Thumbnails: rendered off screen, cached per generation, cancellable. Run by scripts/check.sh.
import AppKit

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "ok  " : "FAIL", what)
    if !ok { failures += 1 }
}

/// More than one colour, so the snapshot is a rendered slide and not an empty view.
func hasContent(_ image: NSImage) -> Bool {
    guard let rep = image.cgImage(forProposedRect: nil, context: nil, hints: nil).map(NSBitmapImageRep.init) else { return false }
    var seen = Set<UInt32>()
    for y in stride(from: 0, to: rep.pixelsHigh, by: 3) {
        for x in stride(from: 0, to: rep.pixelsWide, by: 3) {
            guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
            seen.insert(UInt32(c.redComponent * 255) << 16 | UInt32(c.greenComponent * 255) << 8 | UInt32(c.blueComponent * 255))
        }
    }
    return seen.count > 1
}

@MainActor func collect(_ renderer: ThumbnailRenderer, _ deck: Deck, _ address: URL, cancelAfterFirst: Bool = false,
             wait seconds: Double) async -> [Int: NSImage] {
    var images: [Int: NSImage] = [:]
    var job: ThumbnailJob?
    job = renderer.render(deck: deck, address: address) { index, image in
        images[index] = image
        if cancelAfterFirst { job?.cancel() }
    }
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline && (cancelAfterFirst || images.count < deck.slides.count) {
        try? await Task.sleep(nanoseconds: 100_000_000)
    }
    return images
}

MainActor.assumeIsolated {
    NSApplication.shared.setActivationPolicy(.accessory)
    let source = URL(fileURLWithPath: CommandLine.arguments[1])
    let cache = FileManager.default.temporaryDirectory.appendingPathComponent("remarp-thumbs-\(UUID().uuidString)")
    Task { @MainActor in
        do {
            let store = LocalDeckStore()
            let renderer = ThumbnailRenderer(cache: cache)
            let deck = try await store.importDeck(at: source)
            let address = try await store.address(for: deck)
            let started = Date()
            let images = await collect(renderer, deck, address, wait: 15)
            check(images.count == deck.slides.count, "every slide has a thumbnail (\(images.count)/\(deck.slides.count))")
            check(Date().timeIntervalSince(started) < 10, "within 10 s (\(String(format: "%.1f", Date().timeIntervalSince(started))) s)")
            check(images.values.allSatisfy(hasContent), "thumbnails show rendered slides, not blank views")
            check(images[0].map { abs($0.size.width - 320) < 1 } == true, "thumbnails are 320 wide")

            let loads = renderer.webLoads
            let again = await collect(renderer, deck, address, wait: 5)
            check(again.count == deck.slides.count && renderer.webLoads == loads, "a second render comes from the cache")

            let fresh = try await store.importDeck(at: source) // new generation, nothing cached
            let cut = await collect(renderer, fresh, try await store.address(for: fresh), cancelAfterFirst: true, wait: 3)
            check(cut.count == 1, "a cancelled job delivers nothing after cancel (\(cut.count))")
        } catch {
            check(false, "unexpected error: \(error.localizedDescription)")
        }
        print(failures == 0 ? "PASS" : "FAILED \(failures)")
        exit(failures == 0 ? 0 : 1)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 90) { print("FAIL timeout"); exit(1) }
    NSApplication.shared.run()
}
