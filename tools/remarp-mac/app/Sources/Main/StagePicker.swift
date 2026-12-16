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
    private var refreshing: Task<Void, Never>?
    /// Whether picking is on (the inspector is open on an editable deck, not presenting).
    private(set) var active = false
    /// Last outcome, for checks and the status bar.
    private(set) var lastMessage: String?

    init(main: MainWindowController) {
        self.main = main
        let overlay = main.stage.pickOverlay
        overlay.onPick = { [weak self] point in Task { await self?.pick(at: point) } }
        overlay.onScroll = { [weak self] in self?.scheduleMark() }
    }

    var isMapped: Bool { !token.isEmpty }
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
        main.stage.whenReady { [weak self] in Task { await self?.refresh() } }
    }

    /// The stage was (re)loaded or moved to another slide: forget the old list.
    func invalidate() {
        token = ""
        rowOf = [:]
        nodeOf = [:]
        texts = []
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
        guard token == fresh, main.deck?.generation == deck.generation, main.inspector.buffer?.index == index else { return }
        let dom = reply?["texts"] as? [String] ?? []
        generation = deck.generation
        slide = index
        texts = dom
        rowOf = [:]
        nodeOf = [:]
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
                if rows[r].slide == index { nodeOf[rows[r].row] = d }
            }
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
            report("편집할 텍스트가 없는 곳입니다.")
            return
        }
        overlay.mark = rect(found["rect"])
        guard let deck = main.deck else { return }
        if deck.isPage {
            guard let at = rowOf[d], at.slide == main.inspector.buffer?.index else {
                overlay.markIsMuted = true
                main.inspector.select(row: nil, focus: false)
                report("이 텍스트는 파일에서 찾지 못해 고칠 수 없습니다.")
                return
            }
            let editable = main.inspector.buffer?.textNodes[at.row].editable == true
            overlay.markIsMuted = !editable
            main.inspector.select(row: at.row, focus: true)
            report(editable ? nil : "이 텍스트는 읽기 전용입니다.")
        } else {
            // Markdown: the same text, counted in the order the slide shows it, in the source.
            overlay.markIsMuted = false
            let text = texts.indices.contains(d) ? texts[d] : ""
            let ordinal = texts.prefix(d).filter { $0 == text }.count
            let range = EditPick.occurrence(of: text, ordinal, in: main.inspector.source.string)
                ?? EditPick.occurrence(of: text, 0, in: main.inspector.source.string)
            main.inspector.selectSource(range, focus: true)
            report(range == nil ? "원본에서 이 텍스트를 찾지 못했습니다. 서식 기호 사이에 있을 수 있습니다." : nil)
        }
    }

    private func report(_ message: String?) {
        // A save's own activity line ("저장 중…") is not replaced.
        guard !main.inspector.busy else { return }
        lastMessage = message
        main.setActivity(message)
        if message != nil {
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

    private func rect(_ value: Any?) -> NSRect? {
        guard let r = value as? [String: Any], let x = (r["x"] as? NSNumber)?.doubleValue,
              let y = (r["y"] as? NSNumber)?.doubleValue, let w = (r["w"] as? NSNumber)?.doubleValue,
              let h = (r["h"] as? NSNumber)?.doubleValue else { return nil }
        return NSRect(x: x, y: y, width: w, height: h)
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
        let original = EditPick.key(buffer.textNodes[row].text) == EditPick.key(text)
        _ = try? await main.stage.deckView.callAsyncJavaScript(
            "return window.__rpEdit ? __rpEdit.set(i, text, token) : false",
            arguments: ["i": d, "text": original ? NSNull() : text as Any, "token": token], in: nil,
            contentWorld: EditPick.world)
        if main.inspector.selectedRow == row { scheduleMark() }
    }

    /// Show every row of the inspector's buffer on the stage: after a reload (unsaved text comes
    /// back), and after a revert (the file's text comes back).
    func showAll() async {
        guard let buffer = main.inspector.buffer, buffer.isPage else { return }
        for row in buffer.texts.indices where nodeOf[row] != nil {
            await show(row: row, text: buffer.texts[row])
        }
    }
}
