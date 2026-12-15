// HTML pages Remarp did not build (no remarp.md, no generator meta), opened as they are, edited in
// the inspector and written back. For each kind of page it compares, in WebKit, the slide before
// and after the edit outside the edited element, checks that only the edited node's bytes
// changed and that every other file of the page is untouched, and reopens the written file.
// Run by scripts/check.sh: general-html-check <folder holding a copy of tests/fixtures/general> [evidence dir]
import AppKit
import WebKit

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "ok  " : "FAIL", what)
    if !ok { failures += 1 }
}

struct Case {
    var name: String, file: String, old: String, new: String
    /// Run on the reopened page (an async function body); must return true.
    var alive = ""
    /// Elements whose own script changes them all the time (a clock), left out of the pixel
    /// comparison as the edited element is.
    var moving: [String] = []
}

let cases = [
    Case(name: "scroll", file: "scroll.html", old: "왜 지금인가", new: "왜 바로 지금인가",
         alive: "return document.querySelectorAll('.reveal.in').length > 0 && getComputedStyle(document.querySelector('nav')).position === 'fixed'"),
    Case(name: "scroll-short-end", file: "short-end.html", old: "Uploads resume after a dropped connection.",
         new: "Uploads resume after a lost connection.",
         alive: """
         const api = __remarpApi(); api.showSlide(2); await new Promise(r => setTimeout(r, 300));
         const last = api.currentSlide; api.showSlide(0); await new Promise(r => setTimeout(r, 300));
         return api.totalSlides === 3 && last === 2 && api.currentSlide === 0;
         """),
    Case(name: "sections-on-one-screen", file: "fits.html", old: "The failover drill runs on Friday.",
         new: "The failover drill runs on Monday.",
         alive: "return __remarpApi().totalSlides === 2"),
    Case(name: "section-snap", file: "snap.html", old: "Across 42 production services.", new: "Across 43 production services."),
    Case(name: "js-deck", file: "jsdeck.html", old: "롤백 기준", new: "롤백 조건",
         alive: "return document.querySelector('.counter').textContent.trim() === (__remarpApi().currentSlide + 1) + ' / 4'"),
    Case(name: "relative-assets", file: "relative/index.html", old: "Lake Formation permissions and Iceberg tables.",
         new: "Lake Formation permissions, then Iceberg tables.",
         alive: "return document.querySelector('img.logo').naturalWidth > 0 && getComputedStyle(document.querySelector('h2')).color === 'rgb(29, 53, 87)' && typeof window.clicks === 'number'"),
    Case(name: "canvas-animation", file: "canvas.html", old: "Adopt RDS Proxy for the order service.", new: "Adopt RDS Proxy for the payment service.",
         alive: """
         __remarpApi().showSlide(0); await new Promise(r => setTimeout(r, 300));
         const c = document.getElementById('chart'), g = c.getContext('2d');
         const sum = () => { let t = 0; const d = g.getImageData(0, 0, c.width, c.height).data; for (let i = 0; i < d.length; i += 97) t += d[i]; return t; };
         const a = sum(); await new Promise(r => setTimeout(r, 300)); const b = sum();
         return a > 0 && a !== b && getComputedStyle(document.querySelector('.pulse')).animationName === 'pulse';
         """),
    Case(name: "dynamic-dom", file: "dynamic.html", old: "이 문장은 파일에 그대로 있습니다.", new: "이 문장은 앱에서 고쳤습니다.",
         alive: "return document.querySelectorAll('#incidents li').length === 2 && /\\d/.test(document.querySelector('.clock').textContent)",
         moving: [".clock"]),
]

/// RGBA pixels of a snapshot, for comparison.
func pixels(_ image: NSImage) -> (Int, Int, [UInt8])? {
    guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
    let w = cg.width, h = cg.height
    var data = [UInt8](repeating: 0, count: w * h * 4)
    // The buffer must stay valid while the context draws, so draw inside the closure.
    let drawn = data.withUnsafeMutableBytes { buffer -> Bool in
        guard let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        // A page without a background snapshots transparent; composite on white as a window shows it.
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        return true
    }
    return drawn ? (w, h, data) : nil
}

