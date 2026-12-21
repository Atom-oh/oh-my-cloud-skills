// The pre-publish check in the final confirmation: the real core and compile.py score synthetic
// audience folders (REMARP_COMPILE_PY points at the checkout), each first opened in the offscreen
// browser from the core's loopback server, and a failing core never blocks.
import AppKit
import Foundation

@MainActor
func checkPublishQuality() async throws {
    let work = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: work) }
    let previousNotes = NoteOverrides.store
    NoteOverrides.store = UserDefaults(suiteName: "remarp.publish-quality-check.\(UUID().uuidString)")!
    defer { NoteOverrides.store = previousNotes }
    let note = "이 장에서는 핵심 개념을 한 문장으로 소개하고 다음 장으로 넘어갑니다."
    // Enough text per slide (over 40 characters) that the deck is not reported as nearly empty.
    let list = "<ul><li>첫째 요점을 짧게 적습니다</li><li>둘째 요점도 짧게 적습니다</li><li>셋째 요점으로 마무리합니다</li></ul>"

    // The loopback server serves <library>/<id>/<generation>/public, ids being 32 lowercase hex digits.
    let library = URL(fileURLWithPath: ProcessInfo.processInfo.environment["REMARP_LIBRARY"] ?? work.path)
    func hexID() -> String { UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "") }
    var made = [URL]()
    defer { for folder in made { try? FileManager.default.removeItem(at: folder) } }

    func deck(_ name: String, _ bodies: [String], notes: [String], editable: Bool = true, head: String = "",
              attributes: String = "", files: [String: Data] = [:]) throws -> (URL, Deck) {
        let id = hexID()
        made.append(library.appendingPathComponent(id))
        let root = library.appendingPathComponent(id).appendingPathComponent(hexID()).appendingPathComponent("public")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let slides = bodies.enumerated().map {
            "<section class=\"slide\"\(attributes)><h2>요점 \($0.offset + 1)</h2>\($0.element)</section>"
        }
        let html = "<!DOCTYPE html><html lang=\"ko\"><head><meta charset=\"utf-8\"><title>덱</title>\(head)</head><body>" +
            slides.joined() + "</body></html>"
        try Data(html.utf8).write(to: root.appendingPathComponent("index.html"))
        for (path, data) in files {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        let rows = zip(bodies.indices, notes).map { ["title": "요점 \($0.0 + 1)", "notes": $0.1] as [String: Any] }
        let draft = try Deck(["id": name, "generation": "one", "entry": root.appendingPathComponent("index.html").path,
                              "title": name, "editable": editable, "slides": rows] as [String: Any])
        return (root, draft)
    }

    // A clean deck through the real core and compile.py.
    let (cleanRoot, clean) = try deck("clean", Array(repeating: list, count: 6), notes: Array(repeating: note, count: 6))
    let cleanOutcome = await PublishCheck.run(folder: cleanRoot, draft: clean)
    guard case .scored(let good) = cleanOutcome else {
        check(false, "the core scores a clean audience folder: \(cleanOutcome)")
        return
    }
    check(good.grade == "good" && good.score >= 85 && good.slides == 6 && good.critical == 0,
          "a clean deck scores in the good band (\(good.score))")

    let cleanRender = await PublishRender.measure(folder: cleanRoot)
    check(cleanRender.measured && cleanRender.total == 6 && cleanRender.visible == 6 && cleanRender.errors == 0,
          "the offscreen browser shows every slide of a plain deck (\(cleanRender))")

    // A deck runtime that shows one slide at a time: walked slide by slide, every one shows.
    let runtime = """
    window.deck = { slides: [], currentSlide: 0, get totalSlides() { return this.slides.length; },
      showSlide(i) { this.slides.forEach((s, n) => s.classList.toggle('active', n === i)); this.currentSlide = i; } };
    document.addEventListener('DOMContentLoaded', () => { deck.slides = Array.from(document.querySelectorAll('.slide')); deck.showSlide(0); });
    """
    let paged = "<style>.slide{display:none}.slide.active{display:block}</style><script src=\"common/slide-framework.js\"></script>"
    let (runtimeRoot, runtimeDeck) = try deck("runtime", Array(repeating: list, count: 6), notes: Array(repeating: note, count: 6),
                                              head: paged, files: ["common/slide-framework.js": Data(runtime.utf8)])
    let walked = await PublishRender.measure(folder: runtimeRoot)
    check(walked.measured && walked.total == 6 && walked.visible == 6 && walked.hidden.isEmpty,
          "a one-slide-at-a-time deck is walked through its runtime (\(walked))")
    // A long deck is still walked within the limit: the pause per slide shrinks with its size.
    let (longRoot, _) = try deck("long", Array(repeating: "<p>짧은 본문</p>", count: 400), notes: Array(repeating: note, count: 400),
                                 head: paged, files: ["common/slide-framework.js": Data(runtime.utf8)])
    let longStart = Date()
    let long = await PublishRender.measure(folder: longRoot)
    check(long.measured && long.total == 400 && long.visible == 400,
          "a 400-slide deck is measured within the limit (\(long.measured), \(long.visible)/\(long.total), " +
          "\(String(format: "%.1f", Date().timeIntervalSince(longStart))) s)")
    if case .scored(let shown) = await PublishCheck.run(folder: runtimeRoot, draft: runtimeDeck) {
        check(shown.grade == "good" && !shown.partial && !shown.findings.contains { $0.rule.hasPrefix("render_") },
              "a deck whose runtime shows every slide stays good (\(shown.score))")
    } else {
        check(false, "the core scores a deck with a runtime")
    }

    // The same deck whose runtime fails: the static check sees a script, the browser sees nothing.
    let (failingRoot, failing) = try deck("failing", Array(repeating: list, count: 6), notes: Array(repeating: note, count: 6),
                                          head: paged, files: ["common/slide-framework.js": Data("throw new Error('x');".utf8)])
    let dark = await PublishRender.measure(folder: failingRoot)
    check(dark.measured && dark.visible == 0 && dark.errors >= 1, "a failing runtime shows no slide and raises an error (\(dark))")
    if case .scored(let blankScreen) = await PublishCheck.run(folder: failingRoot, draft: failing) {
        check(blankScreen.grade == "risk" && blankScreen.score <= 30 && blankScreen.findings.contains { $0.rule == "render_blank" }
              && blankScreen.findings.contains { $0.rule == "script_error" },
              "a deck the browser shows blank is risk at 30 or less (\(blankScreen.score))")
    } else {
        check(false, "the core scores a deck with a failing runtime")
    }

    // An empty runtime file is caught statically as well.
    let (emptyRoot, emptyRuntime) = try deck("empty-runtime", Array(repeating: list, count: 6), notes: Array(repeating: note, count: 6),
                                             head: paged, files: ["common/slide-framework.js": Data()])
    if case .scored(let emptied) = await PublishCheck.run(folder: emptyRoot, draft: emptyRuntime) {
        check(emptied.score <= 30 && emptied.findings.contains { $0.rule == "empty_script" }
              && emptied.findings.contains { $0.rule == "render_blank" },
              "a zero-byte runtime is risk, statically and on screen (\(emptied.score))")
    } else {
        check(false, "the core scores a deck with an empty runtime")
    }

    // Every slide hidden by its own attribute, with no script: nothing shows.
    let (hiddenRoot, _) = try deck("hidden", Array(repeating: list, count: 6), notes: Array(repeating: note, count: 6),
                                   attributes: " hidden")
    let unseen = await PublishRender.measure(folder: hiddenRoot)
    check(unseen.measured && unseen.visible == 0, "slides hidden by an attribute do not count as shown (\(unseen))")

    // A zero-byte image loads but does not decode.
    let (imageRoot, _) = try deck("image", ["<img src=\"a.png\" alt=\"그림\">"] + Array(repeating: list, count: 5),
                                  notes: Array(repeating: note, count: 6), files: ["a.png": Data()])
    let pictured = await PublishRender.measure(folder: imageRoot)
    check(pictured.measured && pictured.brokenImages == 1, "an image that does not decode is counted (\(pictured))")

    // A compiler index of block pages is measured block by block.
    let blockHTML = { (count: Int) -> Data in
        Data(("<!DOCTYPE html><html><head><meta charset=\"utf-8\">\(paged)</head><body>" +
              (0..<count).map { "<section class=\"slide\"><h2>블록 \($0)</h2>\(list)</section>" }.joined() + "</body></html>").utf8)
    }
    let (hubRoot, _) = try deck("hub", [], notes: [], files: [
        "a.html": blockHTML(2), "b.html": blockHTML(3), "common/slide-framework.js": Data(runtime.utf8),
    ])
    let manifest = "<script type=\"application/json\" id=\"remarp-local-blocks\">[{\"path\":\"a.html\",\"count\":2},{\"path\":\"b.html\",\"count\":3}]</script>"
    try Data(("<!DOCTYPE html><html><body><a class=\"block-card\" href=\"a.html\">A</a><a class=\"block-card\" href=\"b.html\">B</a>" +
              manifest + "</body></html>").utf8).write(to: hubRoot.appendingPathComponent("index.html"))
    let hub = await PublishRender.measure(folder: hubRoot)
    check(hub.measured && hub.total == 5 && hub.visible == 5, "a block index is measured through its block pages (\(hub))")

    // A page that never finishes is not measured, within the time limit, and never a pass.
    let (stuckRoot, stuck) = try deck("stuck", Array(repeating: list, count: 6), notes: Array(repeating: note, count: 6),
                                      head: "<script>while (true) {}</script>")
    let previousBudget = PublishRender.budget
    PublishRender.budget = 3
    let stuckStart = Date()
    let stalled = await PublishRender.measure(folder: stuckRoot)
    let stuckTime = Date().timeIntervalSince(stuckStart)
    PublishRender.budget = previousBudget
    check(!stalled.measured && stalled.reason == "timeout" && stuckTime < 6,
          "a page that never finishes times out as not measured (\(stalled), \(String(format: "%.1f", stuckTime)) s)")
    let previousRenderer = PublishCheck.renderer
    defer { PublishCheck.renderer = previousRenderer }
    PublishCheck.renderer = { _ in .unmeasured("timeout") }
    if case .scored(let unmeasured) = await PublishCheck.run(folder: stuckRoot, draft: stuck) {
        check(unmeasured.score < 85 && unmeasured.partial && unmeasured.findings.contains { $0.rule == "render_unmeasured" },
              "a browser check that timed out keeps the deck from good (\(unmeasured.score))")
    } else {
        check(false, "the core scores a deck whose browser check timed out")
    }
    PublishCheck.renderer = previousRenderer

    // The result applies only to the files it read: a changed file needs a new check.
    let checkedBundle = await PublishCheck.checked(folder: cleanRoot, draft: clean)
    let before = try AudienceFile.snapshot(cleanRoot)
    check(PublishCheck.matches(checkedBundle, before), "a check matches the unchanged upload snapshot")
    try Data("<!DOCTYPE html><html><body><p>바뀐 내용</p></body></html>".utf8).write(to: cleanRoot.appendingPathComponent("extra.html"))
    let after = try AudienceFile.snapshot(cleanRoot)
    check(!PublishCheck.matches(checkedBundle, after) && !PublishCheck.matches(CheckedBundle(outcome: checkedBundle.outcome, digest: nil), before),
          "a changed folder or an unread digest never matches")
    try FileManager.default.removeItem(at: cleanRoot.appendingPathComponent("extra.html"))

    // A seeded key and a missing note: critical, masked, and below the good band.
    let key = "AKIA" + String(repeating: "Q7ZR", count: 4)
    var bodies = Array(repeating: list, count: 6)
    bodies[2] = "<pre><code>aws_access_key_id = \(key)</code></pre>"
    let (riskRoot, risky) = try deck("risky", bodies, notes: [note, note, note, note, note, ""])
    let riskOutcome = await PublishCheck.run(folder: riskRoot, draft: risky)
    guard case .scored(let risk) = riskOutcome else {
        check(false, "the core scores a risky audience folder: \(riskOutcome)")
        return
    }
    check(risk.grade == "risk" && risk.critical >= 1 && risk.score < 85, "a seeded access key is critical (\(risk.score))")
    check(!risk.findings.contains { $0.message.contains(key) || $0.message.contains(String(key.dropFirst(4))) },
          "findings never carry the matched key")
    check(risk.findings.contains { $0.rule == "missing_notes" && $0.slides == [6] }, "the missing note names its slide")

    // A bundle that shows nothing is risk and held at the blank-screen cap, whatever the editor holds.
    let (blankRoot, blank) = try deck("blank", Array(repeating: list, count: 6), notes: Array(repeating: note, count: 6))
    try Data().write(to: blankRoot.appendingPathComponent("index.html"))
    let blankOutcome = await PublishCheck.run(folder: blankRoot, draft: blank)
    guard case .scored(let empty) = blankOutcome else {
        check(false, "the core scores a blank audience folder: \(blankOutcome)")
        return
    }
    check(empty.grade == "risk" && empty.score <= 30 && empty.findings.contains { $0.rule == "blank_page" },
          "a blank bundle is risk at 30 or less (\(empty.score))")

    // The request: presenter notes for every deck, the authored notes only when they ship.
    let markdown = PublishCheck.request(folder: cleanRoot, draft: clean, presenter: clean.slides)
    check(markdown["public_notes"] == nil && (markdown["slides"] as? [[String: Any]])?.count == 6,
          "a Markdown draft's private notes are not scanned as published text")
    let page = try Deck(["id": "page", "generation": "one", "entry": cleanRoot.appendingPathComponent("index.html").path,
                         "title": "page", "editable": true, "kind": "page",
                         "slides": [["title": "A", "notes": "공개 노트", "texts": [["text": "본문", "editable": true, "label": "p"]]]]]
                        as [String: Any])
    let pageRequest = PublishCheck.request(folder: cleanRoot, draft: page, presenter: page.slides)
    check((pageRequest["public_notes"] as? [String]) == ["공개 노트"]
          && ((pageRequest["slides"] as? [[String: Any]])?.first?["text"] as? String) == "본문",
          "a page deck's published notes are scanned and its text nodes stand in for the body")

    // The confirmation: same title and buttons, the score in the text and as a card.
    let target = try PublishTarget(slug: "demo", customer: nil)
    let choice = PublishChoice(target: target, existing: nil)
    let address = target.address(sessionBase)
    let plain = PublishConfirmation.confirmation(choice, address: address, draft: risky, count: 1, retry: false)
    let scored = PublishConfirmation.confirmation(choice, address: address, draft: risky, count: 1, retry: false, check: riskOutcome)
    check(plain.messageText == scored.messageText && plain.buttons.map(\.title) == scored.buttons.map(\.title),
          "the score changes neither the title nor the buttons")
    check(scored.informativeText.contains("게시 전 자동 점검 \(risk.score)점 (위험)") && scored.alertStyle == .critical,
          "the text leads with the score and a critical finding raises the alert style")
    let actions = scored.accessoryView as? PublishActions
    let plainActions = plain.accessoryView as? PublishActions
    check(plainActions?.quality == nil && actions?.quality != nil
          && (actions?.frame.height ?? 0) > (plainActions?.frame.height ?? 0),
          "the score card sits above the address only when a check ran")
    let card = actions?.quality
    check(card?.accessibilityLabel()?.contains("위험") == true && card?.lines.contains { $0.contains("AWS 액세스 키") } == true,
          "the card lists the critical finding for VoiceOver")
    if let card, let address = actions?.address {
        check(card.frame.minY >= address.frame.maxY && card.frame.maxY <= (actions?.frame.height ?? 0) + 0.5,
              "the card fits above the address inside the accessory")
    }
    let goodAlert = PublishConfirmation.confirmation(choice, address: address, draft: clean, count: 1, retry: false, check: cleanOutcome)
    check(goodAlert.alertStyle == .warning && goodAlert.informativeText.contains("(양호)"), "a good score keeps the usual style")

    // A failing or malformed core reply shows a notice and publishing continues.
    let previousRunner = PublishCheck.runner
    defer { PublishCheck.runner = previousRunner }
    PublishCheck.renderer = { _ in PublishRenderResult(measured: true, total: 6, visible: 6) }
    PublishCheck.runner = { _ in throw CoreError.failed("시간 초과: 20초 안에 끝나지 않았습니다.") }
    let failed = await PublishCheck.run(folder: cleanRoot, draft: clean)
    check(failed == .failed("점검이 제한 시간(20초) 안에 끝나지 않았습니다."), "a core error becomes a failed outcome")
    // An error's own text can quote a file name or a Python line: the card shows a fixed sentence.
    PublishCheck.runner = { _ in throw CoreError.failed("Python 실행 실패 (exit 1): \(key).js") }
    let quoted = await PublishCheck.run(folder: cleanRoot, draft: clean)
    let quotedCard = PublishQualityCard(quoted, width: 340)
    check(quoted == .failed("점검에 필요한 Python을 실행하지 못했습니다.")
          && !quotedCard.lines.joined().contains(String(key.dropFirst(4))),
          "a failure reason never repeats the error's text")
    let failedAlert = PublishConfirmation.confirmation(choice, address: address, draft: clean, count: 1, retry: false, check: failed)
    check(failedAlert.informativeText.contains("자동 점검을 실행하지 못했습니다") && failedAlert.messageText == plain.messageText
          && (failedAlert.accessoryView as? PublishActions)?.publish.isEnabled == true,
          "a failed check is reported and the publish button stays available")
    PublishCheck.runner = { _ in ["unexpected": true] as [String: Any] }
    let malformed = await PublishCheck.run(folder: cleanRoot, draft: clean)
    check(malformed == .failed("점검 결과를 읽지 못했습니다."), "a malformed reply is refused")
}
