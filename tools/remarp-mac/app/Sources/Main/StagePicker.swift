import AppKit
import WebKit

/// Links the stage and the inspector while the inspector is open: a click on a slide's text
/// selects its editor, the selected editor is outlined on the stage, and typing shows in the
/// slide at once (page decks). Nothing is written to a file until the user saves.
///
/// Every node list the stage reports carries a fresh token, and every pick, mark and live update
/// names the token it was made against, so after a reload, a slide change or a newer list an
/// older call changes nothing. Live updates go to the text node the row was aligned with, never
/// to another node with the same text.
@MainActor final class StagePicker {
    private unowned let main: MainWindowController
    /// The list the mapping below was made from: its token, deck generation and slide.
    private var token = ""
    private var generation = ""
    private var slide = -1
    /// Per DOM node, the slide and row it is (page decks).
    private var rowOf: [Int: (slide: Int, row: Int)] = [:]
    /// Per row of the shown slide, its DOM node (page decks).
    private var nodeOf: [Int: Int] = [:]
    /// The shown slide's DOM texts, for locating a Markdown deck's text in its source.
    private var texts: [String] = []
    /// Rows whose element collapses line breaks (page decks).
    private var collapses: Set<Int> = []
    /// Markdown decks: per DOM node, the range of the source (`source`, UTF-16) that it shows.
    /// Typing inside one range updates that node; an edit outside every range, or one that adds
    /// Markdown or HTML syntax, changes structure and shows only after saving (`sourceStale`).
    private var ranges: [Int: NSRange] = [:]
    private var source = ""
    private(set) var sourceStale = false
    /// Markdown decks: the node outlined after a pick, re-outlined as its text changes.
    private var markedNode: Int?
    /// Characters that make a text run render other than as typed in Markdown.
    private static let syntax = CharacterSet(charactersIn: "*_`[]<>&\\#|~!\n\r")
    /// The syntax characters that can combine with a neighbouring change (line breaks cannot).
    private static let marks = CharacterSet(charactersIn: "*_`[]<>&\\#|~!")
    /// Whether picking is on (the inspector is open on an editable deck, not presenting).
    private(set) var active = false
    /// Last outcome, for checks and the status bar.
    private(set) var lastMessage: String?
    /// The shown slide has more text nodes than the stage lists (20,000): picking is off there.
    private var tooMany = false

    init(main: MainWindowController) {
        self.main = main
        let overlay = main.stage.pickOverlay
        overlay.onPick = { [weak self] point in Task { await self?.pick(at: point) } }
        overlay.onScroll = { [weak self] in self?.scheduleMark() }
    }

    var isMapped: Bool { !token.isEmpty }
    /// For checks: the mapped list's token, slide and row-to-node map.
    var mapping: String { "token \(token.prefix(8)) slide \(slide) generation \(generation.prefix(8)) nodeOf \(nodeOf.sorted { $0.key < $1.key })" }
    /// The DOM node aligned with row `row` of the shown slide, for checks.
    func node(forRow row: Int) -> Int? { nodeOf[row] }

    private var mode: String {
        guard let deck = main.deck else { return "remarp" }
        return deck.isForeignPage ? "html" : "remarp"
    }

    /// Turn picking on or off from the inspector's state. Off hides the overlay so clicks,
    /// links and the deck's own controls reach the page as before.
    func update() {
        let on = main.deck?.editable == true && !main.inspectorItem.isCollapsed && main.session == nil
            && !main.isShowingEmptyState && main.stage.failure == nil
        active = on
        main.stage.pickOverlay.isHidden = !on
        if !on {
            main.stage.pickOverlay.mark = nil
            return
        }
        // One refresh per readiness, however many updates came before it.
        guard !refreshQueued else { return }
        refreshQueued = true
        main.stage.whenReady { [weak self] in
            self?.refreshQueued = false
            Task { await self?.refresh() }
        }
    }
    private var refreshQueued = false

