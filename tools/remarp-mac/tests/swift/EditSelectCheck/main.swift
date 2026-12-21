// Picking text on the stage, multi-line editing in the inspector and the live preview, on
// synthetic decks (a built Remarp page, an HTML page Remarp did not build, a Markdown deck). It runs
// from its own test bundle (dev.remarp.check.editselect) and sends mouse events to its own window
// only (NSWindow.sendEvent); typing, IME composition and paste go to its own text views (paste
// through a private pasteboard, never the general one). Run by scripts/check.sh:
//   edit-select-check <empty scratch folder> [evidence dir]
import AppKit
import WebKit

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "ok  " : "FAIL", what)
    if !ok { failures += 1 }
}

let same = "같은 문구"
let longText = String(repeating: "긴 한글 문단을 오른쪽 편집기에서 읽고 고칩니다. 줄이 자동으로 바뀌고 스크롤됩니다. ", count: 12)
let pageHTML = """
<!DOCTYPE html>
<html lang="ko">
<head>
  <meta charset="UTF-8">
  <title>선택 편집</title>
  <meta name="generator" content="remarp">
  <meta name="remarp-version" content="1">
  <style>body{margin:0;font:28px -apple-system,sans-serif;background:#fff}.slide{display:none;padding:40px}.slide.active{display:block}
  h2{color:#232f3e}.lead{color:#0a5}
  /* A deck rule that would restyle any span the app adds inside the edited text. */
  em span{color:#c00;font-size:12px;background:#ff0}</style>
</head>
<body>
<div class="slide-deck">
<div class="slide active" data-remarp-id="s0">
  <h2>\(same)</h2>
  <p class="lead">\(same) <strong>굵게 <em>\(same)</em></strong> 끝</p>
  <p>\(same)</p>
  <p class="long">\(longText)</p>
</div>
<div class="slide" data-remarp-id="s1">
  <h2>두 번째</h2>
  <p>\(same)</p>
</div>
</div>
<script>
/* Keys move the slides, as a built deck's runtime does (the app's adapter drives it with them). */
document.addEventListener('keydown', function (e) {
  var s = [].slice.call(document.querySelectorAll('.slide')), i = s.findIndex(function (x) { return x.classList.contains('active'); });
  if (e.key === 'Home') i = 0; else if (e.key === 'ArrowRight') i = Math.min(s.length - 1, i + 1);
  else if (e.key === 'ArrowLeft') i = Math.max(0, i - 1); else return;
  s.forEach(function (x, j) { x.classList.toggle('active', j === i); });
});
</script>
</body>
</html>
"""
/// A title slide built like a real Korean deck: an absolutely placed subtitle paragraph (one
/// text node, inline style), a nowrap heading above it and a three-line block below at top:76%.
let subtitle = "키는 나눠 주지 않고, 정책은 파일로, 막을 것은 앞에서 (Claude Code v2.1.319, Bedrock 기준)"
let subtitleBroken = "키는 나눠 주지 않고, 정책은 파일로, 막을 것은 앞에서\n(Claude Code v2.1.319, Bedrock 기준)"
let subtitleHTML = """
<!DOCTYPE html>
<html lang="ko">
<head>
  <meta charset="UTF-8">
  <title>부제</title>
  <meta name="generator" content="remarp">
  <meta name="remarp-version" content="1">
  <style>body{margin:0;background:#0f1b2d;font-family:-apple-system,sans-serif;color:#fff}
  .slide-deck:lang(ko){word-break:keep-all;overflow-wrap:break-word;text-wrap:pretty}
  .slide{display:none;position:relative;width:100vw;height:56.25vw;max-height:100vh;overflow:hidden;transform:scale(0.98);transform-origin:50% 0;background:#0f1b2d}
  .slide.active{display:block}
  .slide h1{white-space:nowrap}</style>
</head>
<body>
<div class="slide-deck" lang="ko">
<div class="slide active" data-remarp-id="s0">
  <h1 style="position:absolute; left:5%; top:48%; margin:0; font-size:2.6rem;">Bedrock에서 Claude Code 안전하게 쓰기</h1>
  <p style="position:absolute; left:5%; top:62%; font-size:1.3rem; color:rgba(255,255,255,0.8); width:53%; margin:0;">\(subtitle)</p>
  <div style="position:absolute; left:5%; top:76%; font-size:1rem; line-height:1.5;">이름<br>직함<br>팀</div>
</div>
<div class="slide" data-remarp-id="s1">
  <h2>둘째</h2>
</div>
</div>
</body>
</html>
"""
/// The general fixture deck (tests/fixtures/general/jsdeck.html) with its first slide's sentence
/// repeated on the last slide.
let generalHTML = """
<!DOCTYPE html>
<html lang="ko">
<head>
<meta charset="utf-8">
<title>EKS 업그레이드 계획</title>
<style>
  body { margin: 0; background: #111; font-family: -apple-system, sans-serif; }
  .deck { position: fixed; inset: 0; display: grid; place-items: center; }
  .slide { position: absolute; width: 1280px; height: 720px; background: #fff; border-radius: 8px; padding: 64px; box-sizing: border-box; display: none; transform-origin: center; }
  .slide.active { display: block; animation: rise .4s ease; }
  @keyframes rise { from { opacity: 0; transform: translateY(16px) scale(var(--s,1)); } to { opacity: 1; transform: scale(var(--s,1)); } }
  .slide h2 { font-size: 48px; margin: 0 0 24px; color: #232f3e; }
  .counter { position: fixed; right: 24px; bottom: 16px; color: #aaa; font-size: 14px; }
  .step { opacity: .15; transition: opacity .3s; } .step.on { opacity: 1; }
</style>
</head>
<body>
<div class="deck">
  <div class="slide active" data-notes="일정과 범위를 먼저 말한다.">
    <h2>EKS 1.31 &rarr; 1.33 업그레이드</h2>
    <p>세 클러스터를 순서대로 올립니다.</p>
  </div>
  <div class="slide">
    <h2>단계</h2>
    <p class="step">1. 애드온 호환성 확인</p>
    <p class="step">2. 컨트롤 플레인 업그레이드</p>
    <p class="step">3. 노드 그룹 교체</p>
  </div>
  <div class="slide">
    <h2>롤백 기준</h2>
    <p>오류율이 <b>1%</b>를 넘으면 멈춥니다.</p>
  </div>
  <div class="slide">
    <h2>Q&amp;A</h2>
    <p>세 클러스터를 순서대로 올립니다.</p>
  </div>
</div>
<div class="counter">1 / 4</div>
<script>
  const slides = [...document.querySelectorAll('.slide')];
  const counter = document.querySelector('.counter');
  let i = Math.max(0, Math.min(slides.length - 1, (parseInt(location.hash.slice(1), 10) || 1) - 1)), step = 0;
  function fit() { const s = Math.min(innerWidth / 1280, innerHeight / 720); slides.forEach(el => { el.style.setProperty('--s', s); el.style.transform = 'scale(' + s + ')'; }); }
  function show(n) {
    i = Math.max(0, Math.min(slides.length - 1, n)); step = 0;
    slides.forEach((el, k) => el.classList.toggle('active', k === i));
    slides[i].querySelectorAll('.step').forEach(s => s.classList.remove('on'));
    counter.textContent = (i + 1) + ' / ' + slides.length;
    history.replaceState(null, '', '#' + (i + 1));
  }
  document.addEventListener('keydown', e => {
    const steps = slides[i].querySelectorAll('.step');
    if (e.key === 'ArrowRight' || e.key === ' ') { if (step < steps.length) steps[step++].classList.add('on'); else show(i + 1); }
    else if (e.key === 'ArrowLeft') show(i - 1);
    else if (e.key === 'Home') show(0);
  });
  addEventListener('hashchange', () => show((parseInt(location.hash.slice(1), 10) || 1) - 1));
  addEventListener('resize', fit); fit(); show(i);
</script>
</body>
</html>
"""
let markdown = """
---
remarp: true
title: "마크다운"
lang: ko
---

## 마크다운 장

같은 줄입니다.

- 같은 줄입니다.
- 다른 줄

---

## 끝

끝입니다.
"""