/// Pixels that differ, all and outside `skip` (in 0..1 of the image, top-left origin).
func diff(_ a: NSImage, _ b: NSImage, skip: CGRect?, also: [CGRect] = []) -> (all: Int, outside: Int, total: Int)? {
    guard let (w, h, p) = pixels(a), let (w2, h2, q) = pixels(b), w == w2, h == h2 else { return nil }
    var all = 0, outside = 0
    let scale = { (r: CGRect) in CGRect(x: r.minX * CGFloat(w), y: r.minY * CGFloat(h), width: r.width * CGFloat(w), height: r.height * CGFloat(h)) }
    let box = skip.map(scale), moving = also.map(scale)
    for y in 0..<h {
        for x in 0..<w {
            let i = (y * w + x) * 4
            if abs(Int(p[i]) - Int(q[i])) > 24 || abs(Int(p[i + 1]) - Int(q[i + 1])) > 24 || abs(Int(p[i + 2]) - Int(q[i + 2])) > 24 {
                all += 1
                // A bitmap context's first row is the image's top row.
                let p = CGPoint(x: CGFloat(x), y: CGFloat(y))
                if moving.contains(where: { $0.contains(p) }) { all -= 1; continue }
                if !(box?.contains(p) ?? false) { outside += 1 }
            }
        }
    }
    return (all, outside, w * h)
}

func savePNG(_ image: NSImage, _ url: URL) {
    guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
          let png = rep.representation(using: .png, properties: [:]) else { return }
    try? png.write(to: url)
}

func hashes(_ folder: URL, except: URL) -> [String: String] {
    var out: [String: String] = [:]
    let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)
    while let url = walk?.nextObject() as? URL {
        guard url.standardizedFileURL != except.standardizedFileURL, let data = try? Data(contentsOf: url),
              !url.hasDirectoryPath else { continue }
        out[url.path.replacingOccurrences(of: folder.path, with: "")] = sha256Hex(data)
    }
    return out
}

func encode(_ text: String) -> String {
    text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
}