    /// The stage was (re)loaded or moved to another slide: forget the old list.
    func invalidate() {
        token = ""
        rowOf = [:]
        nodeOf = [:]
        texts = []
        collapses = []
        ranges = [:]
        source = ""
        sourceStale = false
        markedNode = nil
        main.stage.pickOverlay.mark = nil
    }

    /// Read the shown slide's text nodes and align them with the core's rows. Afterwards the
    /// slide shows the inspector's unsaved text again and the selected row is marked.
    func refresh() async {
        guard active, main.stage.isReady, let deck = main.deck, let buffer = main.inspector.buffer else { return }
        let fresh = UUID().uuidString
        token = fresh
        let index = buffer.index
        let reply = try? await main.stage.deckView.callAsyncJavaScript(
            "return window.__rpEdit ? __rpEdit.nodes(mode, slide, token) : null",
            arguments: ["mode": mode, "slide": index, "token": fresh], in: nil, contentWorld: EditPick.world) as? [String: Any]
        // A save or reload may have started meanwhile: the list must be of the shown document.
        guard token == fresh, main.stage.isReady, main.deck?.generation == deck.generation,
              main.inspector.buffer?.index == index else {
            // The list was read for another state: forget it, so the next pick reads a new one.
            if token == fresh { token = "" }
            return
        }
        let dom = reply?["texts"] as? [String] ?? []
        let pre = reply?["pre"] as? [Bool] ?? []
        tooMany = reply?["tooMany"] as? Bool == true
        generation = deck.generation
        slide = index
        texts = dom
        rowOf = [:]
        nodeOf = [:]
        collapses = []
        if deck.isPage {
            // A page Remarp did not build lists its rows over the whole body; a Remarp page per slide.
            var rows: [(slide: Int, row: Int, text: String)] = []
            if deck.isForeignPage {
                for (s, item) in deck.slides.enumerated() {
                    rows += item.texts.enumerated().map { (s, $0.offset, $0.element.text) }
                }
            } else if deck.slides.indices.contains(index) {
                rows = deck.slides[index].texts.enumerated().map { (index, $0.offset, $0.element.text) }
            }
            for (d, r) in EditPick.align(dom: dom, rows: rows.map(\.text)).enumerated() {
                guard let r = r else { continue }
                rowOf[d] = (rows[r].slide, rows[r].row)
                if rows[r].slide == index {
                    nodeOf[rows[r].row] = d
                    if pre.indices.contains(d), !pre[d] { collapses.insert(rows[r].row) }
                }
            }
            main.inspector.setWrapsBreaks(collapses)
            await showAll()
        } else {
            mapSource(buffer.savedBodyText)
            await showAll()
        }
        await markSelected()
    }

