// The pre-publish check in the final confirmation: the real core and compile.py score synthetic
// audience folders (REMARP_COMPILE_PY points at the checkout), and a failing core never blocks.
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

    func deck(_ name: String, _ bodies: [String], notes: [String], editable: Bool = true) throws -> (URL, Deck) {
        let root = work.appendingPathComponent(name).appendingPathComponent("public")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let slides = bodies.enumerated().map { "<section class=\"slide\"><h2>요점 \($0.offset + 1)</h2>\($0.element)</section>" }
        let html = "<!DOCTYPE html><html lang=\"ko\"><head><meta charset=\"utf-8\"><title>덱</title></head><body>" +
            slides.joined() + "</body></html>"
        try Data(html.utf8).write(to: root.appendingPathComponent("index.html"))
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