MainActor.assumeIsolated {
    NSApplication.shared.setActivationPolicy(.accessory)
    NoteOverrides.store = UserDefaults(suiteName: "remarp.general-html-check.\(UUID().uuidString)")!
    ForeignSlides.probe = { await ForeignProbe.slides(at: $0) }
    let answers: [String: Bool] = ["원본 HTML에 쓰기": true, "앱에서 고친 내용이 사라집니다": true]
    var asked: [String] = []
    Dialogs.answer = { title in asked.append(title); return answers[title] ?? false }
    let root = URL(fileURLWithPath: CommandLine.arguments[1])
    let evidence = CommandLine.arguments.count > 2 ? URL(fileURLWithPath: CommandLine.arguments[2]) : nil
    if let evidence = evidence { try? FileManager.default.createDirectory(at: evidence, withIntermediateDirectories: true) }
    let main = MainWindowController()
    let opener = ImportController(main: main)
    main.window?.setFrame(NSRect(x: 0, y: 0, width: 1400, height: 900), display: true)
    main.window?.alphaValue = 0
    main.showWindow(nil)
    var report: [[String: Any]] = []

    @MainActor func waitReady() async {
        for _ in 0..<100 where !main.stage.isReady { try? await Task.sleep(nanoseconds: 100_000_000) }
    }
    @MainActor func snapshot(slide: Int) async -> NSImage? {
        main.showSlide(slide)
        try? await Task.sleep(nanoseconds: 1_400_000_000) // fades, reveals and keyframes settle
        let config = WKSnapshotConfiguration()
        config.snapshotWidth = 960
        // A frozen bitmap copy: the snapshot's own backing can be redrawn later.
        return (try? await main.stage.deckView.takeSnapshot(configuration: config))
            .flatMap { $0.tiffRepresentation }.flatMap { NSImage(data: $0) }
    }
    /// Where the elements matching `selector` are, in 0..1 of the view, grown by a few pixels.
    @MainActor func boxes(_ selector: String) async -> [CGRect] {
        let js = """
        return [...document.querySelectorAll(selector)].map(e => { const r = e.getBoundingClientRect();
          return [ (r.left - 8) / innerWidth, (r.top - 8) / innerHeight, (r.width + 16) / innerWidth, (r.height + 16) / innerHeight ]; });
        """
        let v = (try? await main.stage.deckView.callAsyncJavaScript(js, arguments: ["selector": selector], in: nil, contentWorld: .page)) as? [[Double]] ?? []
        return v.filter { $0.count == 4 }.map { CGRect(x: $0[0], y: $0[1], width: $0[2], height: $0[3]) }
    }
    /// Where the element holding `text` is, in 0..1 of the view, grown by a few pixels.
    @MainActor func box(of text: String) async -> CGRect? {
        let js = """
        const w = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
        for (let n = w.nextNode(); n; n = w.nextNode()) {
          if (n.data.trim() === text) {
            const r = n.parentElement.getBoundingClientRect();
            return [ (r.left - 8) / innerWidth, (r.top - 8) / innerHeight, (r.width + 16) / innerWidth, (r.height + 16) / innerHeight ];
          }
        }
        return null;
        """
        guard let v = try? await main.stage.deckView.callAsyncJavaScript(js, arguments: ["text": text], in: nil, contentWorld: .page) as? [Double],
              v.count == 4 else { return nil }
        return CGRect(x: v[0], y: v[1], width: v[2], height: v[3])
    }

    Task { @MainActor in
        for c in cases {
            let html = root.appendingPathComponent(c.file)
            let folder = html.deletingLastPathComponent()
            let before = try! Data(contentsOf: html)
            let others = hashes(folder, except: html)
            await opener.open(html)
            await waitReady()
            guard let deck = main.deck else { check(false, "\(c.name): the page opens"); continue }
            check(deck.kind == "html" && deck.isPage && deck.editable, "\(c.name): opens as the original HTML, editable (\(deck.kind))")
            check(deck.notice?.contains("원본 그대로") == true, "\(c.name): the notice says the page is edited as it is")
            guard let index = deck.slides.firstIndex(where: { $0.texts.contains { $0.text == c.old } }),
                  let row = deck.slides[index].texts.firstIndex(where: { $0.text == c.old }) else {
                check(false, "\(c.name): the text to edit is listed"); continue
            }
            let readOnly = deck.slides.flatMap(\.texts).filter { !$0.editable }
            check(readOnly.allSatisfy { !$0.reason.isEmpty }, "\(c.name): every read-only row says why")
            let shotBefore = await snapshot(slide: index)
            let shotNoise = await snapshot(slide: index)
            main.showSlide(index)
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard main.inspector.textFields.indices.contains(row), main.inspector.textFields[row].isEditable else {
                check(false, "\(c.name): the field is editable in the inspector"); continue
            }
            let field = main.inspector.textFields[row]
            field.stringValue = c.new
            main.inspector.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
            check(await main.saveIfNeeded(), "\(c.name): the edit saves")
            check((try? Data(contentsOf: html)) == before, "\(c.name): saving leaves the file as it was")
            await main.writeOrigin()
            let after = (try? Data(contentsOf: html)) ?? Data()
            let a = String(decoding: before, as: UTF8.self), b = String(decoding: after, as: UTF8.self)
            let encodedOld = encode(c.old), encodedNew = encode(c.new)
            let occurrences = a.components(separatedBy: encodedOld).count - 1
            let expected = a.replacingOccurrences(of: encodedOld, with: encodedNew)
            check(occurrences == 1 && b == expected, "\(c.name): only the edited node's bytes changed")
            // Byte accounting: the common head and tail against the node's own bytes.
            let x = Array(before), y = Array(after)
            var head = 0
            while head < min(x.count, y.count) && x[head] == y[head] { head += 1 }
            var tail = 0
            while tail < min(x.count, y.count) - head && x[x.count - 1 - tail] == y[y.count - 1 - tail] { tail += 1 }
            let changedOld = x.count - head - tail, changedNew = y.count - head - tail
            check(changedOld <= encodedOld.utf8.count && changedNew <= encodedNew.utf8.count,
                  "\(c.name): \(changedOld) bytes became \(changedNew), all inside the node")
            check(hashes(folder, except: html) == others, "\(c.name): every other file of the page is byte for byte the same")
            let backups = URL(fileURLWithPath: deck.entry.path).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("backups")
            let backup = (try? FileManager.default.contentsOfDirectory(at: backups, includingPropertiesForKeys: nil))?.first
            check(backup.flatMap { try? Data(contentsOf: $0) } == before, "\(c.name): the backup holds the original bytes")

            // Reopen the written file: the edit shows and stays editable.
            await opener.reload()
            await waitReady()
            let reopened = main.deck
            check(reopened?.kind == "html" && reopened?.slides[index].texts.contains { $0.text == c.new && $0.editable } == true,
                  "\(c.name): the written file reopens with the edit, still editable")
            let shotAfter = await snapshot(slide: index)
            let skip = await box(of: c.new)
            var moving: [CGRect] = []
            for selector in c.moving { moving += await boxes(selector) }
            check(moving.count >= c.moving.count, "\(c.name): the moving elements are found")
            check(skip != nil, "\(c.name): the edited element is found on the slide")
            if !c.alive.isEmpty {
                var ok: Bool?
                do { ok = try await main.stage.deckView.callAsyncJavaScript(c.alive, arguments: [:], in: nil, contentWorld: .page) as? Bool }
                catch { print("     \(c.name) liveness script: \(error)") }
                check(ok == true, "\(c.name): the page's own CSS, scripts, images and animations still run after the write")
            }
            var entry: [String: Any] = ["type": c.name, "file": c.file, "slide": index, "bytesBefore": x.count, "bytesAfter": y.count,
                                      "commonHead": head, "commonTail": tail, "changedBytesOld": changedOld, "changedBytesNew": changedNew,
                                      "nodeBytesOld": encodedOld.utf8.count, "nodeBytesNew": encodedNew.utf8.count,
                                      "otherFilesUnchanged": hashes(folder, except: html) == others,
                                      "editableRows": deck.slides.flatMap(\.texts).filter(\.editable).count,
                                      "readOnlyRows": readOnly.count, "readOnlyReasons": Array(Set(readOnly.map(\.reason))).sorted()]
            if let s0 = shotBefore, let s1 = shotAfter, let n = shotNoise,
               let edit = diff(s0, s1, skip: skip, also: moving), let noise = diff(s0, n, skip: skip, also: moving) {
                entry["pixels"] = edit.total
                entry["changedPixels"] = edit.all
                entry["changedOutsideEdit"] = edit.outside
                entry["noiseOutsideEdit"] = noise.outside
                entry["leftOut"] = c.moving
                check(edit.all > 0, "\(c.name): the edited text renders differently (\(edit.all) px)")
                // Outside the edited element the slide renders as before, within its own animation noise.
                let allowed = max(noise.outside * 3, edit.total / 2000)
                check(edit.outside <= allowed, "\(c.name): outside the edit \(edit.outside) px differ (noise \(noise.outside), allowed \(allowed))")
                if let evidence = evidence {
                    savePNG(s0, evidence.appendingPathComponent("\(c.name)-before.png"))
                    savePNG(s1, evidence.appendingPathComponent("\(c.name)-after.png"))
                }
            } else {
                check(false, "\(c.name): snapshots before and after")
            }
            report.append(entry)
        }
        if let evidence = evidence, let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: evidence.appendingPathComponent("render-bytes.json"))
        }
        print(failures == 0 ? "all checks passed" : "\(failures) checks failed")
        exit(failures == 0 ? 0 : 1)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 300) { print("FAIL timeout"); exit(1) }
}
NSApplication.shared.run()