    /// A click on the stage at `point` (CSS pixels of the deck view).
    func pick(at point: NSPoint) async {
        guard active else { return }
        if token.isEmpty { await refresh() }
        var reply = await hit(point)
        if reply?["stale"] as? Bool == true {
            await refresh()
            reply = await hit(point)
        }
        let overlay = main.stage.pickOverlay
        guard let found = reply, let d = (found["index"] as? NSNumber)?.intValue, d >= 0 else {
            overlay.mark = nil
            markedNode = nil
            report(tooMany ? "이 페이지는 텍스트 조각이 너무 많아(2만 개 초과) 미리보기에서 고를 수 없습니다. 오른쪽 편집기에서 고르세요."
                           : "편집할 텍스트가 없는 곳입니다.", keep: tooMany)
            return
        }
        overlay.mark = rect(found["rect"])
        guard let deck = main.deck else { return }
        if deck.isPage {
            guard let at = rowOf[d], at.slide == main.inspector.buffer?.index else {
                overlay.markIsMuted = true
                main.inspector.select(row: nil, focus: false)
                report("이 텍스트는 파일에서 찾지 못해 고칠 수 없습니다.", keep: true)
                return
            }
            let node = main.inspector.buffer?.textNodes[at.row]
            let editable = node?.editable == true
            overlay.markIsMuted = !editable
            main.inspector.select(row: at.row, focus: true)
            report(editable || node == nil ? nil : "이 텍스트는 읽기 전용입니다: \(InspectorViewController.readOnlyReason(node!))",
                   keep: true)
        } else {
            // Markdown: the same text, counted in the order the slide shows it, in the source.
            overlay.markIsMuted = false
            let text = texts.indices.contains(d) ? texts[d] : ""
            let ordinal = texts.prefix(d).filter { $0 == text }.count
            let current = main.inspector.source.string
            let tracked = sourceStale || source != current ? nil : ranges[d]
            let counted = tracked == nil ? EditPick.occurrence(of: text, ordinal, in: current) : nil
            let first = tracked == nil && counted == nil ? EditPick.occurrence(of: text, 0, in: current) : nil
            let range = tracked ?? counted ?? first
            main.inspector.selectSource(range, focus: true)
            markedNode = range == nil ? nil : d
            // Not found in the source: the outline is the read-only one, as on a page deck.
            overlay.markIsMuted = range == nil
            if range == nil {
                report("원본에서 이 텍스트를 찾지 못했습니다. 서식 기호 사이에 있을 수 있습니다.", keep: true)
            } else if first != nil {
                report("원본에서 같은 순서의 문구를 찾지 못해 첫 번째 문구를 골랐습니다. 위치를 확인하세요.", keep: true)
            } else {
                report(nil)
            }
        }
    }

    /// Show a pick's outcome in the status bar. A `keep` message (a pick that cannot be edited
    /// here) stays until the next pick and is announced to VoiceOver; others clear after 3 s.
    private func report(_ message: String?, keep: Bool = false) {
        // A save's own activity line ("저장 중…") is not replaced.
        guard !main.inspector.busy else { return }
        lastMessage = message
        main.setActivity(message)
        if let message = message, keep, let window = main.window {
            NSAccessibility.post(element: window, notification: .announcementRequested,
                                 userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
        if message != nil, !keep {
            let shown = message
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let self = self, self.lastMessage == shown, !self.main.inspector.busy else { return }
                self.lastMessage = nil
                self.main.setActivity(nil)
            }
        }
    }

    private func hit(_ point: NSPoint) async -> [String: Any]? {
        try? await main.stage.deckView.callAsyncJavaScript(
            "return window.__rpEdit ? __rpEdit.hit(x, y, token) : {stale: true}",
            arguments: ["x": Double(point.x), "y": Double(point.y), "token": token], in: nil,
            contentWorld: EditPick.world) as? [String: Any]
    }

    /// The per-line boxes the stage reported, or nil.
    private func rect(_ value: Any?) -> [NSRect]? {
        guard let list = value as? [[String: Any]] else { return nil }
        let boxes: [NSRect] = list.compactMap { r in
            guard let x = (r["x"] as? NSNumber)?.doubleValue, let y = (r["y"] as? NSNumber)?.doubleValue,
                  let w = (r["w"] as? NSNumber)?.doubleValue, let h = (r["h"] as? NSNumber)?.doubleValue else { return nil }
            return NSRect(x: x, y: y, width: w, height: h)
        }
        return boxes.isEmpty ? nil : boxes
    }

    /// Outline the inspector's selected row on the stage, or clear the outline.
    func markSelected() async {
        let overlay = main.stage.pickOverlay
        guard active, let row = main.inspector.selectedRow, let d = nodeOf[row] else {
            if main.deck?.isPage == true { overlay.mark = nil }
            return
        }
        let value = try? await main.stage.deckView.callAsyncJavaScript(
            "return window.__rpEdit ? __rpEdit.rect(i, token) : null",
            arguments: ["i": d, "token": token], in: nil, contentWorld: EditPick.world)
        guard main.inspector.selectedRow == row else { return }
        overlay.markIsMuted = main.inspector.buffer?.textNodes[row].editable != true
        overlay.mark = rect(value)
    }

    private var markPending = false
    private func scheduleMark() {
        guard !markPending else { return }
        markPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.markPending = false
            Task { await self?.markSelected() }
        }
    }