setvbuf(stdout, nil, _IOLBF, 0)
// Launched without its scratch folder (LaunchServices reopening the bundle after a crash, or a
// double click), the check does nothing and exits normally instead of failing on a missing argument.
guard CommandLine.arguments.count >= 2 else {
    print("usage: edit-select-check <empty scratch folder> [evidence dir], from its test bundle")
    exit(3)
}
// Given its folder but not run from its bundle (a broken Info.plist copy): a failure, not a skip,
// so the harness cannot drop out of CI unnoticed.
guard Bundle.main.bundleIdentifier == "dev.remarp.check.editselect" else {
    print("FAIL not running from the dev.remarp.check.editselect test bundle (\(Bundle.main.bundleIdentifier ?? "none"))")
    exit(1)
}
MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    app.mainMenu = MainMenu.build()
    ForeignSlides.probe = { await ForeignProbe.slides(at: $0) }
    NoteOverrides.store = UserDefaults(suiteName: "remarp.edit-select-check.\(UUID().uuidString)")!
    var answers: [String: Bool] = ["원본 HTML에 쓰기": true]
    Dialogs.answer = { title in print("     dialog: \(title) -> \(answers[title] ?? false)"); return answers[title] ?? false }
    let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let evidence = CommandLine.arguments.count > 2 ? URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true) : nil
    if let evidence { try? FileManager.default.createDirectory(at: evidence, withIntermediateDirectories: true) }
    let fm = FileManager.default
    for dir in ["page", "general", "md", "subtitle"] { try? fm.createDirectory(at: root.appendingPathComponent(dir), withIntermediateDirectories: true) }
    let page = root.appendingPathComponent("page/deck.html"), general = root.appendingPathComponent("general/deck.html")
    let md = root.appendingPathComponent("md/deck.remarp.md")
    try! pageHTML.write(to: page, atomically: true, encoding: .utf8)
    try! generalHTML.write(to: general, atomically: true, encoding: .utf8)
    try! markdown.write(to: md, atomically: true, encoding: .utf8)
    let subtitlePage = root.appendingPathComponent("subtitle/deck.html")
    try! subtitleHTML.write(to: subtitlePage, atomically: true, encoding: .utf8)

    let main = MainWindowController()
    let opener = ImportController(main: main)
    main.window?.setFrame(NSRect(x: 60, y: 60, width: 1500, height: 940), display: true)
    main.showWindow(nil)
    app.activate(ignoringOtherApps: true)
    var log: [String: Any] = ["bundle": Bundle.main.bundleIdentifier ?? "", "pid": ProcessInfo.processInfo.processIdentifier]

    @MainActor func wait(_ ms: UInt64) async { try? await Task.sleep(nanoseconds: ms * 1_000_000) }
    @MainActor func ready() async {
        for _ in 0..<100 where !main.stage.isReady { await wait(100) }
        for _ in 0..<50 where !main.picker.isMapped { await wait(100) }
        await wait(300)
    }
    /// This window only: its views drawn by AppKit, with the stage's web view and the mark drawn
    /// in from WebKit's own snapshot (no screen recording, no other window).
    var homeWidth: CGFloat = 0
    @MainActor func capture(_ name: String) async {
        guard let evidence, let content = main.window?.contentView else { return }
        content.layoutSubtreeIfNeeded()
        let top = main.window?.contentLayoutRect.maxY ?? 0
        log[name + "-width"] = content.bounds.width
        check(abs(content.bounds.width - homeWidth) <= 1,
              "\(name): editing keeps the initial home width \(homeWidth) (actual \(content.bounds.width))")
        let save = main.inspector.saveButton
        let saveBottom = save.convert(save.bounds, to: nil).minY
        if let list = main.inspector.rows.first?.enclosingScrollView {
            let frame = list.convert(list.bounds, to: nil)
            let upperGap = top - frame.maxY
            log[name + "-inspector"] = ["topGap": upperGap, "bottomGap": saveBottom,
                                        "editorHeight": frame.height, "width": frame.width]
            check((28...40).contains(upperGap) && (6...22).contains(saveBottom),
                  "\(name): page editor stays aligned to the safe area (top \(upperGap), bottom \(saveBottom))")
        }
        guard let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { return }
        content.cacheDisplay(in: content.bounds, to: rep)
        let web = main.stage.deckView
        let shot: NSImage? = await withCheckedContinuation { done in
            web.takeSnapshot(with: nil) { image, _ in done.resume(returning: image) }
        }
        let image = NSImage(size: content.bounds.size)
        image.addRepresentation(rep)
        let out = NSImage(size: content.bounds.size)
        out.lockFocus()
        image.draw(in: content.bounds)
        if let shot {
            let frame = web.convert(web.bounds, to: content)
            let flipped = content.isFlipped ? NSRect(x: frame.minX, y: content.bounds.height - frame.maxY, width: frame.width, height: frame.height) : frame
            shot.draw(in: flipped)
            let overlay = main.stage.pickOverlay
            // The overlay itself, drawn by PickOverlay.draw, over the web view's snapshot.
            if !overlay.isHidden, let rep = overlay.bitmapImageRepForCachingDisplay(in: overlay.bounds) {
                overlay.cacheDisplay(in: overlay.bounds, to: rep)
                let picture = NSImage(size: overlay.bounds.size)
                picture.addRepresentation(rep)
                let r = overlay.convert(overlay.bounds, to: content)
                let box = content.isFlipped ? NSRect(x: r.minX, y: content.bounds.height - r.maxY, width: r.width, height: r.height) : r
                picture.draw(in: box)
            }
        }
        out.unlockFocus()
        guard let tiff = out.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: evidence.appendingPathComponent(name + ".png"))
        print("     captured \(name).png")
    }
    /// Every listed text node of the page, trimmed, in order, and the number of elements (to see
    /// that typed markup stayed text). Read in the page's world.
    @MainActor func dom() async -> (texts: [String], elements: Int) {
        let js = """
        const out = [], w = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
        for (let n = w.nextNode(); n; n = w.nextNode()) {
          if (n.parentElement.closest('script,style')) continue;
          const t = n.data.trim(); if (t) out.push(t);
        }
        return [out, document.body.getElementsByTagName('*').length];
        """
        let v = try? await main.stage.deckView.callAsyncJavaScript(js, arguments: [:], in: nil, contentWorld: .page) as? [Any]
        return ((v?.first as? [String]) ?? [], (v?.last as? NSNumber)?.intValue ?? -1)
    }
    /// The centre of the `k`-th shown text node equal to `text`, in the deck view's coordinates.
    /// The texts of the slide on screen, in order (hidden copies left out).
    @MainActor func visibleTexts() async -> [String] {
        let js = """
        const out = [], w = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
        for (let n = w.nextNode(); n; n = w.nextNode()) {
          if (n.parentElement.closest('script,style')) continue;
          const t = n.data.trim(); if (!t) continue;
          const r = document.createRange(); r.selectNodeContents(n);
          if ([...r.getClientRects()].some(b => b.width > 0 && b.height > 0)) out.push(t);
        }
        return out;
        """
        return (try? await main.stage.deckView.callAsyncJavaScript(js, arguments: [:], in: nil, contentWorld: .page) as? [String]) ?? []
    }
    @MainActor func point(of text: String, _ k: Int) async -> CGPoint? {
        let js = """
        let seen = 0; const w = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
        for (let n = w.nextNode(); n; n = w.nextNode()) {
          if (n.data.trim() !== text) continue;
          const r = document.createRange(); r.selectNodeContents(n); let b = r.getBoundingClientRect();
          if (!(b.width > 0)) continue;
          // Where it is on screen: older WebKit reports rects inside CSS zoom divided by the
          // effective zoom (the zoomed box's own width shows it); scale those back.
          let zeff = 1, top = null;
          for (let a = n.parentElement; a; a = a.parentElement) { const z = parseFloat(getComputedStyle(a).zoom); if (z > 0 && Math.abs(z - 1) > 0.001) { zeff *= z; top = a; } }
          if (top && top.parentElement && top.offsetWidth > 0 && top.parentElement.offsetWidth > 0) {
            const zt = parseFloat(getComputedStyle(top).zoom), sc = top.parentElement.getBoundingClientRect().width / top.parentElement.offsetWidth;
            const ratio = top.getBoundingClientRect().width / (top.offsetWidth * sc);
            if (Math.abs(ratio - zt) > Math.abs(ratio - 1)) b = { left: b.left * zeff, top: b.top * zeff, width: b.width * zeff, height: b.height * zeff };
          }
          if (seen++ === k) return [b.left + b.width / 2, b.top + b.height / 2];
        }
        return null;
        """
        guard let v = try? await main.stage.deckView.callAsyncJavaScript(js, arguments: ["text": text, "k": k], in: nil,
                                                                            contentWorld: .page) as? [Double], v.count == 2 else { return nil }
        return CGPoint(x: v[0], y: v[1])
    }
    /// The line boxes of the shown text node holding `text` (top and height of each line, in CSS
    /// pixels), and whether it sits in the app's line-break span. Read in the page's world.
    /// `styled`: the line-break span, if any, renders with its parent's font, colour and background
    /// (the deck's own CSS does not restyle it).
    /// `collapsed`: measured with the text's element set to collapse breaks, then put back.
    @MainActor func lines(of text: String, in view: WKWebView? = nil, collapsed: Bool = false) async -> (tops: [Double], wrapped: Bool, styled: Bool)? {
        let js = """
        const w = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
        for (let n = w.nextNode(); n; n = w.nextNode()) {
          if (n.data.trim() !== text) continue;
          const r = document.createRange(); r.selectNodeContents(n);
          const was = n.parentElement.style.whiteSpace;
          if (collapsed) n.parentElement.style.whiteSpace = 'normal';
          const tops = [...new Set([...r.getClientRects()].filter(b => b.width > 0).map(b => Math.round(b.top)))].sort((a, b) => a - b);
          if (collapsed) n.parentElement.style.whiteSpace = was;
          if (!tops.length) continue;
          const p = n.parentElement, wrapped = !!(p && p.hasAttribute('data-remarp-breaks'));
          let styled = true;
          if (wrapped) {
            const a = getComputedStyle(p), b = getComputedStyle(p.parentElement);
            styled = a.fontSize === b.fontSize && a.color === b.color && a.fontWeight === b.fontWeight
              && a.fontStyle === b.fontStyle && a.backgroundColor === 'rgba(0, 0, 0, 0)' && a.display === 'inline';
          }
          return [tops, wrapped, styled];
        }
        return null;
        """
        guard let v = try? await (view ?? main.stage.deckView).callAsyncJavaScript(js, arguments: ["text": text, "collapsed": collapsed], in: nil, contentWorld: .page) as? [Any],
              v.count == 3, let tops = v[0] as? [NSNumber], let wrapped = v[1] as? Bool, let styled = v[2] as? Bool else { return nil }
        return (tops.map(\.doubleValue), wrapped, styled)
    }
    /// Where the `k`-th shown node equal to `text` really renders, in the deck view's points:
    /// the pixels that change when only that text is made transparent (WebKit snapshots), so
    /// the outline is checked against the screen, not against the coordinates it came from.
    /// Also prints the node's rects and the CSS zoom of its ancestors, for diagnosis.
    @MainActor func renderedBox(of text: String, _ k: Int) async -> CGRect? {
        let web = main.stage.deckView
        func shot() async -> (data: [UInt8], w: Int, h: Int)? {
            let config = WKSnapshotConfiguration()
            config.snapshotWidth = NSNumber(value: Double(web.bounds.width * 2))
            guard let image = try? await web.takeSnapshot(configuration: config),
                  let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
            var data = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
            guard let ctx = CGContext(data: &data, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: cg.width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
            return (data, cg.width, cg.height)
        }
        let js = """
        let seen = 0; const w = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
        for (let n = w.nextNode(); n; n = w.nextNode()) {
          if (n.data.trim() !== text) continue;
          const r = document.createRange(); r.selectNodeContents(n);
          if (![...r.getClientRects()].some(b => b.width > 0)) continue;
          if (seen++ !== k) continue;
          const el = n.parentElement;
          if (hide) {
            el.style.setProperty('transition', 'none', 'important');
            el.style.setProperty('color', 'transparent', 'important');
            el.style.setProperty('-webkit-text-fill-color', 'transparent', 'important');
          } else {
            el.style.removeProperty('color'); el.style.removeProperty('-webkit-text-fill-color');
            el.style.removeProperty('transition');
          }
          const zooms = []; for (let a = el; a; a = a.parentElement) { const z = getComputedStyle(a).zoom; if (z && z !== '1' && z !== 'normal') zooms.push(a.tagName + '.' + a.className + '=' + z); }
          const b = r.getBoundingClientRect(), e = el.getBoundingClientRect();
          return 'range ' + [b.left, b.top, b.width, b.height].map(Math.round) + ' element ' + [e.left, e.top, e.width, e.height].map(Math.round) + ' zoom ' + zooms.join(' ');
        }
        return null;
        """
        guard let before = await shot() else { return nil }
        let info = try? await web.callAsyncJavaScript(js, arguments: ["text": text, "k": k, "hide": true], in: nil, contentWorld: .page) as? String
        await wait(200)
        let after = await shot()
        _ = try? await web.callAsyncJavaScript(js, arguments: ["text": text, "k": k, "hide": false], in: nil, contentWorld: .page)
        guard let after = after, after.w == before.w, after.h == before.h else { return nil }
        var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1
        for y in 0..<before.h {
            for x in 0..<before.w {
                let i = (y * before.w + x) * 4
                let d = abs(Int(before.data[i]) - Int(after.data[i])) + abs(Int(before.data[i + 1]) - Int(after.data[i + 1]))
                    + abs(Int(before.data[i + 2]) - Int(after.data[i + 2]))
                if d > 40 { minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y) }
            }
        }
        guard maxX >= 0 else { print("     rendered box of \(text): no pixels changed; \(info ?? "not found")"); return nil }
        let scale = web.bounds.width / CGFloat(before.w)
        let box = CGRect(x: CGFloat(minX) * scale, y: CGFloat(minY) * scale,
                         width: CGFloat(maxX - minX + 1) * scale, height: CGFloat(maxY - minY + 1) * scale)
        print("     rendered box of \(text): \(box); \(info ?? "")")
        return box
    }
    /// The stage as WebKit renders it (no outline: that is a native view), as RGBA bytes.
    @MainActor func stagePixels() async -> [UInt8]? {
        let config = WKSnapshotConfiguration()
        config.snapshotWidth = 800
        guard let image = try? await main.stage.deckView.takeSnapshot(configuration: config),
              let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        var data = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
        guard let ctx = CGContext(data: &data, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: cg.width * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        return data
    }
    func differing(_ a: [UInt8], _ b: [UInt8]) -> Int {
        guard a.count == b.count else { return Int.max }
        var n = 0
        // Spelled out per channel: one long boolean expression is too slow for older compilers.
        func far(_ x: UInt8, _ y: UInt8) -> Bool { abs(Int(x) - Int(y)) > 16 }
        for i in stride(from: 0, to: a.count, by: 4) {
            if far(a[i], b[i]) || far(a[i + 1], b[i + 1]) || far(a[i + 2], b[i + 2]) { n += 1 }
        }
        return n
    }
    @MainActor func click(_ p: CGPoint) async {
        let view = main.stage.pickOverlay
        guard let window = view.window else { return }
        let at = view.convert(p, to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let e = NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            window.sendEvent(e)
        }
        await wait(400)
    }
    @MainActor func row(_ i: Int) -> NSTextView { main.inspector.textViews[i] }
    @MainActor func replaceAll(_ view: NSTextView, _ text: String) {
        view.window?.makeFirstResponder(view)
        view.selectAll(nil)
        view.insertText(text, replacementRange: view.selectedRange())
    }
    @MainActor func pressKey(_ chars: String, _ flags: NSEvent.ModifierFlags) -> Bool {
        guard let window = main.window, let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                                                 timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                                 context: nil, characters: chars, charactersIgnoringModifiers: chars,
                                                                 isARepeat: false, keyCode: 1) else { return false }
        return app.mainMenu?.performKeyEquivalent(with: e) == true
    }
    /// The undo manager closes its group when the app finishes an event; a check that types
    /// without key events posts one of its own (application-defined, to this app only).
    @MainActor func endOfUserAction(_ view: NSTextView) async {
        view.breakUndoCoalescing()
        if let e = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
                                      windowNumber: main.window?.windowNumber ?? 0, context: nil, subtype: 0, data1: 0, data2: 0) {
            app.postEvent(e, atStart: false)
        }
        await wait(100)
    }
    func bytes(_ url: URL) -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }

    Task { @MainActor in
        // Measure the actual window after AppKit fits it to the available screen.
        await wait(300)
        homeWidth = main.window?.contentView?.bounds.width ?? 0
        log["homeWidth"] = homeWidth
        // ---- A built Remarp page: the same text four times, nested formatting, a long paragraph.
        let original = bytes(page)
        await opener.open(page)
        guard let deck = main.deck, deck.isPage else { check(false, "the Remarp page opens as a page deck"); exit(1) }
        check(main.stage.pickOverlay.isHidden && !main.picker.active, "with the inspector closed the stage takes its own clicks")
        main.inspectorItem.isCollapsed = false
        await ready()
        check(main.picker.active && !main.stage.pickOverlay.isHidden, "opening the inspector turns picking on")
        let rows = deck.slides[0].texts.map(\.text)
        let sameRows = rows.indices.filter { rows[$0] == same }
        check(sameRows.count == 4, "the core lists the slide's repeated text four times \(rows)")
        let before = await dom()
        await capture("01-before-select")

        // The third shown copy is the one inside <strong><em>.
        guard let target = await point(of: same, 2) else { check(false, "the nested copy is on the stage"); exit(1) }
        await click(target)
        let picked = sameRows[2]
        check(main.inspector.selectedRow == picked, "clicking the nested copy selects its own row (\(String(describing: main.inspector.selectedRow)) vs \(picked))")
        check(main.window?.firstResponder === row(picked), "the cursor moves into that row's editor")
        check(main.inspector.rows[picked].selected && main.inspector.rows[picked].label.stringValue.hasPrefix("● 선택됨"),
              "the row is marked in the inspector")
        check(main.stage.pickOverlay.mark != nil, "the stage outlines the picked text")
        if let marks = main.stage.pickOverlay.mark, let seen = await renderedBox(of: same, 2) {
            let outline = marks.dropFirst().reduce(marks[0]) { $0.union($1) }
            check(abs(outline.midX - seen.midX) < 8 && abs(outline.midY - seen.midY) < 8,
                  "the outline sits on the rendered text (outline \(outline), rendered \(seen))")
        } else { check(false, "the picked text is found in the rendered stage") }
        await capture("02-selected-nested-copy")

        // Live preview: typed text, markup characters as text, line break, IME, paste, undo, redo.
        let at = before.texts.indices.filter { before.texts[$0] == same }[2]
        /// Only the picked node shows `expected`, as text; a text with a line break sits in the one
        /// span the save will write, and shows one line box per line.
        @MainActor func shows(_ expected: String, _ what: String) async {
            await wait(250)
            let now = await dom()
            var want = before.texts
            want[at] = expected
            let breaks = expected.contains("\n")
            check(now.texts == want && now.elements == before.elements + (breaks ? 1 : 0), "\(what): only the picked node shows it, as text")
            let box = await lines(of: expected)
            let count = expected.components(separatedBy: "\n").count
            check(box?.wrapped == breaks && (box?.tops.count ?? 0) >= count,
                  "\(what): \(count) line(s) on the stage (\(box?.tops.count ?? 0) line boxes, span \(box?.wrapped ?? false))")
            if breaks { check(box?.styled == true, "\(what): the deck's own span rules do not restyle the line-break span") }
        }
        let view = row(picked)
        replaceAll(view, "고친 <b>문구</b> & 끝")
        await shows("고친 <b>문구</b> & 끝", "typing")
        let caret = view.selectedRange()
        check(main.window?.firstResponder === view && caret.location == (view.string as NSString).length,
              "the cursor stays where it was after the preview updates")
        view.insertNewline(nil)
        view.insertText("둘째 줄", replacementRange: view.selectedRange())
        check(view.string.contains("\n둘째 줄"), "Return inserts a line break")
        await shows("고친 <b>문구</b> & 끝\n둘째 줄", "a line break")
        view.setMarkedText("하", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        check(view.hasMarkedText(), "an IME composition is in progress")
        await wait(250)
        check(view.hasMarkedText() && main.window?.firstResponder === view, "the composition survives the preview update")
        view.insertText("한글", replacementRange: NSRange(location: NSNotFound, length: 0))
        check(!view.hasMarkedText() && view.string.hasSuffix("둘째 줄한글"), "the composition commits")
        await shows("고친 <b>문구</b> & 끝\n둘째 줄한글", "IME text")
        let board = NSPasteboard(name: NSPasteboard.Name("remarp.edit-select-check.\(UUID().uuidString)"))
        board.clearContents()
        board.setString("\n붙인 첫 줄\n붙인 둘째 줄", forType: .string)
        // A paste is its own undo step, as after the separate key events of real typing.
        await endOfUserAction(view)
        _ = view.readSelection(from: board)
        board.releaseGlobally()
        check(view.string.hasSuffix("한글\n붙인 첫 줄\n붙인 둘째 줄"), "multi-line paste keeps its lines")
        await shows("고친 <b>문구</b> & 끝\n둘째 줄한글\n붙인 첫 줄\n붙인 둘째 줄", "a multi-line paste")
        await endOfUserAction(view)
        view.undoManager?.undo()
        check(view.string.hasSuffix("둘째 줄한글"), "undo takes the paste back (\(view.string.debugDescription))")
        await shows("고친 <b>문구</b> & 끝\n둘째 줄한글", "undo")
        view.undoManager?.redo()
        await shows("고친 <b>문구</b> & 끝\n둘째 줄한글\n붙인 첫 줄\n붙인 둘째 줄", "redo")
        await capture("03-live-preview")
        // Removing every line break takes the span away again.
        replaceAll(view, "고친 <b>문구</b> & 끝 한 줄")
        await shows("고친 <b>문구</b> & 끝 한 줄", "line breaks removed")
        replaceAll(view, "고친 <b>문구</b> & 끝\n둘째 줄한글\n붙인 첫 줄\n붙인 둘째 줄")
        await shows("고친 <b>문구</b> & 끝\n둘째 줄한글\n붙인 첫 줄\n붙인 둘째 줄", "line breaks typed again")

        // Fast typing: every keystroke sent at once, the last one wins.
        for k in 1...30 { view.insertText("\(k % 10)", replacementRange: view.selectedRange()) }
        let typed = view.string
        await shows(typed.trimmingCharacters(in: .whitespacesAndNewlines), "thirty quick keystrokes")

        // Picking another copy keeps the unsaved text; revert brings the file's text back.
        guard let first = await point(of: same, 0) else { check(false, "the heading copy is on the stage"); exit(1) }
        await click(first)
        check(main.inspector.selectedRow == sameRows[0] && main.inspector.buffer?.texts[picked] == typed && main.hasUnsavedEdits,
              "selecting another text keeps the unsaved edit")
        main.revertEdits()
        await wait(400)
        let reverted = await dom()
        check(reverted.texts == before.texts && reverted.elements == before.elements, "reverting puts the slide's text and elements back as loaded")
        check(bytes(page) == original, "nothing reaches the file before saving")

        // The long paragraph: a tall editor that wraps and scrolls.
        let long = rows.firstIndex { $0.hasPrefix("긴 한글") } ?? 0
        main.inspector.select(row: long, focus: true)
        main.inspector.view.layoutSubtreeIfNeeded()
        main.inspector.rows[long].fit()
        main.inspector.view.layoutSubtreeIfNeeded()
        let h = main.inspector.rows[long].scroll.frame.height
        check(h >= 200 && h <= NodeEditor.maxHeight + 1, "a long paragraph gets a readable height (\(h), width \(main.inspector.rows[long].scroll.contentSize.width), text \(row(long).frame))")
        check(row(long).textContainer?.widthTracksTextView == true && main.inspector.rows[long].scroll.hasVerticalScroller,
              "it wraps to the editor's width and scrolls")
        let longEdit = "고친 긴 문단: " + longText.trimmingCharacters(in: .whitespaces) + " 마지막 문장을 더했습니다."
        replaceAll(row(long), longEdit)
        replaceAll(row(picked), "저장할 <i>문구</i>\n두 번째 줄")
        await wait(300)
        await capture("04-long-paragraph-edit")
        let preLines = await lines(of: "저장할 <i>문구</i>\n두 번째 줄")
        let prePixels = await stagePixels()

        // ⌘S saves into the working copy; the stage reloads and shows the same text; the file is unchanged.
        let unsaved = main.deck?.generation
        let saveItem = app.mainMenu?.items.flatMap { $0.submenu?.items ?? [] }.first { $0.action == #selector(DeckActions.saveSlide(_:)) }
        check(saveItem?.keyEquivalent == "s" && saveItem?.keyEquivalentModifierMask == .command, "저장 is on ⌘S")
        // The menu sends ⌘S to the key window; when another app keeps this one in the background,
        // the same action is sent to this window's controller directly.
        if app.keyWindow === main.window { check(pressKey("s", .command), "⌘S is handled by the menu") }
        else { print("     (window not key: sending saveSlide directly)"); main.saveSlide(nil) }
        for _ in 0..<80 where main.deck?.generation == unsaved || main.inspector.busy { await wait(100) }
        await ready()
        check(main.deck?.slides[0].texts[picked].text == "저장할 <i>문구</i>\n두 번째 줄" && bytes(page) == original,
              "the save goes to the working copy only (\(main.deck?.slides[0].texts.map(\.text).prefix(4) ?? []), file same: \(bytes(page) == original))")
        var expected = before.texts
        expected[at] = "저장할 <i>문구</i>\n두 번째 줄"
        expected[before.texts.firstIndex { $0.hasPrefix("긴 한글") }!] = longEdit
        check(await dom().texts == expected, "after the save the stage shows what the live preview showed")
        check(main.inspector.selectedRow == picked, "the selection is kept across the save")
        let postLines = await lines(of: "저장할 <i>문구</i>\n두 번째 줄")
        check(preLines != nil && postLines?.wrapped == true && postLines?.tops == preLines?.tops && (postLines?.tops.count ?? 0) >= 2,
              "the saved slide has the same line positions as the live preview (\(preLines?.tops ?? []) / \(postLines?.tops ?? []))")
        main.stage.pickOverlay.mark = nil
        let postPixels = await stagePixels()
        if let a = prePixels, let b = postPixels {
            let diff = differing(a, b)
            log["stagePixelsDifferingAfterSave"] = diff
            check(diff <= a.count / 4 / 500, "the stage after the save looks as it did before it (\(diff) of \(a.count / 4) pixels differ)")
        } else { check(false, "stage snapshots before and after the save") }
        await capture("05-after-save")

        // Write back and reopen: only the two nodes changed, and the page reads the same.
        await main.writeOrigin()
        let written = bytes(page)
        let want = original.replacingOccurrences(of: "<em>\(same)</em>",
            with: "<em><span data-remarp-breaks style=\"all:unset;white-space:pre-line;text-wrap-mode:inherit\">저장할 &lt;i&gt;문구&lt;/i&gt;\n두 번째 줄</span></em>")
            .replacingOccurrences(of: longText.trimmingCharacters(in: .whitespaces), with: longEdit)
        check(written == want, "writing back changes only the picked nodes' bytes")
        await opener.open(page)
        await ready()
        check(await dom().texts == expected, "reopening the written page shows the same text")
        let reLines = await lines(of: "저장할 <i>문구</i>\n두 번째 줄")
        check(reLines?.tops == postLines?.tops, "and the same line positions (\(reLines?.tops ?? []))")
        await capture("06-reopened")

        // Presenting the written page shows the same two lines.
        main.present(nil)
        for _ in 0..<50 where main.session == nil { await wait(100) }
        await wait(1500)
        if let player = main.session?.player {
            let shown = await lines(of: "저장할 <i>문구</i>\n두 번째 줄", in: player)
            check(shown?.wrapped == true && (shown?.tops.count ?? 0) >= 2, "the presentation shows the line break too (\(shown?.tops.count ?? 0) lines)")
        } else { check(false, "the presentation starts") }
        main.session?.stop()
        await wait(800)

        // Editing it again: the break is removed, the span is kept once, nothing doubles.
        await ready()
        guard main.inspector.textViews.indices.contains(picked) else { check(false, "the reopened row"); exit(1) }
        replaceAll(row(picked), "다시 고친 한 줄 & <u>")
        await wait(300)
        // No forced break left: the text takes as many lines as it does with breaks collapsed
        // (it may still wrap at the slide's width).
        let oneLine = await lines(of: "다시 고친 한 줄 & <u>")
        let collapsed = await lines(of: "다시 고친 한 줄 & <u>", collapsed: true)
        check(oneLine != nil && oneLine?.tops == collapsed?.tops,
              "with the break removed the text has no forced break on the stage (\(oneLine?.tops ?? []) / \(collapsed?.tops ?? []))")
        check(await main.saveIfNeeded(), "the edit again saves")
        await main.writeOrigin()
        check(bytes(page).components(separatedBy: "data-remarp-breaks").count == 2
              && bytes(page).contains("inherit\">다시 고친 한 줄 &amp; &lt;u&gt;</span>"), "writing it again keeps one span and the text as text")

        // Changing slides with unsaved text saves it first.
        await opener.open(page)
        await ready()
        guard let base = main.deck, base.slides.count == 2 else { check(false, "the page deck reopens with two slides"); exit(1) }
        var want0 = base.slides[0].texts.map(\.text), want1 = base.slides[1].texts.map(\.text)
        replaceAll(row(sameRows[3]), "슬라이드를 바꾸기 전")
        want0[sameRows[3]] = "슬라이드를 바꾸기 전"
        main.selectSlide(1)
        for _ in 0..<50 where main.position != 1 { await wait(100) }
        check(main.deck?.slides[0].texts[sameRows[3]].text == "슬라이드를 바꾸기 전", "a slide change saves the unsaved text")
        await ready()
        /// The slide the stage itself shows, read in the page's world.
        @MainActor func stageSlide() async -> Int? {
            (try? await main.stage.deckView.evaluateJavaScript("\(DeckJS.api).currentSlide") as? NSNumber)?.intValue
        }
        /// The window, its inspector and the stage all on slide `k`, after the reload has settled.
        @MainActor func onSlide(_ k: Int) async -> String? {
            await wait(2000)
            let shown = await stageSlide()
            return main.position == k && main.inspector.buffer?.index == k && shown == k ? nil
                : "position \(main.position) buffer \(main.inspector.buffer?.index ?? -1) stage \(shown ?? -1) picker \(main.picker.mapping)"
        }
        let settled = await onSlide(1)
        check(settled == nil, "after the save's reload the window, inspector and stage stay on slide 1 \(settled ?? "")")
        check(await visibleTexts() == ["두 번째", same], "the stage shows the second slide (\(await visibleTexts()))")
        // (1) The same text on two slides: typing on slide 1 changes slide 1's node only.
        let second = await dom().texts
        guard main.inspector.buffer?.index == 1, main.inspector.textViews.indices.contains(1) else { check(false, "slide 1's rows"); exit(1) }
        replaceAll(row(1), "다른 슬라이드")
        await wait(300)
        let afterSwitch = await dom().texts
        var wantSwitch = second
        if let last = wantSwitch.lastIndex(of: same) { wantSwitch[last] = "다른 슬라이드" }
        check(afterSwitch == wantSwitch && main.picker.node(forRow: 1) != nil,
              "with the same text on two slides an update lands on the shown slide's node only \(afterSwitch.filter { $0.count < 20 })")
        if afterSwitch != wantSwitch {
            let listed = try? await main.stage.deckView.callAsyncJavaScript("return window.__rpEdit ? __rpEdit.listed() : null",
                                                                            arguments: [:], in: nil, contentWorld: EditPick.world)
            print("     slide switch: picker \(main.picker.mapping); buffer \(main.inspector.buffer?.index ?? -1) position \(main.position); stage \(String(describing: listed))")
        }
        // (2) and (3) Fast switching: slide 1's unsaved edit is kept (saved on the way), slide 0 is
        // edited and left at once, and every step changes only the slide that was chosen.
        want1[1] = "다른 슬라이드"
        main.selectSlide(0)
        for _ in 0..<500 where main.position != 0 || main.inspector.buffer?.index != 0 { await wait(10) }
        check(main.deck?.slides[1].texts.map(\.text) == want1 && main.deck?.slides[0].texts.map(\.text) == want0,
              "leaving slide 1 keeps its unsaved edit, saved into slide 1 only")
        guard main.inspector.buffer?.index == 0, main.inspector.textViews.indices.contains(sameRows[0]) else { check(false, "slide 0's rows after a fast switch"); exit(1) }
        replaceAll(row(sameRows[0]), "빠른 전환")
        want0[sameRows[0]] = "빠른 전환"
        main.selectSlide(1)
        for _ in 0..<500 where main.position != 1 { await wait(10) }
        await ready()
        let fast = await onSlide(1)
        check(fast == nil, "after a fast switch the window, inspector and stage are on slide 1 \(fast ?? "")")
        check(main.deck?.slides[0].texts.map(\.text) == want0 && main.deck?.slides[1].texts.map(\.text) == want1,
              "the fast switch saved slide 0's edit into slide 0 only and kept slide 1's")
        check(main.inspector.buffer?.texts == want1, "slide 1's editors show its saved edit (\(main.inspector.buffer?.texts ?? []))")
        check(await visibleTexts() == ["두 번째", "다른 슬라이드"], "the preview of slide 1 shows its own edit (\(await visibleTexts()))")
        guard main.inspector.textViews.indices.contains(1) else { check(false, "slide 1's rows after a fast switch"); exit(1) }
        let beforeFast = await dom().texts
        replaceAll(row(1), "마지막 한 번")
        want1[1] = "마지막 한 번"
        await wait(300)
        let fastDom = await dom().texts
        var wantFast = beforeFast
        if let last = wantFast.lastIndex(of: "다른 슬라이드") { wantFast[last] = "마지막 한 번" }
        check(beforeFast.filter { $0 == "다른 슬라이드" }.count == 1 && fastDom == wantFast, "the preview changes slide 1's node only (\(fastDom.filter { $0.count < 20 }))")
        check(await main.saveIfNeeded(), "the last edit saves")
        await main.writeOrigin()
        await opener.open(page)
        await ready()
        check(main.deck?.slides[0].texts.map(\.text) == want0 && main.deck?.slides[1].texts.map(\.text) == want1,
              "reopened, each slide has only its own edits (\(main.deck?.slides[1].texts.map(\.text) ?? []))")

        // ---- An HTML page Remarp did not build: the same text on two slides.
        let generalOriginal = bytes(general)
        await opener.open(general)
        guard let g = main.deck, g.isForeignPage else {
            check(false, "the general page opens editable (\(main.deck?.kind ?? "none"), \(main.deck?.notice ?? ""), \(main.deck?.reason ?? ""))"); exit(1)
        }
        let repeated = "세 클러스터를 순서대로 올립니다."
        main.showSlide(3)
        await ready()
        guard let rep = await point(of: repeated, 0) else { check(false, "the last slide's copy is shown"); exit(1) }
        await click(rep)
        let gRow = g.slides[3].texts.firstIndex { $0.text == repeated }
        check(gRow != nil && main.inspector.selectedRow == gRow, "on a general page the click picks the shown slide's row")
        let gBefore = await dom().texts
        replaceAll(row(gRow ?? 0), "마지막 장만 고침")
        await wait(300)
        let gNow = await dom().texts
        let firstCopy = gBefore.firstIndex(of: repeated)!
        check(gNow[firstCopy] == repeated && gNow.contains("마지막 장만 고침"), "the first slide's copy is left alone")
        await capture("07-general-html")
        check(await main.saveIfNeeded(), "the general page saves")
        await main.writeOrigin()
        let gWant = generalOriginal.replacingOccurrences(of: "<h2>Q&amp;A</h2>\n    <p>\(repeated)</p>", with: "<h2>Q&amp;A</h2>\n    <p>마지막 장만 고침</p>")
        check(bytes(general) == gWant, "the general page's write changes only that node")

        // ---- A Markdown deck: the picked text is selected in the source.
        await opener.open(md)
        await ready()
        guard let mdPoint = await point(of: "같은 줄입니다.", 1) else { check(false, "the Markdown list copy is shown"); exit(1) }
        await click(mdPoint)
        let source = main.inspector.source.string as NSString
        let picked2 = main.inspector.source.selectedRange()
        let firstAt = source.range(of: "같은 줄입니다.")
        check(source.substring(with: picked2) == "같은 줄입니다." && picked2.location > firstAt.location,
              "on a Markdown deck the second copy is selected in the source")
        check(main.window?.firstResponder === main.inspector.source, "the cursor moves into the source")
        // The outline is where the text is on screen (zoomed slide content included).
        let mdMark = main.stage.pickOverlay.mark?.first
        let mdSeen = await renderedBox(of: "같은 줄입니다.", 1)
        check(mdMark != nil && mdSeen != nil && abs(mdMark!.midX - mdSeen!.midX) < 8 && abs(mdMark!.midY - mdSeen!.midY) < 8,
              "the outline sits on the rendered text (outline \(mdMark.map { "\($0)" } ?? "none"), rendered \(mdSeen.map { "\($0)" } ?? "none"), clicked \(mdPoint))")
        await capture("08-markdown")

        // Markdown live preview: the selected run changes on the stage before saving; IME too.
        let mdBefore = await visibleTexts()
        let mdOriginal = bytes(md)
        let src = main.inspector.source
        src.insertText("바뀐 줄입니다", replacementRange: picked2)
        await wait(300)
        var mdWant = mdBefore
        let secondCopy = mdBefore.indices.filter { mdBefore[$0] == "같은 줄입니다." }[1]
        mdWant[secondCopy] = "바뀐 줄입니다"
        let mdNow = await visibleTexts()
        check(mdNow == mdWant, "a Markdown text edit shows on the stage at once, in that copy only (\(mdNow))")
        src.setMarkedText("ㅎ", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        await wait(300)
        check(src.hasMarkedText() && main.window?.firstResponder === src, "the composition survives the Markdown preview")
        src.insertText("하", replacementRange: NSRange(location: NSNotFound, length: 0))
        await wait(300)
        mdWant[secondCopy] = "바뀐 줄입니다하"
        let mdCommitted = await visibleTexts()
        check(mdCommitted == mdWant && bytes(md) == mdOriginal, "the committed text shows; the source file is not written (\(mdCommitted))")
        await capture("09-markdown-live")
        // A structural edit (emphasis) waits for the save, and says so.
        src.insertText(" **굵게**", replacementRange: NSRange(location: (src.string as NSString).length, length: 0))
        await wait(300)
        let structural = await visibleTexts()
        check(main.picker.sourceStale && structural == mdWant, "a structural edit is left to the save (stale \(main.picker.sourceStale), \(structural))")
        main.revertEdits()
        await wait(400)
        check(await visibleTexts() == mdBefore && !main.picker.sourceStale, "reverting puts the Markdown slide back")
        src.insertText("저장할 줄입니다", replacementRange: (src.string as NSString).range(of: "다른 줄"))
        await wait(300)
        check(await main.saveIfNeeded(), "the Markdown edit saves")
        await ready()
        let mdSaved = await dom().texts
        check(bytes(md) == mdOriginal && mdSaved.contains("저장할 줄입니다"), "after the save the stage shows the same text; the import's source stays as it was")

        // Closing the inspector gives the stage its clicks back; presenting leaves picking off.
        main.inspectorItem.isCollapsed = true
        await wait(300)
        check(main.stage.pickOverlay.isHidden && main.stage.pickOverlay.hitTest(NSPoint(x: 20, y: 20)) == nil && !main.picker.active,
              "with the inspector closed the overlay is gone")
        main.inspectorItem.isCollapsed = false
        await wait(300)
        main.present(nil)
        for _ in 0..<50 where main.session == nil { await wait(100) }
        check(main.session != nil && !main.picker.active && main.stage.pickOverlay.isHidden, "presenting turns picking off")
        main.session?.stop()
        await wait(800)
        check(main.picker.active, "picking comes back after the presentation")


        // ---- A Korean subtitle: Return and Shift+Return as real key events through the app.
        await opener.open(subtitlePage)
        await ready()
        /// The subtitle's lines on a stage: where "(" starts against the first character, the
        /// paragraph's bottom against the block below it and the slide's bottom.
        @MainActor func subtitleLayout(in view: WKWebView? = nil) async -> [String: Double]? {
            let js = """
            const w = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
            for (let n = w.nextNode(); n; n = w.nextNode()) {
              if (n.data.trim() !== text) continue;
              // Line boxes of the text before and after the break (a one-character range at a line
              // start can report the previous line's end in WebKit).
              const boxes = (a, b) => { const r = document.createRange(); r.setStart(n, a); r.setEnd(n, b);
                                        return [...r.getClientRects()].filter(x => x.width > 0); };
              const lead = n.data.length - n.data.trimStart().length, br = n.data.indexOf('\\n');
              const before = boxes(lead, br), after = boxes(br + 1, n.data.trimEnd().length);
              if (!before.length || !after.length) return null;
              const first = before[0], last = before[before.length - 1], paren = after[0];
              const r = document.createRange(); r.selectNodeContents(n);
              const tops = new Set([...r.getClientRects()].filter(b => b.width > 0).map(b => Math.round(b.top)));
              const p = n.parentElement.closest('p'), slide = p.closest('.slide');
              const below = p.parentElement.querySelector('div');
              return { lines: tops.size, firstLeft: first.left, firstTop: first.top, parenLeft: paren.left, parenTop: paren.top,
                       lastTop: last.top, pBottom: p.getBoundingClientRect().bottom, belowTop: below.getBoundingClientRect().top,
                       slideBottom: slide.getBoundingClientRect().bottom };
            }
            return null;
            """
            return try? await (view ?? main.stage.deckView).callAsyncJavaScript(js, arguments: ["text": subtitleBroken], in: nil, contentWorld: .page) as? [String: Double]
        }
        /// The break is shown: "(" starts a line below "…앞에서", at the paragraph's left edge. The
        /// first part may itself wrap at the deck's 53% width; that is the deck's layout, reported
        /// in the line-box count, not a break the edit added.
        func twoLines(_ l: [String: Double]?) -> Bool {
            guard let l, let pt = l["parenTop"], let lt = l["lastTop"], let pl = l["parenLeft"], let fl = l["firstLeft"] else { return false }
            return pt > lt + 1 && abs(pl - fl) < 2
        }
        func layoutNote(_ l: [String: Double]?) -> String {
            guard let l else { return "not found" }
            let overlap = (l["pBottom"] ?? 0) > (l["belowTop"] ?? 0) ? "overlaps the block below" : "clear of the block below"
            let clipped = (l["pBottom"] ?? 0) > (l["slideBottom"] ?? 0) ? ", clipped by the slide" : ""
            return "\(Int(l["lines"] ?? 0)) line boxes, \(overlap) (p bottom \(Int(l["pBottom"] ?? 0)), below top \(Int(l["belowTop"] ?? 0)))\(clipped); "
                + "first \(l["firstLeft"] ?? -1),\(l["firstTop"] ?? -1) 서 top \(l["lastTop"] ?? -1) ( \(l["parenLeft"] ?? -1),\(l["parenTop"] ?? -1)"
        }
        guard let subPoint = await point(of: subtitle, 0) else { check(false, "the subtitle is on the stage"); exit(1) }
        await click(subPoint)
        guard let subRow = main.inspector.selectedRow else {
            check(false, "clicking the subtitle selects its editor (clicked \(subPoint) in \(main.stage.deckView.bounds.size); \(main.picker.lastMessage ?? "no message"); \(main.picker.mapping))")
            exit(1)
        }
        let sv = row(subRow)
        check(main.window?.firstResponder === sv && sv.string == subtitle, "clicking the subtitle focuses its editor")
        let cut = (subtitle as NSString).range(of: " (Claude")
        /// Return as the keyboard sends it, through the app's whole event path (menus, the window's
        /// key equivalents, the text view), to this app's own window.
        @MainActor func sendReturn(_ flags: NSEvent.ModifierFlags) -> Bool {
            guard let window = main.window else { return false }
            var menuTook = false
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                guard let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil, characters: "\r",
                                               charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36) else { return false }
                if type == .keyDown { menuTook = app.mainMenu?.performKeyEquivalent(with: e) == true }
                if !menuTook { app.sendEvent(e) }
            }
            return !menuTook
        }
        for (flags, name) in [(NSEvent.ModifierFlags(), "Return"), (NSEvent.ModifierFlags.shift, "Shift+Return")] {
            replaceAll(sv, subtitle)
            await endOfUserAction(sv)
            sv.setSelectedRange(NSRange(location: cut.location, length: 1))
            check(sendReturn(flags), "\(name) is not taken by a menu")
            await wait(300)
            check(sv.string == subtitleBroken, "\(name) in the subtitle inserts a line break (\(sv.string.debugDescription))")
            check(main.window?.firstResponder === sv, "\(name) leaves the cursor in the editor")
            let l = await subtitleLayout()
            check(twoLines(l), "\(name): the stage shows \"…막을 것은 앞에서\" and \"(Claude Code …)\" as two lines (\(layoutNote(l)))")
        }
        // Korean input: the input method commits the syllable first; Return then breaks the line.
        // (The check cannot drive the system Korean input method itself.)
        replaceAll(sv, subtitle)
        await endOfUserAction(sv)
        sv.setSelectedRange(NSRange(location: cut.location, length: 1))
        sv.setMarkedText("ㄱ", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        check(sv.hasMarkedText(), "a composition is in progress in the subtitle")
        sv.insertText("ㄱ", replacementRange: NSRange(location: NSNotFound, length: 0))
        check(!sv.hasMarkedText() && sv.string.contains("앞에서ㄱ(Claude"), "the composition commits in place")
        check(sendReturn([]), "Return after the composition is not taken by a menu")
        await wait(300)
        check(sv.string == subtitleBroken.replacingOccurrences(of: "앞에서\n", with: "앞에서ㄱ\n"),
              "Return after the composition inserts a line break (\(sv.string.debugDescription))")
        // A multi-line paste over the whole text.
        let subBoard = NSPasteboard(name: NSPasteboard.Name("remarp.edit-select-check.\(UUID().uuidString)"))
        subBoard.clearContents()
        subBoard.setString(subtitleBroken, forType: .string)
        replaceAll(sv, subtitle)
        await endOfUserAction(sv)
        sv.selectAll(nil)
        _ = sv.readSelection(from: subBoard)
        subBoard.releaseGlobally()
        await wait(300)
        check(sv.string == subtitleBroken, "a two-line paste keeps its line break")
        let previewLayout = await subtitleLayout()
        check(twoLines(previewLayout), "the pasted subtitle shows as two lines (\(layoutNote(previewLayout)))")
        log["subtitlePreview"] = layoutNote(previewLayout)
        await capture("10-subtitle-preview")
        // Saved, written back, reopened and presented: still two lines.
        check(await main.saveIfNeeded(), "the subtitle saves")
        await ready()
        let savedLayout = await subtitleLayout()
        check(twoLines(savedLayout), "after the save the subtitle is two lines (\(layoutNote(savedLayout)))")
        await main.writeOrigin()
        check(bytes(subtitlePage).contains("<span data-remarp-breaks style=\"all:unset;white-space:pre-line;text-wrap-mode:inherit\">키는 나눠 주지 않고, 정책은 파일로, 막을 것은 앞에서\n(Claude Code v2.1.319, Bedrock 기준)</span></p>"),
              "the written subtitle holds the line break in the span")
        await opener.open(subtitlePage)
        await ready()
        let reopenedLayout = await subtitleLayout()
        check(twoLines(reopenedLayout), "the reopened subtitle is two lines (\(layoutNote(reopenedLayout)))")
        log["subtitleReopened"] = layoutNote(reopenedLayout)
        await capture("11-subtitle-reopened")
        main.present(nil)
        for _ in 0..<50 where main.session == nil { await wait(100) }
        await wait(1500)
        if let player = main.session?.player {
            let shown = await subtitleLayout(in: player)
            check(twoLines(shown), "the presentation shows the subtitle as two lines (\(layoutNote(shown)))")
            log["subtitlePresented"] = layoutNote(shown)
        } else { check(false, "the subtitle deck presents") }
        main.session?.stop()
        await wait(800)

        // Keep the same user-positioned divider through a complete home → page → home cycle.
        check(await opener.goHome(), "presentation returns to home")
        main.window?.setContentSize(NSSize(width: 1024, height: 681))
        await wait(350)
        @MainActor func checkWindow(_ label: String) {
            main.window?.contentView?.layoutSubtreeIfNeeded()
            let width = main.window?.contentView?.bounds.width ?? 0
            let sidebar = main.sidebar.view.bounds.width
            log[label] = ["width": width, "sidebar": sidebar, "gallery": main.sidebar.gallery.bounds.width]
            let hasSidebar = main.split.splitViewItems.contains(main.sidebarItem)
            let expected = main.deck == nil ? !hasSidebar : hasSidebar && abs(sidebar - 160) <= 1
            check(abs(width - 1024) <= 1 && expected,
                  "\(label): 1024 window and 160 divider stay fixed (\(width), \(sidebar))")
        }
        checkWindow("beforePage")
        await opener.open(page)
        main.inspectorItem.isCollapsed = false
        await ready()
        check(main.deck?.isPage == true && !main.inspector.rows.isEmpty, "the page inspector reopened for the transition check")
        main.split.splitView.setPosition(160, ofDividerAt: 0)
        await wait(350)
        checkWindow("editingPage")
        check(await opener.goHome(), "editing returns to home")
        await wait(350)
        checkWindow("afterPage")
        check(main.sidebar.gallery.bounds.width > 900, "the restored catalog fills the home window")
        log["failures"] = failures
        if let evidence, let data = try? JSONSerialization.data(withJSONObject: log, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: evidence.appendingPathComponent("edit-select.json"))
        }
        print(failures == 0 ? "all checks passed" : "\(failures) checks failed")
        exit(failures == 0 ? 0 : 1)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 300) { print("FAIL timeout"); exit(1) }
}
NSApplication.shared.run()