    /// Show row `row`'s current text in its node on the stage. The text is set as text, never
    /// parsed as markup. The token keeps an update made for one load or slide from landing on
    /// another; a row whose text matches the file puts the node back exactly as loaded.
    func show(row: Int, text: String) async {
        guard active, let buffer = main.inspector.buffer, buffer.isPage, buffer.index == slide,
              main.deck?.generation == generation, let d = nodeOf[row], buffer.textNodes.indices.contains(row),
              buffer.textNodes[row].editable else { return }
        // Only a node known to be this slide's row is written; otherwise the preview is left alone.
        // The stage is still on its way to this slide: the text shows once it is there.
        guard main.stageConfirmed else { return }
        guard main.position == buffer.index, rowOf[d].map({ $0.slide == buffer.index && $0.row == row }) ?? false else {
            report("미리보기의 슬라이드가 편집 중인 슬라이드와 달라 미리보기에 반영하지 않았습니다. 저장하면 편집한 슬라이드에만 씁니다.", keep: true)
            return
        }
        let original = EditPick.key(buffer.textNodes[row].text) == EditPick.key(text)
        let index = buffer.index, sent = token
        if await set(node: d, text: original ? nil : text, breaks: collapses.contains(row), slide: index) == false,
           main.inspector.buffer?.index == index, token == sent {
            report("미리보기의 슬라이드가 편집 중인 슬라이드와 달라 미리보기에 반영하지 않았습니다. 저장하면 편집한 슬라이드에만 씁니다.", keep: true)
            return
        }
        if main.inspector.selectedRow == row { scheduleMark() }
    }

    /// The stage has not shown the chosen slide for a while (a page that does not move): say once
    /// that typing does not show on it, until the next pick.
    func stageElsewhere() {
        guard active, lastMessage != Self.elsewhere else { return }
        report(Self.elsewhere, keep: true)
    }
    /// The stage reached the chosen slide after all: the notice above no longer holds.
    func stageArrived() {
        if lastMessage == Self.elsewhere { report(nil) }
    }
    static let elsewhere = "미리보기가 선택한 슬라이드로 넘어가지 않아 입력한 내용을 미리보기에 반영하지 않습니다. 저장하면 선택한 슬라이드에만 씁니다."

    /// False when the stage refused the write (another list, or a node outside slide `slide`).
    @discardableResult
    private func set(node d: Int, text: String?, breaks: Bool, slide index: Int) async -> Bool? {
        let reply = try? await main.stage.deckView.callAsyncJavaScript(
            "return window.__rpEdit ? __rpEdit.set(i, text, token, breaks, slide) : false",
            arguments: ["i": d, "text": text.map { $0 as Any } ?? NSNull(), "token": token, "breaks": breaks, "slide": index],
            in: nil, contentWorld: EditPick.world)
        return reply as? Bool
    }

    /// Give the inspector's buffer the rows of the mapped slide that collapse line breaks, after it
    /// was replaced on the same slide (a revert or a discarded edit).
    func syncBreaks() {
        guard let buffer = main.inspector.buffer, buffer.isPage, buffer.index == slide, isMapped,
              main.deck?.generation == generation else { return }
        main.inspector.setWrapsBreaks(collapses)
    }

    /// Show every row of the inspector's buffer on the stage: after a reload (unsaved text comes
    /// back), and after a revert (the file's text comes back). A Markdown deck shows its source
    /// as typed, or the saved text again.
    func showAll() async {
        guard let buffer = main.inspector.buffer else { return }
        if buffer.isPage {
            // A revert or discard replaces the buffer: give the new one the rows that collapse
            // breaks, so a break typed afterwards is saved in the span the stage shows.
            syncBreaks()
            for row in buffer.texts.indices where nodeOf[row] != nil {
                await show(row: row, text: buffer.texts[row])
            }
            return
        }
        guard isMapped, buffer.index == slide else { return }
        for d in ranges.keys.sorted() { await set(node: d, text: nil, breaks: false, slide: slide) }
        mapSource(buffer.savedBodyText)
        if buffer.body != buffer.savedBodyText { await showSource(buffer.body) }
    }

    /// Find each shown text of a Markdown slide in its saved source, in order.
    private func mapSource(_ saved: String) {
        ranges = [:]
        source = saved
        sourceStale = false
        let s = saved as NSString
        var from = 0
        for (d, text) in texts.enumerated() where !text.isEmpty {
            let found = s.range(of: text, options: [], range: NSRange(location: from, length: s.length - from))
            guard found.location != NSNotFound else { continue }
            ranges[d] = found
            from = NSMaxRange(found)
        }
    }

    /// The Markdown source changed to `new`: show a change inside one text run in that run's
    /// node at once. Anything else (a new paragraph, list item, emphasis, link) is left to the
    /// save, which rebuilds the slide; the status bar says so once.
    func showSource(_ new: String) async {
        guard active, isMapped, let buffer = main.inspector.buffer, !buffer.isPage, buffer.index == slide, main.position == slide,
              main.stageConfirmed,
              main.deck?.generation == generation else { return }
        if sourceStale { return }
        let old = source as NSString, now = new as NSString
        var head = 0
        while head < old.length, head < now.length, old.character(at: head) == now.character(at: head) { head += 1 }
        var tail = 0
        while tail < old.length - head, tail < now.length - head,
              old.character(at: old.length - 1 - tail) == now.character(at: now.length - 1 - tail) { tail += 1 }
        let a = head, b = old.length - tail, delta = now.length - old.length
        if delta == 0 && a >= b { return }
        guard let (d, r) = ranges.sorted(by: { $0.key < $1.key }).first(where: { $0.value.location <= a && b <= NSMaxRange($0.value) }),
              r.length + delta > 0 else { return stale() }
        let run = NSRange(location: r.location, length: r.length + delta)
        let text = now.substring(with: run)
        // Only the characters typed or deleted are tested: a run that already reads "Q&A" or
        // "안녕!" still previews a plain change elsewhere in it.
        let typed = now.substring(with: NSRange(location: a, length: b - a + delta))
        let removed = old.substring(with: NSRange(location: a, length: b - a))
        // A change right next to one (typing "amp;" after "&") may form syntax with it.
        let lo = max(0, a - 1), hi = min(now.length, a + typed.utf16.count + 1)
        let around = now.substring(with: NSRange(location: lo, length: hi - lo))
        // The run's own line end next to the change is not syntax: only typed or deleted breaks are.
        guard typed.rangeOfCharacter(from: Self.syntax) == nil, removed.rangeOfCharacter(from: Self.syntax) == nil,
              around.rangeOfCharacter(from: Self.marks) == nil,
              !text.trimmingCharacters(in: .whitespaces).isEmpty else { return stale() }
        for (k, other) in ranges where k != d && other.location >= NSMaxRange(r) {
            ranges[k] = NSRange(location: other.location + delta, length: other.length)
        }
        ranges[d] = run
        source = new
        await set(node: d, text: text == texts[d] ? nil : text, breaks: false, slide: slide)
        // The outline follows the run being typed in; typing elsewhere clears it.
        if markedNode == d {
            let value = try? await main.stage.deckView.callAsyncJavaScript(
                "return window.__rpEdit ? __rpEdit.rect(i, token) : null",
                arguments: ["i": d, "token": token], in: nil, contentWorld: EditPick.world)
            main.stage.pickOverlay.mark = rect(value)
        } else {
            markedNode = nil
            main.stage.pickOverlay.mark = nil
        }
    }

    private func stale() {
        markedNode = nil
        main.stage.pickOverlay.mark = nil
        sourceStale = true
        report("서식이나 줄 구조를 바꾼 내용은 저장하면 미리보기에 반영됩니다.")
    }
}
